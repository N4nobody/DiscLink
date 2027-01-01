// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import UDFKit

/// AppModel only ever uses a volume on its serial I/O queue, so handing it to that queue is safe.
extension UDFVolume: @unchecked Sendable {}

/// Where the open disc comes from.
enum Source: Hashable {
    case drive(DriveInfo)
    case image(URL)

    var title: String {
        switch self {
        case .drive(let d): return d.displayName
        case .image(let u): return u.lastPathComponent
        }
    }

    // A drive is the same drive whatever its disc: while we hold it exclusively it stops
    // reporting a BSD name, so compare drives by registry ID only.
    static func == (a: Source, b: Source) -> Bool {
        switch (a, b) {
        case (.drive(let x), .drive(let y)): return x.stableID == y.stableID
        case (.image(let x), .image(let y)): return x == y
        default: return false
        }
    }

    func hash(into h: inout Hasher) {
        switch self {
        case .drive(let d): h.combine(0); h.combine(d.stableID)
        case .image(let u): h.combine(1); h.combine(u)
        }
    }
}

/// Facts about the open disc, gathered on the I/O queue (reading them may talk to the drive).
struct VolumeInfo {
    var name: String
    var layout: String
    var revision: String
    var mediaType: String?
    var total: UInt64
    var free: UInt64
    var readOnlyReason: String?
    var warnings: [String]
    var isWriteOnce: Bool
    var isRealDrive: Bool
    /// The last write never finished; the files are shown as they were before it.
    var interruption: UDFVolume.Interruption?
}

/// A long-running operation. The window shows its progress on the disc itself.
struct Busy {
    var title: String
    /// Bytes handled so far; with two passes (write, then verify) every byte counts twice.
    var done: UInt64 = 0
    var total: UInt64 = 0
    var passes: UInt64 = 1
    /// Show the "don't eject while writing" hint (only for operations that write).
    var writes = false
    var verifying = false
    /// Looking for something that can turn up any moment: `total` is only the upper limit.
    var searching = false
    /// The drive formats the whole disc: `done` and `total` aren't bytes, only the share counts.
    var formatting = false
    /// nil when the operation can't be stopped.
    var cancel: CancelToken?
    var started = Date()

    var fraction: Double? { total > 0 ? min(1, Double(done) / (Double(total) * Double(passes))) : nil }

    /// A rough estimate, once there is enough progress to base one on.
    var timeLeft: String? {
        let elapsed = Date().timeIntervalSince(started)
        guard !searching, let f = fraction, f > 0.02, f < 1, elapsed > 3 else { return nil }
        let minutes = Int((elapsed / f * (1 - f) / 60).rounded(.up))
        if minutes <= 1 { return L("剩余不到 1 分钟", "less than a minute left") }
        if minutes < 60 { return L("约剩 \(minutes) 分钟", "about \(minutes) minutes left") }
        return L("约剩 \(minutes / 60) 小时 \(minutes % 60) 分钟", "about \(minutes / 60) h \(minutes % 60) min left")
    }

    /// "43% · 129 MB / 300 MB · about 2 minutes left"; nil when the amount isn't known.
    var detail: String? {
        if formatting {
            let share = fraction.map { [L("\(Int($0 * 100))%", "\(Int($0 * 100))%"), timeLeft].compactMap { $0 }.joined(separator: " · ") }
            return [share, L("请不要断开光驱，也不要让 Mac 关机。", "Don't disconnect the drive or shut down your Mac.")].compactMap { $0 }.joined(separator: "\n")
        }
        guard let fraction else { return nil }
        if searching { return L("已查找 \(fmt(done))，最多 \(fmt(total))", "Searched \(fmt(done)) of at most \(fmt(total))") }
        // With two passes the byte count is the average of written and verified.
        return [L("\(Int(fraction * 100))%", "\(Int(fraction * 100))%"), "\(fmt(min(done / passes, total))) / \(fmt(total))",
                verifying ? L("正在校验", "verifying") : nil, timeLeft].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Handed to an operation on the I/O queue to report how far it is.
struct ProgressReporter: @unchecked Sendable {
    let update: (_ done: UInt64, _ verifying: Bool) -> Void
    let setTotal: (UInt64) -> Void
    func callAsFunction(_ done: UInt64, verifying: Bool = false) { update(done, verifying) }
}

/// Files being dragged from the list to the Finder. They are copied while the app stays usable.
struct DragExport {
    var name: String
    var done: UInt64 = 0
    var total: UInt64
    var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
}

/// Collects results on the I/O queue; read only after the operation has finished.
private final class Exported: @unchecked Sendable { var urls: [URL] = [] }

/// Keeps a completed write distinct from a later verification or display failure.
private struct OperationFailure: LocalizedError {
    let title: String
    let message: String
    var errorDescription: String? { message }
}

/// A typed name that doesn't work, and what to do with the suggested one.
struct RejectedName {
    let explanation: String
    let suggestion: String
    let useSuggestion: () -> Void
}

@MainActor
final class AppModel: ObservableObject {
    @Published var drives: [DriveInfo] = []
    @Published var images: [URL] = []
    @Published var source: Source?
    @Published private(set) var info: VolumeInfo?
    @Published private(set) var path = ""
    @Published private(set) var entries: [UDFEntry] = [] { didSet { resort() } }
    /// `entries` in the chosen order; this is what the list shows.
    @Published private(set) var displayedEntries: [UDFEntry] = []
    @Published var sortKey: EntrySort = .name { didSet { sortChanged() } }
    @Published var sortAscending = true { didSet { sortChanged() } }
    @Published var selection = Set<UDFEntry.ID>()
    @Published private(set) var busy: Busy? { didSet { activityChanged() } }
    /// The running operation has taken long enough to be worth showing. Short ones don't flash by.
    @Published private(set) var showsActivity = false
    private var activityDelay: Task<Void, Never>?
    /// The disc at the top is reduced to a strip while the list is scrolled down.
    @Published var headerCollapsed = false
    /// Shows only the items of the current folder whose name contains this.
    @Published var filter = "" { didSet { if filter != oldValue { filterChanged() } } }
    @Published var errorMessage: String?
    /// Title of the error alert; most errors are failed operations.
    @Published var errorTitle = L("操作失败", "Something Went Wrong")
    @Published private(set) var isFullScreen = false
    /// The screen has a camera housing, next to which full-screen windows don't reach.
    private(set) var belowCamera = false
    private weak var mainWindow: NSWindow?
    @Published var openError: String?
    /// The disc or image that couldn't be opened isn't UDF, so it's one for the Finder.
    @Published private(set) var foreignDisc = false
    /// The disc's last write was cut off and its files have to be searched for.
    @Published private(set) var interruptedDisc = false
    @Published var confirmingRepair = false
    /// There is nothing on the disc yet, and it can be formatted.
    @Published private(set) var blankDisc: BlankDisc?
    /// `openError` is about a format that went wrong.
    @Published private(set) var formatFailed = false
    @Published var askingDiscName = false
    @Published var newDiscName = ""
    @Published var checkReport: CheckReport?
    /// A write waiting for the one-time "real disc" confirmation.
    @Published var pendingWrite: (() -> Void)?
    // View state lives here: this toolchain has no SwiftUI macro plugin, so `@State` isn't available.
    @Published var newFolderName = ""
    @Published var askingFolderName = false
    /// A typed name that can't be used, with one that can.
    @Published var rejectedName: RejectedName?
    /// The item whose name the list should turn into a text field.
    @Published var renameRequest: UDFEntry.ID?
    /// A name is being edited in the list: shortcuts belong to the text.
    @Published var isRenaming = false
    /// The list moves to the selection once, for an item that changed its place.
    var scrollsToSelection = false
    @Published var confirmingDelete = false
    @Published var confirmingDirectoryRepair = false
    @Published var dropTargeted = false
    @Published private(set) var preparingImport = false { didSet { activityChanged() } }
    /// A name conflict came up in this import; the sheet stays until all are answered.
    @Published private(set) var resolvingConflicts = false
    @Published private(set) var importConflict: DiscImportConflict?
    @Published private(set) var unusableNames: [UnusableName]?
    @Published var applyChoiceToRemainder = false
    @Published private(set) var dragExport: DragExport?
    /// A local copy of a file on the disc, shown in Quick Look.
    @Published var previewURL: URL?
    private var conflictResponse: CheckedContinuation<DiscImportChoice, Never>?
    private var namesResponse: CheckedContinuation<NameChoice, Never>?
    private var importChoices: [DiscImportConflict.Kind: DiscImportChoice] = [:]

    /// The UDFVolume is not thread-safe: it is only ever touched on this queue.
    private let queue = DispatchQueue(label: "udfdisc.io", qos: .userInitiated)
    private var volume: UDFVolume?
    private var dragExportSource: CancelToken?
    private var dragExportsPending = 0
    private var importTask: Task<Void, Never>?
    private var previewLoading = false
    /// Previews already copied from the open disc, by path.
    private var previews: [String: URL] = [:]
    private var confirmedRealDiscWrite = false
    private var timer: Timer?
    /// A disc found in a drive is opened without a click, once per insertion.
    private var autoOpen = AutoOpenPolicy()
    /// The drive whose disc is being opened right now (`volume` isn't set yet).
    private var openingDrive: UInt64?
    private var launched = false

    init() {
        Self.removePreviews()   // left over from a previous run that didn't quit normally
        if let k = UserDefaults.standard.string(forKey: "sortKey").flatMap(EntrySort.init(rawValue:)) { sortKey = k }
        if UserDefaults.standard.object(forKey: "sortAscending") != nil {
            sortAscending = UserDefaults.standard.bool(forKey: "sortAscending")
        }
        refreshDrives()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshDrives() }
        }
    }

    var canWrite: Bool { info != nil && info?.readOnlyReason == nil && busy == nil && !preparingImport && pendingWrite == nil }
    var canRepairDirectory: Bool { canWrite }
    /// A disc is open and no sheet, alert or operation is in the way: menu commands may act on it.
    var acceptsCommands: Bool {
        info != nil && busy == nil && !preparingImport && pendingWrite == nil && checkReport == nil && errorMessage == nil
            && !askingFolderName && !confirmingDelete && !confirmingDirectoryRepair && !confirmingRepair && !isRenaming && rejectedName == nil
    }
    var pathComponents: [String] { path.split(separator: "/").map(String.init) }

    /// Nothing else can be started, and the window can't be closed.
    var isWorking: Bool { busy != nil || preparingImport }
    var activity: Busy? { busy ?? (preparingImport ? Busy(title: L("正在核对文件名…", "Checking filenames…")) : nil) }
    var canCancelActivity: Bool { busy?.cancel != nil || (busy == nil && preparingImport) }

    private var keepingAwake: NSObjectProtocol?

    private func activityChanged() {
        // A Mac left alone falls asleep in the middle of a long write, which would cut it off.
        if isWorking, keepingAwake == nil {
            keepingAwake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Working with a disc")
        } else if !isWorking, let k = keepingAwake {
            ProcessInfo.processInfo.endActivity(k)
            keepingAwake = nil
        }
        guard isWorking else {
            activityDelay?.cancel()
            activityDelay = nil
            if showsActivity { showsActivity = false }
            return
        }
        guard !showsActivity, activityDelay == nil else { return }
        activityDelay = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            self.activityDelay = nil
            if self.isWorking { self.showsActivity = true }
        }
    }

    func refreshDrives() {
        let list = OpticalDrive.list()
        if list != drives { drives = list }
        // The drive we are using is gone from the system: unplugged, or reset by USB (which
        // also gives it new registry entries). Its connection is dead, so close the disc.
        if case .drive(let open) = source, volume != nil, busy == nil,
           !list.contains(where: { $0.stableID == open.stableID }) {
            Task { await driveLost(open) }
            return
        }
        let empty = autoOpen.update(list, held: openingDrive ?? (volume != nil ? currentDrive?.stableID : nil))
        // The disc we couldn't open was taken out, so its error no longer applies.
        if volume == nil, openingDrive == nil, busy == nil, let d = currentDrive, empty.contains(d.stableID) {
            source = nil
            clearOpenError()
        }
        autoOpenIfNeeded()
    }

    /// Called once the window is up. An image named on the command line wins over discs
    /// already in a drive.
    func didLaunch(openingImage: Bool) {
        launched = true
        if openingImage {
            for d in drives where !d.bsdName.isEmpty { autoOpen.markHandled(d.stableID) }
        }
        refreshDrives()
    }

    /// Opens a newly inserted disc (or the one present at launch) without a click.
    private func autoOpenIfNeeded() {
        guard launched, busy == nil, !preparingImport else { return }
        if volume != nil, currentDrive != nil { return }          // already showing a disc
        switch autoOpen.next(drives) {
        case .nothing: break
        case .wait(let seconds):
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.2) { [weak self] in self?.autoOpenIfNeeded() }
        case .open(let d): Task { await open(.drive(d)) }
        }
    }

    // MARK: Background work

    private func run<T>(_ body: @escaping (UDFVolume?) throws -> T) async throws -> T {
        let vol = volume
        let (result, reason): (Result<T, Error>, String?) = await withCheckedContinuation { c in
            queue.async {
                let result = Result { try body(vol) }
                c.resume(returning: (result, vol?.readOnlyReason))
            }
        }
        // A failed read can revoke write access before we can refresh the list.
        if let vol, volume === vol, let reason, info?.readOnlyReason != reason {
            info?.readOnlyReason = reason
        }
        return try result.get()
    }

    /// Reports the operation and its follow-up refresh together, without replacing
    /// the original failure or showing a second alert for the same operation.
    /// With `cancellable`, the progress gets a Cancel button; the body then ends with `UDFCancelled`,
    /// which isn't reported unless the body turns it into an `OperationFailure`.
    @discardableResult
    private func perform(_ title: String, total: UInt64 = 0, passes: UInt64 = 1, writes: Bool = true, cancellable: Bool = false,
                         failureTitle: String? = nil, refreshFailureMessage: String? = nil,
                         _ body: @escaping (UDFVolume, ProgressReporter) throws -> Void) async -> Bool {
        guard let vol = volume else { return false }
        let token = cancellable ? CancelToken() : nil
        busy = Busy(title: title, total: total, passes: passes, writes: writes, cancel: token)
        if writes { previews.removeAll() }   // the files they show may be replaced
        var last = Date.distantPast
        var wasVerifying = false
        let report = ProgressReporter(update: { [weak self] done, verifying in
            // Called on the I/O queue; update the UI at most ten times a second.
            let now = Date()
            guard verifying != wasVerifying || now.timeIntervalSince(last) > 0.1 else { return }
            last = now
            wasVerifying = verifying
            DispatchQueue.main.async { self?.busy?.done = done; self?.busy?.verifying = verifying }
        }, setTotal: { [weak self] total in
            DispatchQueue.main.async { self?.busy?.total = total; self?.busy?.started = Date() }
        })
        var operationError: Error?
        var refreshError: Error?
        do {
            try await run { _ in
                vol.isCancelled = token.map { t in { t.isCancelled } }
                defer { vol.isCancelled = nil }
                try body(vol, report)
            }
        } catch {
            operationError = error
        }
        if writes { do { try await refreshContents() } catch { refreshError = error } }
        busy = nil
        if operationError is UDFCancelled { return false }
        if let error = operationError {
            let failure = error as? OperationFailure
            var message = error.localizedDescription
            if let refreshError {
                message += L("\n\n目录刷新也未完成，列表可能尚未更新。", "\n\nThe folder could not be refreshed either, so the list may be out of date.")
                if refreshError.localizedDescription != error.localizedDescription {
                    message += "\n" + refreshError.localizedDescription
                }
            }
            errorTitle = failure?.title ?? failureTitle ?? L("操作未完成", "Operation Incomplete")
            errorMessage = message
        } else if let error = refreshError {
            errorTitle = L("操作已完成，目录刷新失败", "Operation Completed, Folder Refresh Failed")
            errorMessage = (refreshFailureMessage ?? L("刚才的操作已完成，但当前目录未能重新读取。请先关闭并重新打开光盘检查结果，不要重复执行刚才的操作。",
                                                       "The operation completed, but the current folder could not be read again. Close and reopen the disc to check the result before repeating the operation."))
                + "\n\n" + error.localizedDescription
        }
        return operationError == nil
    }

    /// The Cancel button next to the progress.
    func cancelOperation() {
        if let token = busy?.cancel { token.cancel(); objectWillChange.send() }
        else if busy == nil { importTask?.cancel() }
    }

    // MARK: Opening and closing

    /// With `recovering`, a disc whose last write was cut off is searched for its earlier files.
    func open(_ s: Source, recovering: Bool = false) async {
        if source == s, volume != nil { return }
        switch s {
        case .drive(let d): autoOpen.markHandled(d.stableID)
        case .image:
            // Choosing an image means not jumping back to a disc that is already in a drive.
            for d in drives where !d.bsdName.isEmpty { autoOpen.markHandled(d.stableID) }
        }
        await close()
        source = s
        clearOpenError()
        openingDrive = currentDrive?.stableID
        let token = recovering ? CancelToken() : nil
        busy = Busy(title: recovering ? L("正在查找之前的文件…", "Looking for the earlier files…") : L("正在读取光盘…", "Reading the disc…"),
                    searching: recovering, cancel: token)
        defer { busy = nil; openingDrive = nil }
        var last = Date.distantPast
        do {
            let vol = try await run { [weak self] _ in
                guard let token else { return try Self.makeVolume(s) { try UDFVolume.open($0) } }
                return try Self.makeVolume(s) { device in
                    try UDFVolume.recover(device, isCancelled: { token.isCancelled }, progress: { done, total in
                        let now = Date()
                        guard now.timeIntervalSince(last) > 0.1 else { return }
                        last = now
                        DispatchQueue.main.async { self?.busy?.done = done; self?.busy?.total = total }
                    })
                }
            }
            volume = vol
            dragExportSource = CancelToken()
            path = ""
            do {
                try await refreshContents()
            } catch {
                openError = L("光盘已打开，但首次读取目录失败。请关闭并重新打开光盘后再试。", "The disc opened, but its initial folder listing could not be read. Close and reopen the disc to try again.")
                    + "\n\n" + error.localizedDescription
            }
        } catch {
            // The failed attempt has let go of the drive already; macOS mounts the disc again.
            if let d = currentDrive { autoOpen.markReleased(d.stableID) }
            blankDisc = (error as? BlankDiscError)?.disc
            foreignDisc = error is NotUDFError
            interruptedDisc = error is MissingVATError || error is UDFCancelled   // stopping the search leads back to the offer
            openError = blankDisc != nil || foreignDisc || interruptedDisc ? error.localizedDescription
                : L("打开光盘失败。", "Opening the disc failed.") + "\n\n" + error.localizedDescription
        }
    }

    private func clearOpenError() {
        openError = nil
        foreignDisc = false
        interruptedDisc = false
        blankDisc = nil
        formatFailed = false
        askingDiscName = false
        newDiscName = ""
    }

    /// Asks for the name of the blank disc, which is also the confirmation.
    func askToFormat() {
        guard blankDisc != nil, busy == nil else { return }
        if newDiscName.isEmpty {       // otherwise it is a name they typed that couldn't be used
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            newDiscName = f.string(from: Date())
        }
        askingDiscName = true
    }

    /// Formats the blank disc and opens it.
    func formatDisc(named name: String) async {
        guard let blank = blankDisc, busy == nil, var target = source else { return }
        do { _ = try DiscFormat.checkedName(name) } catch {
            errorTitle = L("不能用这个名字", "This Name Can't Be Used")
            errorMessage = error.localizedDescription
            return
        }
        busy = Busy(title: blank.needsLongFormat ? L("光驱正在格式化整张盘…", "The drive is formatting the whole disc…") : L("正在格式化光盘…", "Formatting the disc…"),
                    writes: true, formatting: true)
        openingDrive = currentDrive?.stableID
        defer { busy = nil; openingDrive = nil }
        if case .drive(let old) = target {
            guard let now = await currentEntry(of: old, while: { self.source == target }) else { return }
            target = .drive(now)
        }
        clearOpenError()
        var last = Date.distantPast
        do {
            let vol = try await run { [weak self] _ in
                let device: SectorDevice
                switch target {
                case .drive(let d): device = try OpticalDrive(d, allowWrite: true)
                case .image(let url): device = try ImageDevice(url: url, writable: true)
                }
                do {
                    guard device.blankDisc() == blank else { throw UDFError(L("光驱里的盘和刚才的不一样了，没有动它。", "The disc in the drive isn't the same as before, so it was left alone.")) }
                    try DiscFormat.format(device, name: name) { done in
                        let now = Date()
                        guard done >= 1 || now.timeIntervalSince(last) > 0.1 else { return }
                        last = now
                        DispatchQueue.main.async { self?.busy?.done = UInt64(done * 10000); self?.busy?.total = 10000 }
                    }
                    return try UDFVolume.open(device)
                } catch { device.close(); throw error }
            }
            volume = vol
            source = target
            dragExportSource = CancelToken()
            path = ""
            confirmedRealDiscWrite = true      // they have just agreed to more than that
        } catch {
            if let d = currentDrive { autoOpen.markReleased(d.stableID) }
            formatFailed = true
            openError = error.localizedDescription + "\n\n" + (blank.isRewritable
                ? L("这种盘可以重新格式化，请再试一次。", "This kind of disc can be formatted again, so try once more.")
                : L("如果已经写了一部分，这张盘就不能再用了，请换一张新盘。", "If part of it has been written already, this disc can't be used any more; take a new one."))
            return
        }
        do { try await refreshContents() } catch {
            openError = L("光盘已经格式化，但第一次读取没有成功。请推出后重新放入。", "The disc has been formatted, but reading it for the first time failed. Eject it and put it back in.") + "\n\n" + error.localizedDescription
        }
    }

    /// Letting go of a drive gives it a new entry in the system, which takes a moment to appear.
    private func currentEntry(of old: DriveInfo, while wanted: () -> Bool) async -> DriveInfo? {
        for _ in 0 ..< 10 {
            refreshDrives()
            guard wanted() else { return nil }
            if let now = drives.first(where: { $0.stableID == old.stableID }) { return now }
            try? await Task.sleep(for: .milliseconds(500))
        }
        errorTitle = L("没有找到光驱", "Drive Not Found")
        errorMessage = L("请确认光驱已经连接，再试一次。", "Make sure the drive is connected, then try again.")
        return nil
    }

    /// Searches the disc that couldn't be opened for the files from before the interrupted write.
    func recoverFiles() async {
        guard interruptedDisc, busy == nil, let target = source else { return }
        guard case .drive(let old) = target else { return await open(target, recovering: true) }
        guard let now = await currentEntry(of: old, while: { interruptedDisc && busy == nil && source == target }) else { return }
        await open(.drive(now), recovering: true)
    }

    /// Makes a disc whose last write was cut off usable again.
    func repairInterruptedWrite() async {
        guard busy == nil, !preparingImport, info?.interruption != nil else { return }
        let done = await perform(L("正在修复光盘…", "Repairing the disc…"), failureTitle: L("没能修复光盘", "The Disc Couldn't Be Repaired")) { v, _ in
            try v.repairInterruptedWrite()
        }
        if done, errorMessage == nil {
            errorTitle = L("光盘已修复", "The Disc Has Been Repaired")
            errorMessage = L("现在可以照常使用了。上次没写完的文件不在盘上，请重新添加。", "You can use it as usual again. The files that weren't finished aren't on the disc; add them again.")
        }
    }

    /// Shows a disc or image that isn't for us where it does work: in the Finder.
    func revealForeignDisc() {
        switch source {
        case .image(let url): NSWorkspace.shared.activateFileViewerSelecting([url])
        case .drive(let d):
            let bsd = drives.first { $0.stableID == d.stableID }?.bsdName ?? ""
            if let mount = MountedVolumes.url(onDisk: bsd) {
                NSWorkspace.shared.open(mount)
            } else {
                errorTitle = L("访达里还没有这张光盘", "The Disc Isn't in the Finder Yet")
                errorMessage = L("macOS 可能还在载入它，请过几秒再试。空白光盘不会出现在访达里。", "macOS may still be loading it; try again in a few seconds. Blank discs don't show up in the Finder.")
            }
        case nil: break
        }
    }

    private nonisolated static func makeVolume(_ s: Source, mount: (SectorDevice) throws -> UDFVolume) throws -> UDFVolume {
        switch s {
        case .drive(let d):
            return try mount(OpticalDrive(d, allowWrite: true))
        case .image(let url):
            let writable = FileManager.default.isWritableFile(atPath: url.path)
            let v = try mount(ImageDevice(url: url, writable: writable))
            // An image of a CD-R/DVD-R can only be appended to, like the real disc.
            if v.isWriteOnce && writable {
                v.device.close()
                return try mount(ImageDevice(url: url, writable: true, sequential: true))
            }
            return v
        }
    }

    /// Releases the disc. For a drive this gives it back to macOS, which mounts it again.
    func close() async {
        pendingWrite = nil
        answerImportConflict(.cancel)
        answerUnusableNames(.cancel)
        rejectedName = nil
        renameRequest = nil
        isRenaming = false
        confirmingDirectoryRepair = false
        confirmingRepair = false
        dragExportSource?.cancel()
        dragExportSource = nil
        previewURL = nil
        previews.removeAll()
        filter = ""
        headerCollapsed = false
        guard let vol = volume else { return }
        if let d = currentDrive { autoOpen.markReleased(d.stableID) }
        volume = nil
        info = nil
        entries = []
        selection = []
        confirmedRealDiscWrite = false
        _ = try? await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async { vol.device.close(); c.resume() }
        }
    }

    /// The drive whose disc is open (or failed to open), if the current source is a drive.
    var currentDrive: DriveInfo? {
        if case .drive(let d) = source { return d }
        return nil
    }

    /// Ejects the disc (or opens an empty tray). A drive we hold is ejected through our own
    /// connection and then released; any other drive is ejected the way the Finder does it.
    func eject(_ drive: DriveInfo) async {
        guard busy == nil, !preparingImport else { return }
        busy = Busy(title: L("正在推出光盘…", "Ejecting the disc…"))
        defer { busy = nil }
        let ours = currentDrive?.stableID == drive.stableID
        let vol = ours ? volume : nil
        if ours {
            confirmingDirectoryRepair = false
            filter = ""
            headerCollapsed = false
            dragExportSource?.cancel()
            dragExportSource = nil
            previewURL = nil
            previews.removeAll()
            volume = nil
            info = nil
            entries = []
            selection = []
            clearOpenError()
            source = nil
            confirmedRealDiscWrite = false
        }
        do {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                queue.async {
                    c.resume(with: Result {
                        if let d = vol?.device as? OpticalDrive { try d.eject() } else { try OpticalDrive.eject(drive) }
                    })
                }
            }
            autoOpen.markEjected(drive.stableID)   // the next disc put in gets opened again
        } catch {
            errorMessage = error.localizedDescription
        }
        refreshDrives()
    }

    private func driveLost(_ drive: DriveInfo) async {
        await close()
        source = nil
        clearOpenError()
        errorTitle = L("光驱已断开", "Drive Disconnected")
        errorMessage = L("“\(drive.displayName)”断开了连接。重新接好后，光盘会自动载入。", "“\(drive.displayName)” was disconnected. Once it's connected again, the disc opens automatically.")
    }

    /// Closes whatever is open.
    func closeSource() async {
        if let d = currentDrive { autoOpen.markHandled(d.stableID) }   // stay closed until the disc changes
        await close()
        source = nil
        clearOpenError()
    }

    func closeSynchronously() {
        Self.removePreviews()
        dragExportSource?.cancel()
        dragExportSource = nil
        guard let vol = volume else { return }
        volume = nil
        queue.sync { vol.device.close() }
    }

    func openImagePanel() {
        guard !isWorking else { return }
        let panel = NSOpenPanel()
        panel.title = L("打开光盘镜像", "Open Disc Image")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addImage(url)
    }

    func addImage(_ url: URL) {
        guard !isWorking else { return }
        if !images.contains(url) { images.append(url) }
        Task { await open(.image(url)) }
    }

    /// The window enters or leaves full screen, or (without a value) should be asked.
    func fullScreenChanged(_ notification: Notification, _ full: Bool? = nil) {
        guard let window = notification.object as? NSWindow, window.toolbar != nil || window === mainWindow else { return }
        belowCamera = (window.screen?.safeAreaInsets.top ?? 0) > 0
        let full = full ?? window.styleMask.contains(.fullScreen)
        if full != isFullScreen { isFullScreen = full }
        mainWindow = window
    }

    // MARK: Browsing

    func refresh() async {
        guard volume != nil else { return }
        do {
            try await refreshContents()
        } catch {
            errorTitle = L("读取目录失败", "Folder Read Failed")
            errorMessage = error.localizedDescription
        }
    }

    /// Reads the current folder without deciding how its caller should report failure.
    private func refreshContents() async throws {
        let p = path
        let (list, i) = try await run { v -> ([UDFEntry], VolumeInfo) in
            guard let v else { throw UDFError(L("没有打开光盘", "No disc is open")) }
            return (try v.list(p), Self.describe(v))
        }
        entries = list
        info = i
        selection = selection.filter { id in list.contains { $0.id == id } }
    }

    private nonisolated static func describe(_ v: UDFVolume) -> VolumeInfo {
        let drive = v.device as? OpticalDrive
        return VolumeInfo(name: v.volumeName.isEmpty ? L("未命名", "Untitled") : v.volumeName, layout: v.layoutDescription,
                          revision: v.revisionString, mediaType: drive?.profileName,
                          total: v.totalBytes, free: v.freeBytes, readOnlyReason: v.readOnlyReason,
                          warnings: v.warnings, isWriteOnce: v.isWriteOnce, isRealDrive: drive != nil, interruption: v.interruption)
    }

    func go(to newPath: String) async {
        guard !isWorking else { return }
        confirmingDirectoryRepair = false
        filter = ""
        headerCollapsed = false
        path = newPath
        selection = []
        await refresh()
    }

    /// Back to the top folder with the disc in full size.
    func showDisc() {
        if pathComponents.isEmpty { headerCollapsed = false } else { Task { await go(to: "") } }
    }

    func goUp() async {
        guard !pathComponents.isEmpty else { return }
        let left = path
        await go(to: pathComponents.dropLast().joined(separator: "/"))
        if entries.contains(where: { $0.id == left }) { selection = [left] }   // like the Finder
    }

    /// Opens a folder, or previews a file.
    func activate(_ ids: Set<UDFEntry.ID>) async {
        guard busy == nil, ids.count == 1, let e = entries.first(where: { ids.contains($0.id) }) else { return }
        if e.isDirectory { await go(to: e.path) } else { await preview(e) }
    }

    // MARK: Preview

    /// The one selected file, if that's what is selected.
    var previewableEntry: UDFEntry? {
        let items = selectedEntries
        return items.count == 1 && !items[0].isDirectory ? items[0] : nil
    }

    private nonisolated static var previewFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("DiscLink-Preview", isDirectory: true)
    }

    private nonisolated static func removePreviews() { try? FileManager.default.removeItem(at: previewFolder) }

    /// Copies the file to a temporary folder and shows it in Quick Look. The copy is read-only,
    /// so nobody edits it believing the change ends up on the disc.
    func preview(_ e: UDFEntry) async {
        guard busy == nil, !preparingImport, !previewLoading, let vol = volume, !e.isDirectory else { return }
        if let ready = previews[e.path], FileManager.default.fileExists(atPath: ready.path) { previewURL = ready; return }
        previewLoading = true
        defer { previewLoading = false }
        let token = CancelToken()
        // Small files open at once; progress only appears when it takes a moment. Another
        // operation may have started by then: its progress is not ours to replace or end.
        let slow = Task {
            try await Task.sleep(for: .milliseconds(400))
            if busy == nil { busy = Busy(title: L("正在读取“\(e.name)”…", "Reading “\(e.name)”…"), total: e.size, cancel: token) }
        }
        var last = Date.distantPast
        let result: Result<URL, Error>
        do {
            result = .success(try await run { [weak self] _ in
                vol.isCancelled = { token.isCancelled }
                defer { vol.isCancelled = nil }
                let folder = Self.previewFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let copy = folder.appendingPathComponent(e.name)
                do {
                    try vol.exportSafely(e, to: copy, progress: { done in
                        let now = Date()
                        guard now.timeIntervalSince(last) > 0.1 else { return }
                        last = now
                        DispatchQueue.main.async { if self?.busy?.cancel === token { self?.busy?.done = done } }
                    })
                } catch { try? FileManager.default.removeItem(at: folder); throw error }
                try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: copy.path)
                return copy
            })
        } catch { result = .failure(error) }
        slow.cancel()
        if busy?.cancel === token { busy = nil }
        guard volume === vol else { return }
        switch result {
        case .success(let copy): previews[e.path] = copy; previewURL = copy
        case .failure(is UDFCancelled): break
        case .failure(let error):
            errorTitle = L("无法预览“\(e.name)”", "Can't Preview “\(e.name)”")
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Writing

    /// Runs `action` after the one-time warning for real discs.
    func guardWrite(_ action: @escaping () -> Void) {
        if info?.isRealDrive == true && !confirmedRealDiscWrite {
            pendingWrite = action
        } else {
            action()
        }
    }

    func confirmPendingWrite() {
        confirmedRealDiscWrite = true
        let a = pendingWrite
        pendingWrite = nil
        a?()
    }

    func addPanel() {
        let panel = NSOpenPanel()
        panel.title = L("添加到光盘", "Add to Disc")
        panel.prompt = L("添加", "Add")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    func add(_ urls: [URL]) {
        guard canWrite, !urls.isEmpty, let destination = volume else { return }
        let folder = path
        guardWrite { [self] in
            guard canWrite, volume === destination, path == folder else { return }
            preparingImport = true
            importTask = Task { await performAdd(urls, into: folder, on: destination); importTask = nil }
        }
    }

    private func chooseImportAction(_ conflict: DiscImportConflict) async -> DiscImportChoice {
        if let remembered = importChoices[conflict.kind] { return remembered }
        return await withCheckedContinuation { response in
            conflictResponse = response
            applyChoiceToRemainder = false
            resolvingConflicts = true
            importConflict = conflict
        }
    }

    func answerImportConflict(_ choice: DiscImportChoice) {
        guard let response = conflictResponse, let conflict = importConflict else { return }
        if applyChoiceToRemainder && choice != .cancel { importChoices[conflict.kind] = choice }
        conflictResponse = nil
        importConflict = nil
        response.resume(returning: choice)
    }

    /// Off the main thread: a folder can hold a great many files.
    private nonisolated static func findUnusableNames(_ urls: [URL]) async throws -> [UnusableName] {
        try DiscImportPlanner.unusableNames(in: urls)
    }

    func answerUnusableNames(_ choice: NameChoice) {
        guard let response = namesResponse else { return }
        namesResponse = nil
        unusableNames = nil
        response.resume(returning: choice)
    }

    private func performAdd(_ urls: [URL], into folder: String, on destination: UDFVolume) async {
        defer {
            preparingImport = false
            resolvingConflicts = false
            importChoices.removeAll()
        }
        let groups: [DiscImportGroup]
        do {
            let odd = try await Self.findUnusableNames(urls)
            guard volume === destination, path == folder else { return }
            var choice = NameChoice.keep
            if !odd.isEmpty {
                choice = await withCheckedContinuation { response in
                    namesResponse = response
                    unusableNames = odd
                    resolvingConflicts = true
                }
            }
            guard choice != .cancel else { return }
            let plan = try await DiscImportPlanner.plan(urls, into: folder, fixNames: choice == .fix, list: { path in
                try await self.run { vol in
                    guard vol === destination else { throw UDFError(L("目标光盘已更换", "The destination disc has changed")) }
                    return try destination.list(path)
                }
            }, decide: { conflict in
                guard self.volume === destination, self.path == folder else { return .cancel }
                return await self.chooseImportAction(conflict)
            })
            guard let plan, !plan.isEmpty, !Task.isCancelled, volume === destination, path == folder else { return }
            groups = plan
            resolvingConflicts = false
            filter = ""   // the new items should be in view
        } catch is CancellationError {
            return
        } catch {
            errorTitle = L("无法准备添加文件", "Could Not Prepare the Import")
            errorMessage = error.localizedDescription
            return
        }
        let total = groups.reduce(UInt64(0)) { $0 + $1.byteCount }
        let title = groups.count == 1
            ? L("正在写入“\((groups[0].target as NSString).lastPathComponent)”…", "Writing “\((groups[0].target as NSString).lastPathComponent)”…")
            : L("正在写入 \(groups.count) 项…", "Writing \(groups.count) items…")
        let writeOnce = info?.isWriteOnce == true
        await perform(title, total: total, passes: 2, cancellable: true,
                      refreshFailureMessage: L("所选项目已写入并通过校验，但目录列表刷新失败。不要重复添加；请关闭并重新打开光盘，检查已写入的项目。",
                                               "The selected items were written and verified, but the folder list could not be refreshed. Do not add them again; close and reopen the disc to check the written items.")) { v, report in
            try DiscImportPlanner.validateSources(groups)
            do {
                try v.checkImportCapacity(groups)
            } catch {
                throw OperationFailure(title: L("空间不足，未开始写入", "Not Enough Space — Nothing Was Written"),
                                       message: error.localizedDescription)
            }
            var done: UInt64 = 0   // written plus verified
            for (index, group) in groups.enumerated() {
                let name = (group.target as NSString).lastPathComponent
                let start = done
                let remaining = groups.count - index - 1
                var batchSummary = ""
                if index > 0 {
                    batchSummary += L("\n\n前 \(index) 个所选项目已写入并通过校验。", "\n\nThe preceding \(index) selected items were written and verified.")
                }
                if remaining > 0 {
                    batchSummary += L("\n其余 \(remaining) 个所选项目尚未开始。", "\nThe remaining \(remaining) selected items have not been started.")
                }
                do {
                    try v.checkCancelled()
                    try v.applyImport(group) { n in report(start + n) }
                } catch is UDFCancelled {
                    var message = L("“\(name)”没有写入，光盘上不会留下不完整的文件。", "“\(name)” was not written, and no incomplete file is left on the disc.")
                    if index > 0 { message += "\n" + L("在它之前的 \(index) 项已经写入并通过校验，会保留。", "The \(index) items before it were written and verified, and stay on the disc.") }
                    if writeOnce { message += "\n\n" + L("这是一次性写入盘，已经刻录的部分会占用一些空间，不能收回。", "This is a write-once disc: what was already recorded takes up some space that can't be reclaimed.") }
                    throw OperationFailure(title: L("已取消写入", "Writing Cancelled"), message: message)
                } catch {
                    throw OperationFailure(title: L("写入未完成", "Write Incomplete"),
                                           message: L("“\(name)”的写入未完成，无法确认该项目的最终状态。请重新打开光盘检查后再决定是否重试。",
                                                      "Writing “\(name)” did not complete, so its final state is unconfirmed. Reopen the disc and check it before deciding whether to retry.")
                                            + batchSummary + "\n\n" + error.localizedDescription)
                }
                done = start + 2 * group.byteCount
                let matches: Bool
                do {
                    matches = try v.verifyImport(group) { n in report(start + group.byteCount + n, verifying: true) }
                } catch is UDFCancelled {
                    throw OperationFailure(title: L("已写入，跳过了校验", "Written, Verification Skipped"),
                                           message: L("“\(name)”已经写入光盘，只是没有核对完内容。", "“\(name)” was written to the disc, but its contents weren't fully compared.") + batchSummary)
                } catch {
                    throw OperationFailure(title: L("已写入，校验未完成", "Written, Verification Incomplete"),
                                           message: L("“\(name)”已写入，但写后校验未能完成。不要重复添加；请关闭并重新打开光盘，再检查或导出该项目。",
                                                      "“\(name)” was written, but verification could not finish. Do not add it again; close and reopen the disc, then check or export the item.")
                                            + batchSummary + "\n\n" + error.localizedDescription)
                }
                guard matches else {
                    throw OperationFailure(title: L("已写入，但校验不一致", "Written, Verification Mismatch"),
                                           message: L("“\(name)”已写入，但校验发现光盘内容与本地原文件不一致。请保留原文件，重新打开光盘检查；不要直接重复添加。",
                                                      "“\(name)” was written, but verification found differences from the local original. Keep the original and reopen the disc to investigate before adding it again.")
                                            + batchSummary)
                }
            }
        }
    }

    func askForFolderName() {
        newFolderName = L("新建文件夹", "New Folder")
        askingFolderName = true
    }

    func makeFolder(named name: String) {
        useName(name) { [self] name in
            let target = path.isEmpty ? name : path + "/" + name
            guardWrite { [self] in
                Task { await self.perform(L("正在新建文件夹…", "Creating the folder…")) { v, _ in try v.makeDirectory(target) } }
            }
        }
    }

    /// The one selected item, if it can get another name.
    var renamableEntry: UDFEntry? {
        let items = selectedEntries
        return canWrite && items.count == 1 ? items[0] : nil
    }

    /// Turns the selected item's name into a text field.
    func askForNewName() {
        if let e = renamableEntry { renameRequest = e.id }
    }

    func rename(_ entry: UDFEntry, to typed: String) {
        guard entries.contains(entry) else { return }   // the disc may have been closed meanwhile
        useName(typed, for: entry) { [self] name in
            let folder = (entry.path as NSString).deletingLastPathComponent
            guardWrite { [self] in
                Task {
                    guard await perform(L("正在重命名“\(entry.name)”…", "Renaming “\(entry.name)”…"), { v, _ in try v.rename(entry.path, to: name) }) else { return }
                    guard selection.isEmpty else { return }   // something else was selected while the drive was busy
                    if !filter.isEmpty, !name.localizedStandardContains(filter) { filter = "" }   // keep it in view
                    scrollsToSelection = true
                    selection = [folder.isEmpty ? name : folder + "/" + name]
                }
            }
        }
    }

    /// Goes on with a typed name if it works on Windows and isn't taken; otherwise says what is wrong.
    private func useName(_ typed: String, for entry: UDFEntry? = nil, _ action: @escaping (String) -> Void) {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canWrite, !name.isEmpty, name != entry?.name else { return }
        if let problem = DiscName.problem(in: name) {
            let better = DiscName.fixed(name, isDirectory: entry?.isDirectory ?? true)
            rejectedName = RejectedName(explanation: problem.explanation, suggestion: better) { [weak self] in
                self?.useName(better, for: entry, action)
            }
        } else if let other = entries.first(where: { $0.id != entry?.id && DiscName.same($0.name, name) }) {
            errorTitle = L("这个名字已被使用", "This Name Is Already Taken")
            errorMessage = L("这里已经有“\(other.name)”了，请换一个名字。", "There is already an item named “\(other.name)” here. Choose another name.")
        } else {
            action(name)
        }
    }

    /// Called only after the dedicated repair confirmation, which explains the append
    /// and asks the user to back up the disc before continuing.
    func repairCurrentDirectory() async {
        guard canRepairDirectory else { return }
        confirmingDirectoryRepair = false
        let target = path
        await perform(L("正在修复目录兼容性…", "Repairing folder compatibility…")) { v, _ in
            try v.repairDirectoryLayout(target)
        }
    }

    var selectedEntries: [UDFEntry] { entries.filter { selection.contains($0.id) } }

    // MARK: Sorting

    private func resort() {
        let shown = filter.isEmpty ? entries : entries.filter { $0.name.localizedStandardContains(filter) }
        displayedEntries = sortKey.sorted(shown, ascending: sortAscending, kind: FileKinds.kind(of:))
    }

    private func filterChanged() {
        resort()
        let shown = Set(displayedEntries.map(\.id))
        if !selection.isSubset(of: shown) { selection.formIntersection(shown) }   // never act on hidden items
    }

    private func sortChanged() {
        UserDefaults.standard.set(sortKey.rawValue, forKey: "sortKey")
        UserDefaults.standard.set(sortAscending, forKey: "sortAscending")
        resort()
    }

    func delete(_ items: [UDFEntry]) {
        guard canWrite, !items.isEmpty else { return }
        guardWrite { [self] in
            Task {
                await self.perform(L("正在删除…", "Deleting…")) { v, _ in
                    try v.removeAll(items.map(\.path))
                }
            }
        }
    }

    /// Creates a file-promise writer bound to this exact open volume. The returned
    /// closure may be called on any queue; its completion is delivered on the main
    /// actor once. Destination is the final URL allocated by Finder, not its parent.
    func makeDragExporter(for entry: UDFEntry) -> ((URL, @escaping (Error?) -> Void) -> Void)? {
        let checkedPath = entry.path.hasPrefix("/") ? String(entry.path.dropFirst()) : entry.path
        guard busy == nil, let capturedVolume = volume, let capturedSource = dragExportSource,
              !capturedSource.isCancelled, entries.contains(entry),
              UDFVolume.isSafeExportName(entry.name),
              checkedPath.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ UDFVolume.isSafeExportName(String($0)) }) else { return nil }
        return { [weak self] destination, completion in
            Task { @MainActor [weak self] in
                guard !capturedSource.isCancelled else { completion(CocoaError(.userCancelled)); return }
                guard let self, self.volume === capturedVolume, self.dragExportSource === capturedSource else {
                    completion(UDFError(L("原光盘已关闭或更换，请重新拖动", "The original disc was closed or changed; drag the item again")))
                    return
                }
                self.dragExportsPending += 1
                if self.dragExport == nil { self.dragExport = DragExport(name: entry.name, total: entry.isDirectory ? 0 : entry.size) }
                self.queue.async {
                    var last = Date.distantPast
                    let error: Error?
                    do {
                        let total = capturedSource.isCancelled ? 0 : try Self.discSize(entry, in: capturedVolume)
                        DispatchQueue.main.async { if self.dragExport != nil { self.dragExport = DragExport(name: entry.name, total: total) } }
                        try capturedVolume.exportSafely(entry, to: destination, isCancelled: { capturedSource.isCancelled }, progress: { done in
                            let now = Date()
                            guard now.timeIntervalSince(last) > 0.1 else { return }
                            last = now
                            DispatchQueue.main.async { self.dragExport?.done = done }
                        })
                        error = nil
                    } catch let failure {
                        error = capturedSource.isCancelled ? CocoaError(.userCancelled) : failure
                    }
                    DispatchQueue.main.async {
                        self.dragExportsPending -= 1
                        if self.dragExportsPending == 0 { self.dragExport = nil }
                        if let error, !capturedSource.isCancelled {
                            self.errorTitle = L("没能把“\(entry.name)”拷贝到 Mac", "“\(entry.name)” Couldn't Be Copied to This Mac")
                            self.errorMessage = error.localizedDescription
                        }
                        completion(error)
                    }
                }
            }
        }
    }

    /// Stops all files being dragged out; the disc stays open for the next drag.
    func cancelDragExports() {
        dragExportSource?.cancel()
        if volume != nil { dragExportSource = CancelToken() }
    }

    func exportPanel(_ items: [UDFEntry]) {
        guard !items.isEmpty, volume != nil else { return }
        let panel = NSOpenPanel()
        panel.title = L("导出到", "Export To")
        panel.prompt = L("导出", "Export")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let exported = Exported()
        Task {
            let finished = await perform(L("正在导出…", "Exporting…"), writes: false, cancellable: true,
                                         failureTitle: L("导出未完成", "Export Incomplete")) { v, report in
                let sizes = try items.map { try Self.discSize($0, in: v) }
                report.setTotal(sizes.reduce(0, &+))
                var done: UInt64 = 0
                for (e, size) in zip(items, sizes) {
                    let start = done
                    let dest = Self.uniqueURL(folder.appendingPathComponent(e.name))
                    try v.export(e.path, to: dest) { n in report(start + n) }
                    exported.urls.append(dest)
                    done = start + size
                }
            }
            if finished { NSWorkspace.shared.activateFileViewerSelecting(exported.urls) }
        }
    }

    func runCheck() async {
        guard volume != nil else { return }
        let token = CancelToken()
        busy = Busy(title: L("正在检查光盘…", "Checking the disc…"), cancel: token)
        var checkError: Error?
        do {
            checkReport = try await run { v in
                guard let v else { throw UDFCancelled() }
                v.isCancelled = { token.isCancelled }
                defer { v.isCancelled = nil }
                return try v.check()
            }
        } catch { checkError = error }
        busy = nil
        if let error = checkError, !(error is UDFCancelled) {
            errorTitle = L("光盘检查未完成", "Disc Check Incomplete")
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Sizes

    private nonisolated static func discSize(_ e: UDFEntry, in v: UDFVolume) throws -> UInt64 {
        try v.checkCancelled()
        guard e.isDirectory else { return e.size }
        return try v.list(e.path).reduce(UInt64(0)) { $0 &+ (try discSize($1, in: v)) }
    }

    private nonisolated static func uniqueURL(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for i in 2... {
            let name = ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)"
            let candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return url
    }
}

/// Where macOS has mounted a disk.
enum MountedVolumes {
    /// The mount point of `bsd` (like "disk4") or of one of its slices.
    static func url(onDisk bsd: String) -> URL? {
        guard !bsd.isEmpty else { return nil }
        var list: UnsafeMutablePointer<statfs>?
        let count = Int(getmntinfo(&list, MNT_NOWAIT))
        guard let list else { return nil }
        for i in 0 ..< count {
            var fs = list[i]
            let device = withUnsafeBytes(of: &fs.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard device == "/dev/" + bsd || device.hasPrefix("/dev/" + bsd + "s") else { continue }
            return URL(fileURLWithPath: withUnsafeBytes(of: &fs.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }
        return nil
    }
}
