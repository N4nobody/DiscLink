import QuickLook
import SwiftUI
import UDFKit

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            Detail()
        }
        .sheet(isPresented: Binding(get: { model.busy != nil || model.preparingImport }, set: { _ in })) {
            if let conflict = model.importConflict {
                ImportConflictView(conflict: conflict).environmentObject(model)
            } else if let b = model.busy {
                ProgressSheet(busy: b, cancel: b.cancel == nil ? nil : { model.cancelOperation() })
            } else if model.preparingImport {
                ProgressSheet(busy: Busy(title: L("正在核对文件名…", "Checking filenames…"))) { model.cancelOperation() }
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
    }
}

private struct ReportBox: Identifiable {
    let id = UUID()
    let report: CheckReport
}

// MARK: - Sidebar

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: Binding(get: { model.source }, set: { s in
            if let s { Task { await model.open(s) } }
        })) {
            Section(L("光驱", "Drives")) {
                if model.drives.isEmpty {
                    Text(L("没有连接光驱", "No drive connected")).foregroundStyle(.secondary)
                }
                ForEach(model.drives) { d in
                    let isOpen = model.source == .drive(d) && model.info != nil
                    let hasDisc = !d.bsdName.isEmpty || model.source == .drive(d)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(d.shortName, systemImage: "opticaldiscdrive")
                                .lineLimit(1)
                            Text(isOpen ? "\(model.info?.mediaType ?? L("光盘", "Disc")) · \(L("已打开", "open"))"
                                        : (hasDisc ? L("有光盘", "Disc inserted") : L("没有光盘", "No disc")))
                                .font(.caption).foregroundStyle(.secondary).padding(.leading, 26)
                        }
                        .help(d.displayName)
                        Spacer()
                        // Like the Finder's sidebar: an eject button right on the drive's row.
                        Button { Task { await model.eject(d) } } label: {
                            Image(systemName: "eject.fill")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help(hasDisc ? L("推出光盘", "Eject Disc") : L("打开托盘", "Open Tray"))
                        .disabled(model.busy != nil)
                    }
                    .tag(Source.drive(d))
                    .selectionDisabled(!hasDisc)
                    .contextMenu {
                        Button(hasDisc ? L("推出光盘", "Eject Disc") : L("打开托盘", "Open Tray")) { Task { await model.eject(d) } }
                            .disabled(model.busy != nil)
                    }
                }
            }
            Section(L("镜像文件", "Disc Images")) {
                ForEach(model.images, id: \.self) { url in
                    Label(url.lastPathComponent, systemImage: "opticaldisc")
                        .help(url.path)
                        .tag(Source.image(url))
                }
                Button { model.openImagePanel() } label: {
                    Label(L("打开镜像…", "Open Disc Image…"), systemImage: "plus")
                }
                .buttonStyle(.borderless)
            }
        }
        .listStyle(.sidebar)
        // The list keeps showing a row as selected after the source is cleared in code (eject,
        // close); rebuilding it whenever the source changes keeps the highlight truthful.
        .id(model.source)
    }
}

// MARK: - Detail

struct Detail: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if let info = model.info {
                // The list runs edge to edge; path and status float over it as glass.
                FileTable()
                    .edgeBar(.top) { PathBar() }
                    .edgeBar(.bottom) { InfoBar(info: info) }
            } else if model.foreignDisc {
                ForeignDiscView(reason: model.openError ?? "", isDrive: model.currentDrive != nil)
            } else if let err = model.openError {
                ContentUnavailableView(L("无法读取这张光盘", "Can't Read This Disc"), systemImage: "exclamationmark.triangle", description: Text(err))
            } else {
                ContentUnavailableView {
                    Label(model.drives.isEmpty ? L("连接光驱，或打开一个光盘镜像", "Connect a Drive or Open a Disc Image") : L("把光盘放进光驱，会自动打开", "Insert a Disc to Open It"),
                          systemImage: model.drives.isEmpty ? "opticaldiscdrive" : "opticaldisc")
                } description: {
                    Text(L("支持 Windows“类似于 USB 闪存驱动器”格式的光盘", "Works with discs formatted in Windows as “Like a USB flash drive”"))
                } actions: {
                    Button(L("打开镜像…", "Open Disc Image…")) { model.openImagePanel() }.controlSize(.large)
                }
            }
        }
        .navigationTitle(model.info?.name ?? AppName.display)
        .navigationSubtitle(model.source?.title ?? "")
        .toolbar { toolbar }
        .alert(L("新建文件夹", "New Folder"), isPresented: $model.askingFolderName) {
            TextField(L("名称", "Name"), text: $model.newFolderName)
            Button(L("新建", "Create")) { model.makeFolder(named: model.newFolderName) }
            Button(L("取消", "Cancel"), role: .cancel) {}
        }
        .confirmationDialog(deleteTitle, isPresented: $model.confirmingDelete) {
            Button(L("删除", "Delete"), role: .destructive) { model.delete(model.selectedEntries) }
        } message: {
            Text(model.info?.isWriteOnce == true ? L("一次性写入盘上的内容不会真正擦掉，只是不再显示，空间也不会释放。", "On a write-once disc nothing is really erased: deleted items are only hidden, and their space isn't freed.") : L("删除后不能恢复。", "This can't be undone."))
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

    @ToolbarContentBuilder
    private var groupSpacer: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
    }

    private var deleteTitle: String {
        let items = model.selectedEntries
        return items.count == 1 ? L("要删除“\(items[0].name)”吗？", "Delete “\(items[0].name)”?") : L("要删除这 \(items.count) 项吗？", "Delete These \(items.count) Items?")
    }

    private var repairDirectoryTitle: String {
        let name = model.pathComponents.last ?? model.info?.name ?? L("光盘", "Disc")
        return L("修复“\(name)”的目录兼容性？", "Repair Compatibility for Folder \(name)?")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.info != nil {
            ToolbarItemGroup(placement: .navigation) {
                Button { Task { await model.goUp() } } label: { Label(L("上一级", "Back"), systemImage: "chevron.left") }
                    .help(L("回到上一级文件夹", "Go to the enclosing folder"))
                    .disabled(model.pathComponents.isEmpty)
            }
            // Separate groups so each gets its own glass capsule: write, export, delete, more.
            discActions
        }
    }

    /// Only shown while a disc is open, so nothing looks clickable when there is nothing to act on.
    @ToolbarContentBuilder
    private var discActions: some ToolbarContent {
        // The everyday action gets words and the prominent style; the rest stay icons with tooltips.
        ToolbarItem(placement: .primaryAction) {
            Button { model.addPanel() } label: { Label(L("添加文件", "Add Files"), systemImage: "plus").labelStyle(.titleAndIcon) }
                .prominentButton()
                .help(L("把 Mac 上的文件或文件夹写入光盘（也可以直接拖进窗口）", "Write files or folders from this Mac to the disc (you can also drag them into the window)"))
                .disabled(!model.canWrite)
        }
        groupSpacer
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.newFolderName = L("新建文件夹", "New Folder"); model.askingFolderName = true } label: { Label(L("新建文件夹", "New Folder"), systemImage: "folder.badge.plus") }
                .help(L("在光盘上新建文件夹", "Create a folder on the disc"))
                .disabled(!model.canWrite)
            Button { model.exportPanel(model.selectedEntries) } label: { Label(L("导出", "Export"), systemImage: "square.and.arrow.down") }
                .help(L("把选中的项目复制到 Mac，也可以拖到访达或桌面", "Copy the selected items to this Mac, or drag them to Finder or the desktop"))
                .disabled(model.selection.isEmpty || model.busy != nil)
        }
        groupSpacer
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.confirmingDelete = true } label: { Label(L("删除", "Delete"), systemImage: "trash") }
                .help(L("从光盘上删除选中的项目", "Delete the selected items from the disc"))
                .disabled(model.selection.isEmpty || !model.canWrite)
        }
        groupSpacer
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                SortMenu()
                Divider()
                Button(L("检查光盘", "Check Disc")) { Task { await model.runCheck() } }
                Button(L("修复当前目录兼容性…", "Repair Current Folder Compatibility…")) { model.confirmingDirectoryRepair = true }
                    .disabled(!model.canRepairDirectory)
                Button(L("刷新", "Refresh")) { Task { await model.refresh() } }
                Divider()
                if let d = model.currentDrive {
                    Button(L("推出光盘", "Eject Disc")) { Task { await model.eject(d) } }
                }
                Button(L("关闭光盘", "Close Disc")) { Task { await model.closeSource() } }
            } label: { Label(L("更多", "More"), systemImage: "ellipsis.circle") }
                .disabled(model.info == nil || model.busy != nil)
        }
    }
}

// MARK: - Path bar

struct PathBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack {
            HStack(spacing: 4) {
                crumb(model.info?.name ?? L("光盘", "Disc"), path: "", symbol: "opticaldisc")
                ForEach(Array(model.pathComponents.enumerated()), id: \.offset) { i, name in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    crumb(name, path: model.pathComponents.prefix(i + 1).joined(separator: "/"), symbol: "folder")
                }
            }
            .lineLimit(1)
            .glassCapsule(interactive: true)
            Spacer()
            if let info = model.info {
                Label(info.mediaSummary, systemImage: info.isWriteOnce ? "opticaldisc" : "arrow.triangle.2.circlepath")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("\(info.abilities)\n\(info.layout)，UDF \(info.revision)")
                    .glassCapsule()
            }
        }
        .glassGroup()
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func crumb(_ title: String, path: String, symbol: String) -> some View {
        Button { Task { await model.go(to: path) } } label: {
            Label(title, systemImage: symbol).labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(path == model.pathComponents.joined(separator: "/") ? .primary : .secondary)
    }
}

// MARK: - File table

struct FileTable: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        DiscFileTable(model: model)
        .overlay {
            if model.entries.isEmpty {
                ContentUnavailableView {
                    Label(L("这个文件夹是空的", "This Folder Is Empty"), systemImage: model.canWrite ? "tray.and.arrow.down" : "folder")
                } description: {
                    if model.canWrite { Text(L("把文件拖到这里，或点右上角的“添加文件”，就会写入光盘。", "Drag files here, or click “Add Files” at the top right, to write them to the disc.")) }
                }
                .allowsHitTesting(false)
            }
        }
        .quickLookPreview($model.previewURL)
        .overlay {
            if model.dropTargeted { DropHighlight().allowsHitTesting(false) }
        }

    }
}

// MARK: - Info bar

struct InfoBar: View {
    @EnvironmentObject var model: AppModel
    let info: VolumeInfo

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let r = info.readOnlyReason {
                    Label(L("只读：\(r)", "Read-only: \(r)"), systemImage: "lock.fill").foregroundStyle(.orange)
                } else {
                    Label(info.isWriteOnce ? L("可以继续添加", "Can add files") : L("可读写", "Read & write"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .help(info.abilities)
            .glassCapsule()
            if let w = info.warnings.first {
                Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    .help(info.warnings.joined(separator: "\n"))
                    .glassCapsule()
            }
            Spacer(minLength: 8)
            if let drag = model.dragExport {
                DragExportStatus(drag: drag) { model.cancelDragExports() }.glassCapsule()
            } else {
                Text(itemSummary).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 8)
            StorageMeter(info: info).fixedSize().glassCapsule()
        }
        .font(.callout)
        .lineLimit(1)
        .glassGroup()
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var itemSummary: String {
        let selected = model.selectedEntries
        if selected.isEmpty { return L("\(model.entries.count) 项", "\(model.entries.count) items") }
        let bytes = selected.filter { !$0.isDirectory }.reduce(UInt64(0)) { $0 &+ $1.size }
        return bytes > 0 ? L("已选 \(selected.count) 项，共 \(fmt(bytes))", "\(selected.count) selected, \(fmt(bytes))") : L("已选 \(selected.count) 项", "\(selected.count) selected")
    }
}

/// Files being dragged to the Finder: the copy runs on after the drop, so show that it does.
struct DragExportStatus: View {
    let drag: DragExport
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ProgressView(value: drag.fraction).progressViewStyle(.linear).frame(width: 70)
            Text(L("正在拷贝到 Mac", "Copying to this Mac"))
            Button(action: cancel) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(L("停止拷贝", "Stop copying"))
                .accessibilityLabel(L("停止拷贝", "Stop copying"))
        }
        .fixedSize()
        .help(drag.total > 0 ? "\(drag.name)\n\(fmt(drag.done)) / \(fmt(drag.total))" : drag.name)
    }
}

/// Used/total as a small bar, like the storage view in System Settings.
struct StorageMeter: View {
    let info: VolumeInfo

    var body: some View {
        let fraction = info.total > 0 ? Double(info.used) / Double(info.total) : 0
        HStack(spacing: 8) {
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .tint(fraction > 0.9 ? .orange : .accentColor)
                .frame(width: 90)
            Text(L("可用 \(fmt(info.free))", "\(fmt(info.free)) available")).monospacedDigit()
            Text(L("共 \(fmt(info.total))", "of \(fmt(info.total))")).foregroundStyle(.secondary).monospacedDigit()
        }
        .help(L("已用 \(fmt(info.used))，可用 \(fmt(info.free))，共 \(fmt(info.total))", "\(fmt(info.used)) used, \(fmt(info.free)) available, \(fmt(info.total)) total"))
    }
}

/// Sizes come from the disc, so a damaged one can claim anything.
func fmt(_ n: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file) }

// MARK: - Not a UDF disc

/// The disc is fine, just not for this app; point to where it does work.
struct ForeignDiscView: View {
    @EnvironmentObject var model: AppModel
    let reason: String
    let isDrive: Bool

    var body: some View {
        ContentUnavailableView {
            Label(isDrive ? L("这张光盘不是 UDF 格式", "This Isn't a UDF Disc") : L("这个镜像不是 UDF 格式", "This Isn't a UDF Disc Image"),
                  systemImage: "opticaldisc")
        } description: {
            Text(isDrive
                 ? L("\(AppName.display)负责 Windows“类似于 USB 闪存驱动器”格式的光盘。这张盘已经交还给 macOS：普通的数据盘、音乐 CD 和影碟，过几秒就能照常在访达里使用。如果是空白盘，请先在 Windows 上格式化。",
                     "\(AppName.display) works with discs formatted in Windows as “Like a USB flash drive”. This one has been handed back to macOS: data discs, music CDs and movies will be in the Finder in a few seconds, as usual. If it's blank, format it in Windows first.")
                 : L("可以在访达里双击它，让 macOS 试着打开。", "Try double-clicking it in the Finder to open it with macOS."))
        } actions: {
            Button(isDrive ? L("在访达中打开", "Open in Finder") : L("在访达中显示", "Show in Finder")) { model.revealForeignDisc() }.controlSize(.large)
        }
        .help(reason)
    }
}

// MARK: - Sheets

struct ProgressSheet: View {
    let busy: Busy
    var cancel: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(busy.title).font(.headline)
            if let fraction = busy.fraction {
                ProgressView(value: fraction)
                HStack {
                    // With two passes the byte count is the average of written and verified.
                    Text("\(fmt(min(busy.done / busy.passes, busy.total))) / \(fmt(busy.total))"
                         + (busy.verifying ? L("，正在校验", ", verifying") : ""))
                    Spacer()
                    if let left = busy.timeLeft { Text(left) }
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            if busy.writes {
                Text(L("写入过程中请不要弹出光盘或拔掉光驱。", "Don't eject the disc or unplug the drive while writing.")).font(.caption).foregroundStyle(.secondary)
            }
            if let cancel {
                let stopping = busy.cancel?.isCancelled == true
                HStack {
                    Spacer()
                    Button(stopping ? L("正在取消…", "Cancelling…") : L("取消", "Cancel"), action: cancel)
                        .keyboardShortcut(.cancelAction)
                        .disabled(stopping)
                }
            }
        }
        .padding(20)
        .frame(width: 380)
        .interactiveDismissDisabled()
    }
}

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
