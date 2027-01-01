// SPDX-License-Identifier: GPL-3.0-or-later
import QuickLook
import SwiftUI
import UDFKit

/// One window, one disc: the disc itself on top with everything about it, its files below.
struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if let info = model.info { DiscHome(info: info) } else { DiscStage() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { WindowLock(locked: model.isWorking) }
        .navigationTitle(model.info?.name ?? AppName.display)
        .toolbar { toolbar }
        .toolbarBackground(.hidden, for: .windowToolbar)   // the color behind the disc runs up to the window's edge
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { model.fullScreenChanged($0, true) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { model.fullScreenChanged($0, false) }
        // A window that comes back in full screen after a restart may have announced it before this view was there.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { model.fullScreenChanged($0) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { model.fullScreenChanged($0) }
        .sheet(isPresented: Binding(get: { model.resolvingConflicts }, set: { _ in })) {
            if let names = model.unusableNames {
                UnusableNamesView(names: names).environmentObject(model)
            } else if let conflict = model.importConflict {
                ImportConflictView(conflict: conflict).environmentObject(model)
            } else {
                // Between two questions: checking the next names can take a moment on a disc.
                ProgressView().padding(20).frame(width: 480, height: 200).interactiveDismissDisabled()
            }
        }
        .sheet(item: Binding(get: { model.checkReport.map(ReportBox.init) }, set: { if $0 == nil { model.checkReport = nil } })) {
            CheckReportView(report: $0.report)
        }
        .alert(model.errorTitle, isPresented: Binding(get: { model.errorMessage != nil },
                                                      set: { if !$0 { model.errorMessage = nil; model.errorTitle = L("操作失败", "Something Went Wrong") } })) {
            Button(L("好", "OK")) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .alert(L("要写入这张光盘吗？", "Write to This Disc?"), isPresented: Binding(get: { model.pendingWrite != nil }, set: { if !$0 { model.pendingWrite = nil } })) {
            Button(L("写入", "Write")) { model.confirmPendingWrite() }
            Button(L("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(model.info?.isWriteOnce == true
                 ? L("这是一次性写入盘，写进去的内容无法擦除。这个程序还没有在很多光驱上测试过，第一次使用请先用不重要的光盘试。", "This is a write-once disc: whatever you write can't be erased. This app hasn't been tested with many drives yet, so try it with an unimportant disc first.")
                 : L("这个程序还没有在很多光驱上测试过，第一次使用请先用不重要的光盘试，或先备份光盘上的文件。", "This app hasn't been tested with many drives yet. Try it with an unimportant disc first, or back up the files on this disc."))
        }
        .alert(L("新建文件夹", "New Folder"), isPresented: $model.askingFolderName) {
            TextField(L("名称", "Name"), text: $model.newFolderName)
            Button(L("新建", "Create")) { model.makeFolder(named: model.newFolderName) }
            Button(L("取消", "Cancel"), role: .cancel) {}
        }
        .alert(L("这个名字不能用", "This Name Can't Be Used"), isPresented: Binding(get: { model.rejectedName != nil }, set: { if !$0 { model.rejectedName = nil } }),
               presenting: model.rejectedName) { rejected in
            Button(L("用建议的名字", "Use Suggested Name")) { rejected.useSuggestion() }
            Button(L("取消", "Cancel"), role: .cancel) {}
        } message: { rejected in
            Text(rejected.explanation + "\n\n" + L("可以改成“\(rejected.suggestion)”。", "You could use “\(rejected.suggestion)” instead."))
        }
        .alert(L("格式化空白盘", "Format the Blank Disc"), isPresented: $model.askingDiscName) {
            TextField(L("光盘名字", "Disc name"), text: $model.newDiscName)
            Button(L("格式化", "Format")) { Task { await model.formatDisc(named: model.newDiscName) } }
            Button(L("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(formatNotice)
        }
        .confirmationDialog(deleteTitle, isPresented: $model.confirmingDelete) {
            Button(L("删除", "Delete"), role: .destructive) { model.delete(model.selectedEntries) }
        } message: {
            Text(model.info?.isWriteOnce == true ? L("一次性写入盘上的内容不会真正擦掉，只是不再显示，空间也不会释放。", "On a write-once disc nothing is really erased: deleted items are only hidden, and their space isn't freed.") : L("删除后不能恢复。", "This can't be undone."))
        }
        .confirmationDialog(L("修复这张光盘？", "Repair This Disc?"), isPresented: $model.confirmingRepair, titleVisibility: .visible) {
            Button(L("修复光盘", "Repair Disc")) { Task { await model.repairInterruptedWrite() } }
            Button(L("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(L("修复会在光盘末尾重新写一份文件目录，只占很少的空间，不改动已有的文件。上次没写完的文件找不回来，修复后请重新添加。\n\n建议先把重要的文件导出到 Mac。",
                   "Repairing records the file table again at the end of the disc. It takes very little space and doesn't change any existing file. Files that weren't finished can't be recovered; add them again afterwards.\n\nExport important files to this Mac first."))
        }
        .confirmationDialog(repairDirectoryTitle, isPresented: $model.confirmingDirectoryRepair, titleVisibility: .visible) {
            Button(L("开始修复", "Start Repair")) { Task { await model.repairCurrentDirectory() } }
                .disabled(!model.canRepairDirectory)
            Button(L("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(model.info?.isWriteOnce == true
                 ? L("请先把光盘上的文件导出备份。修复会向光盘追加当前目录信息，保持原有文件内容，并占用少量剩余空间。",
                     "Export and back up the files on this disc first. Repair appends information for the current folder, keeps the existing file contents, and uses a small amount of remaining space.")
                 : L("请先把光盘上的文件导出备份。修复会按规范重写当前目录信息，保持原有文件内容不变。",
                     "Export and back up the files on this disc first. Repair rewrites the current folder's entries to match the standard while keeping all file contents unchanged."))
        }
    }

    private var formatNotice: String {
        let ask = L("给光盘起个名字。", "Give the disc a name.")
        guard let disc = model.blankDisc, model.currentDrive != nil else { return ask }
        let cost = !disc.isRewritable ? L("\(disc.profile) 只能格式化一次，开始后不能反悔；中途断开光驱，这张盘就报废了。", "A \(disc.profile) can be formatted only once, and there's no going back. If the drive is disconnected midway, the disc is ruined.")
            : disc.needsLongFormat ? L("可能要十几分钟到一小时，开始后不能中途停止。", "It can take from a quarter of an hour to an hour and can't be stopped once it has begun.") : nil
        return [ask, cost, L("这个功能还没有在很多光驱上测试过，请先用不重要的盘试。", "This hasn't been tested with many drives yet, so try it with a disc you can spare first.")].compactMap { $0 }.joined(separator: L("", " "))
    }

    private var deleteTitle: String {
        let items = model.selectedEntries
        return items.count == 1 ? L("要删除“\(items[0].name)”吗？", "Delete “\(items[0].name)”?") : L("要删除这 \(items.count) 项吗？", "Delete These \(items.count) Items?")
    }

    private var repairDirectoryTitle: String {
        let name = model.pathComponents.last ?? model.info?.name ?? L("光盘", "Disc")
        return L("修复“\(name)”的目录兼容性？", "Repair Compatibility for Folder \(name)?")
    }

    /// Only in a window. In full screen the controls are part of the page (`PageBar`): there a
    /// window without a toolbar has the whole screen, and its title bar with the buttons to
    /// close and to leave full screen comes down with the menu bar. A toolbar would stay as a
    /// gray bar across the top, and one that is added there loses its items.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !model.isFullScreen {
            if model.info == nil { placeholder } else { controls }
        }
    }

    @ToolbarContentBuilder
    private var controls: some ToolbarContent {
        ToolbarItem(placement: .navigation) { BackButton() }
        ToolbarItem(placement: .principal) { SourceMenu() }
        ToolbarItem(placement: .primaryAction) {
            FilterField(text: $model.filter).frame(width: 170).disabled(model.isWorking)
        }
        groupSpacer
        ToolbarItem(placement: .primaryAction) { MoreMenu() }
    }

    /// The start page has its menu on the page. Without any item the title bar would get lower,
    /// and the window buttons would jump whenever a disc opens or closes.
    @ToolbarContentBuilder
    private var placeholder: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
        }
    }

    /// Keeps neighbours in separate glass capsules.
    @ToolbarContentBuilder
    private var groupSpacer: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
    }
}

private struct ReportBox: Identifiable {
    let id = UUID()
    let report: CheckReport
}

/// While something is running the window stays open: closing it would quit the app.
private struct WindowLock: NSViewRepresentable {
    let locked: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let locked = locked
        DispatchQueue.main.async {
            guard let window = view.window, window.styleMask.contains(.closable) == locked else { return }
            if locked { window.styleMask.remove(.closable) } else { window.styleMask.insert(.closable) }
        }
    }
}

// MARK: - Toolbar

/// The toolbar's controls as part of the page, for full screen.
struct PageBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            SourceMenu().menuStyle(.button).glassButton().fixedSize()
            HStack(spacing: 8) {
                BackButton().glassButton(.circle)
                Spacer()
                FilterField(text: $model.filter, large: true).frame(width: 190).disabled(model.isWorking)
                MoreMenu().menuStyle(.button).glassButton(.circle).fixedSize()
            }
            .labelStyle(RoundIcon())
        }
        .controlSize(.large)
        .padding(.horizontal, 12)
        .frame(height: 52)
    }
}

/// Makes a round button as tall as the capsules next to it.
private struct RoundIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.icon.frame(width: 18, height: 18) }
}

struct BackButton: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Button { Task { await model.goUp() } } label: { Label(L("上一级", "Back"), systemImage: "chevron.left") }
            .help(L("回到上一级文件夹", "Go to the enclosing folder"))
            .disabled(model.pathComponents.isEmpty || model.isWorking)
    }
}

/// Narrows the list down to matching names. `searchable` would take up half the toolbar.
struct FilterField: NSViewRepresentable {
    @Binding var text: String
    var large = false

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = L("在此文件夹中查找", "Find in this folder")
        field.delegate = context.coordinator
        if large { field.controlSize = .large }
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        field.isEnabled = context.environment.isEnabled
        if field.stringValue != text, !Self.isComposing(field) { field.stringValue = text }
    }

    /// Letters typed for an input method, such as pinyin, before a word has been chosen.
    private static func isComposing(_ field: NSSearchField) -> Bool { (field.currentEditor() as? NSTextView)?.hasMarkedText() == true }

    @MainActor static func focus() {
        func find(_ view: NSView) -> NSSearchField? { (view as? NSSearchField) ?? view.subviews.lazy.compactMap(find).first }
        guard let window = NSApp.keyWindow,
              let field = window.toolbar?.items.lazy.compactMap({ $0.view.flatMap(find) }).first ?? window.contentView.flatMap(find) else { return }
        window.makeFirstResponder(field)
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField, !FilterField.isComposing(field) else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

/// Which drive or disc image is shown, and everything needed to switch.
struct SourceMenu: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Menu {
            Section(L("光驱", "Drives")) {
                if model.drives.isEmpty { Text(L("没有连接光驱", "No drive connected")) }
                ForEach(model.drives) { d in
                    choice(.drive(d), d.hasDisc || model.source == .drive(d) ? d.displayName : L("\(d.displayName)（没有光盘）", "\(d.displayName) (no disc)"))
                        .disabled(!d.hasDisc && model.source != .drive(d))
                }
            }
            Section(L("镜像文件", "Disc Images")) {
                ForEach(model.images, id: \.self) { choice(.image($0), $0.lastPathComponent) }
                Button(L("打开镜像…", "Open Disc Image…")) { model.openImagePanel() }
            }
            if !model.drives.isEmpty {
                Divider()
                ForEach(model.drives) { d in
                    Button(d.hasDisc || model.source == .drive(d) ? L("推出“\(d.shortName)”里的光盘", "Eject the Disc in “\(d.shortName)”")
                                                                  : L("打开“\(d.shortName)”的托盘", "Open the Tray of “\(d.shortName)”")) { Task { await model.eject(d) } }
                }
            }
        } label: {
            Label(title, systemImage: symbol).labelStyle(.titleAndIcon).lineLimit(1)
        }
        .help(L("选择光驱或光盘镜像", "Choose a drive or a disc image"))
        .disabled(model.isWorking)
    }

    private func choice(_ s: Source, _ title: String) -> some View {
        Toggle(title, isOn: Binding(get: { model.source == s }, set: { _ in Task { await model.open(s) } }))
    }

    private var title: String {
        switch model.source {
        case .drive(let d): return d.shortName
        case .image(let u): return u.lastPathComponent
        case nil: return model.drives.first?.shortName ?? L("没有连接光驱", "No Drive Connected")
        }
    }

    private var symbol: String {
        if case .image = model.source { return "opticaldisc" }
        return "opticaldiscdrive"
    }
}

/// What isn't needed every day.
struct MoreMenu: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Menu {
            Button(L("新建文件夹…", "New Folder…")) { model.askForFolderName() }.disabled(!model.canWrite)
            Button(L("导出此文件夹的全部内容…", "Export Everything in This Folder…")) { model.exportPanel(model.entries) }
                .disabled(model.entries.isEmpty)
            Divider()
            SortMenu()
            Divider()
            Button(L("检查光盘", "Check Disc")) { Task { await model.runCheck() } }
            if model.info?.interruption != nil {
                Button(L("修复光盘…", "Repair Disc…")) { model.confirmingRepair = true }
            }
            Button(L("修复当前目录兼容性…", "Repair Current Folder Compatibility…")) { model.confirmingDirectoryRepair = true }
                .disabled(!model.canRepairDirectory)
            Button(L("刷新", "Refresh")) { Task { await model.refresh() } }
            Divider()
            if let d = model.currentDrive {
                Button(L("推出光盘", "Eject Disc")) { Task { await model.eject(d) } }
            }
            Button(L("关闭光盘", "Close Disc")) { Task { await model.closeSource() } }
        } label: { Label(L("更多", "More"), systemImage: "ellipsis") }
            .menuIndicator(.hidden)
            .help(L("排序、检查、修复和关闭", "Sort, check, repair and close"))
            .disabled(model.isWorking)
    }
}

// MARK: - Sheets

struct CheckReportView: View {
    let report: CheckReport
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(report.isClean ? L("检查通过", "No Problems Found") : L("发现 \(report.problems.count) 个问题", "\(report.problems.count) Problems Found"),
                  systemImage: report.isClean ? "checkmark.seal.fill" : "exclamationmark.octagon.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(report.isClean ? .green : .red)
            Text(L("\(report.files) 个文件，\(report.directories) 个文件夹", "\(report.files) files, \(report.directories) folders")).foregroundStyle(.secondary)
            if !report.problems.isEmpty || !report.notes.isEmpty {
                List {
                    ForEach(report.problems, id: \.self) { Label($0, systemImage: "xmark.circle").foregroundStyle(.red) }
                    ForEach(report.notes, id: \.self) { Label($0, systemImage: "info.circle").foregroundStyle(.secondary) }
                }
                .frame(minHeight: 120, maxHeight: 260)
            }
            HStack { Spacer(); Button(L("好", "OK")) { dismiss() }.keyboardShortcut(.defaultAction).prominentButton() }
        }
        .padding(20)
        .frame(width: 480)
    }
}

/// “Sort By” and “Ascending / Descending”, as in the Finder's View menu.
struct SortMenu: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Picker(L("排序方式", "Sort By"), selection: $model.sortKey) {
            ForEach(EntrySort.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Picker(L("顺序", "Order"), selection: $model.sortAscending) {
            Text(L("升序", "Ascending")).tag(true)
            Text(L("降序", "Descending")).tag(false)
        }
    }
}
