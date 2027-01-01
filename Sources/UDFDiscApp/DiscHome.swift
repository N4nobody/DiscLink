// SPDX-License-Identifier: GPL-3.0-or-later
import QuickLook
import SwiftUI
import UDFKit

/// An open disc: the disc and its actions on top, its files below.
struct DiscHome: View {
    @EnvironmentObject var model: AppModel
    let info: VolumeInfo

    /// The disc has the stage in its top folder; in subfolders and while scrolling the files do.
    private var compact: Bool { model.headerCollapsed || !model.pathComponents.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            if model.isFullScreen { PageBar() }
            DiscHeader(info: info, compact: compact)
            if let i = info.interruption { InterruptionBanner(interruption: i) }
            FileTable()
                .edgeBar(.bottom) { ActionBar(info: info) }
                .allowsHitTesting(!model.isWorking)
        }
        .background { DiscGlow(tint: info.tint, height: compact ? 150 : 300) }
        .overlay {
            if model.dropTargeted { DropHighlight().allowsHitTesting(false).ignoresSafeArea() }
        }
        .animation(.smooth(duration: 0.3), value: compact)
        .animation(.smooth(duration: 0.25), value: model.showsActivity)
        // The list takes drops itself; this is for the disc above it.
        .dropDestination(for: URL.self) { urls, _ in
            guard model.canWrite else { return false }
            model.add(urls.map { ($0 as NSURL).filePathURL ?? $0 })
            return true
        } isTargeted: { model.dropTargeted = $0 && model.canWrite }
    }
}

// MARK: - Header

struct DiscHeader: View {
    @EnvironmentObject var model: AppModel
    let info: VolumeInfo
    let compact: Bool

    private var activity: Busy? { model.showsActivity ? model.activity : nil }

    var body: some View {
        HStack(spacing: compact ? 12 : 24) {
            Button { model.showDisc() } label: {
                DiscArt(fraction: activity == nil ? info.usedFraction : activity?.fraction, tint: activity == nil ? info.tint : .accentColor, working: activity != nil)
                    .frame(width: compact ? 38 : 124, height: compact ? 38 : 124)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(compact && !model.isWorking)   // not `disabled`, which would dim the disc
            .help(info.storageHelp)
            .accessibilityLabel(info.knowsUsage ? L("\(info.name)，已用 \(Int(info.usedFraction * 100))%", "\(info.name), \(Int(info.usedFraction * 100))% used") : info.name)

            if let activity {
                ActivityStatus(busy: activity, compact: compact, cancel: model.canCancelActivity ? { model.cancelOperation() } : nil)
            } else if compact {
                strip
            } else {
                details
            }
        }
        .padding(.horizontal, compact ? 16 : 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: compact ? 58 : 158)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(info.name).font(.system(size: 28, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 6) {
                Text(info.mediaSummary).foregroundStyle(.secondary)
                    .help("\(info.abilities)\n\(info.layout)，UDF \(info.revision)")
                if let r = info.readOnlyReason, info.interruption == nil {   // the banner explains an interruption
                    Label(L("只读：\(r)", "Read-only: \(r)"), systemImage: "lock.fill").foregroundStyle(.orange).help(info.abilities)
                }
            }
            .lineLimit(1)
            space.monospacedDigit().lineLimit(1).help(info.storageHelp)
            HStack(spacing: 8) {
                if info.readOnlyReason == nil {
                    AddButton()
                    NewFolderButton().labelStyle(.iconOnly).glassButton()
                }
                if info.readOnlyReason == nil { exportAll.glassButton() } else { exportAll.prominentButton() }
                leave.glassButton()
            }
            .controlSize(.large)
            .glassGroup()
            .padding(.top, 8)
        }
        .transition(.opacity)
    }

    /// What still fits; on a disc that takes nothing more, how much is on it.
    private var space: Text {
        if info.readOnlyReason == nil || info.interruption != nil {
            Text(L("还能放 ", "")) + Text(fmt(info.free)).fontWeight(.semibold) + Text(L("，共 \(fmt(info.total))", " free of \(fmt(info.total))")).foregroundStyle(.secondary)
        } else if info.knowsUsage {
            Text(L("已用 ", "")) + Text(fmt(info.used)).fontWeight(.semibold) + Text(L("，共 \(fmt(info.total))", " used of \(fmt(info.total))")).foregroundStyle(.secondary)
        } else {
            Text(L("容量 \(fmt(info.total))", "\(fmt(info.total)) capacity")).foregroundStyle(.secondary)
        }
    }

    private var exportAll: some View {
        Button { model.exportPanel(model.entries) } label: { Label(L("全部导出", "Export All"), systemImage: "square.and.arrow.down") }
            .help(L("把整张盘的内容复制到 Mac", "Copy everything on the disc to this Mac"))
            .disabled(model.entries.isEmpty || model.isWorking)
    }

    @ViewBuilder
    private var leave: some View {
        if let d = model.currentDrive {
            Button { Task { await model.eject(d) } } label: { Label(L("推出", "Eject"), systemImage: "eject.fill") }
                .help(L("推出光盘", "Eject Disc")).disabled(model.isWorking)
        } else {
            Button { Task { await model.closeSource() } } label: { Label(L("关闭", "Close"), systemImage: "xmark") }
                .help(L("关闭这个镜像", "Close this disc image")).disabled(model.isWorking)
        }
    }

    private var strip: some View {
        HStack(spacing: 10) {
            PathBar()
            Spacer(minLength: 8)
            if let r = info.readOnlyReason {
                Label(L("只读", "Read-only"), systemImage: "lock.fill").foregroundStyle(.orange).help(r)
            } else {
                Text(L("还能放 \(fmt(info.free))", "\(fmt(info.free)) free")).foregroundStyle(.secondary).monospacedDigit().help(info.storageHelp)
                NewFolderButton().labelStyle(.iconOnly).glassButton()
                AddButton()
            }
        }
        .lineLimit(1)
        .glassGroup()
        .transition(.opacity)
    }
}

struct AddButton: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Button { model.addPanel() } label: { Label(L("添加文件", "Add Files"), systemImage: "plus").labelStyle(.titleAndIcon) }
            .prominentButton()
            .help(L("把 Mac 上的文件或文件夹写入光盘（也可以直接拖进窗口）", "Write files or folders from this Mac to the disc (you can also drag them into the window)"))
            .disabled(!model.canWrite)
    }
}

struct NewFolderButton: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Button { model.askForFolderName() } label: { Label(L("新建文件夹", "New Folder"), systemImage: "folder.badge.plus") }
            .help(L("在光盘上新建文件夹", "Create a folder on the disc"))
            .disabled(!model.canWrite)
    }
}

/// What is running, next to the turning disc whose ring shows how far it has got.
struct ActivityStatus: View {
    let busy: Busy
    let compact: Bool
    let cancel: (() -> Void)?

    var body: some View {
        let stopping = busy.cancel?.isCancelled == true
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: compact ? 1 : 6) {
                Text(busy.title).font(compact ? .headline : .system(size: 22, weight: .semibold)).lineLimit(compact ? 1 : 2).truncationMode(.middle)
                if let detail = busy.detail {
                    Text(detail).font(compact ? .callout : .body).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                if !compact, let cancel { button(stopping, cancel).controlSize(.large).padding(.top, 8) }
            }
            Spacer(minLength: 8)
            if compact, let cancel { button(stopping, cancel) }
        }
        .transition(.opacity)
        .accessibilityElement(children: .contain)
    }

    private func button(_ stopping: Bool, _ cancel: @escaping () -> Void) -> some View {
        Button(stopping ? L("正在取消…", "Cancelling…") : L("取消", "Cancel"), action: cancel)
            .glassButton()
            .keyboardShortcut(.cancelAction)
            .disabled(stopping)
    }
}

struct PathBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            crumb(model.info?.name ?? L("光盘", "Disc"), path: "")
            ForEach(Array(model.pathComponents.enumerated()), id: \.offset) { i, name in
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                crumb(name, path: model.pathComponents.prefix(i + 1).joined(separator: "/"))
            }
        }
        .lineLimit(1)
        .truncationMode(.middle)
    }

    private func crumb(_ title: String, path: String) -> some View {
        let current = path == model.pathComponents.joined(separator: "/")
        return Button { Task { await model.go(to: path) } } label: { Text(title).font(.headline).fontWeight(current ? .semibold : .regular) }
            .buttonStyle(.borderless)
            .foregroundStyle(current ? .primary : .secondary)
            .disabled(model.isWorking)
    }
}

/// The disc's last write was cut off: say which state is shown and offer the repair.
struct InterruptionBanner: View {
    @EnvironmentObject var model: AppModel
    let interruption: UDFVolume.Interruption

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("上次写入没有完成", "The last write didn't finish")).fontWeight(.semibold)
                // Not fixedSize: the bar is also measured very narrow, and would push the list out of the window.
                Text(detail).foregroundStyle(.secondary).lineLimit(3).help(detail)
            }
            Spacer(minLength: 8)
            Button(L("修复光盘…", "Repair Disc…")) { model.confirmingRepair = true }
                .disabled(model.busy != nil)
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: 12))
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    private var detail: String {
        let when = interruption.lastGoodWrite.map { $0.formatted(date: .abbreviated, time: .shortened) }
        return (when.map { L("这里是截至 \($0) 的文件，没写完的不在其中。", "These are the files as of \($0), without the unfinished ones.") }
                ?? L("没写完的文件不在这里。", "The unfinished files aren't shown."))
            + L("修复前，Windows 可能打不开这张盘。", " Until it's repaired, Windows may be unable to open this disc.")
    }
}

// MARK: - Files

struct FileTable: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        DiscFileTable(model: model)
            // Rows fade out above the bottom bar instead of being cut off.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14)
                }
            }
            .overlay {
                if model.entries.isEmpty {
                    ContentUnavailableView {
                        Label(L("这个文件夹是空的", "This Folder Is Empty"), systemImage: model.canWrite ? "tray.and.arrow.down" : "folder")
                    } description: {
                        if model.canWrite { Text(L("把文件拖到这里，或点“添加文件”，就会写入光盘。", "Drag files here, or click “Add Files”, to write them to the disc.")) }
                    }
                    .allowsHitTesting(false)
                } else if model.displayedEntries.isEmpty {
                    ContentUnavailableView.search(text: model.filter).allowsHitTesting(false)
                }
            }
            .quickLookPreview($model.previewURL)
    }
}

// MARK: - Bottom bar

/// Says what is in the folder; with a selection, offers what can be done with it.
struct ActionBar: View {
    @EnvironmentObject var model: AppModel
    let info: VolumeInfo

    var body: some View {
        HStack(spacing: 8) {
            if model.showsActivity {
                if model.busy?.writes == true {
                    Label(L("写入过程中请不要弹出光盘或拔掉光驱。", "Don't eject the disc or unplug the drive while writing."), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary).padding(.vertical, 6)
                }
            } else {
                if let w = info.warnings.first {
                    Label(w, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .help(info.warnings.joined(separator: "\n"))
                        .glassCapsule()
                }
                if let drag = model.dragExport {
                    DragExportStatus(drag: drag) { model.cancelDragExports() }.glassCapsule()
                } else if model.selection.isEmpty {
                    Text(summary).foregroundStyle(.secondary).monospacedDigit().padding(.vertical, 6)
                } else {
                    selectionActions.glassCapsule(interactive: true)
                }
            }
        }
        .font(.callout)
        .lineLimit(1)
        .glassGroup()
        .frame(maxWidth: .infinity)
        .frame(height: 34)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .animation(.smooth(duration: 0.2), value: model.selection.isEmpty)
    }

    private var selectionActions: some View {
        HStack(spacing: 14) {
            Text(selected).foregroundStyle(.secondary).monospacedDigit()
            if let e = model.previewableEntry {
                action(L("预览", "Quick Look"), "eye", L("不导出，直接看内容（空格）", "Look at it without exporting it (Space)")) { Task { await model.preview(e) } }
            }
            action(L("导出", "Export"), "square.and.arrow.down", L("把选中的项目复制到 Mac，也可以拖到访达或桌面", "Copy the selected items to this Mac, or drag them to Finder or the desktop")) {
                model.exportPanel(model.selectedEntries)
            }
            if model.renamableEntry != nil {
                action(L("重命名", "Rename"), "pencil", L("给选中的项目换个名字（回车）", "Give the selected item another name (Return)")) { model.askForNewName() }
            }
            if info.readOnlyReason == nil {
                action(L("删除", "Delete"), "trash", L("从光盘上删除选中的项目", "Delete the selected items from the disc")) { model.confirmingDelete = true }
            }
        }
        .disabled(model.isWorking)
    }

    private func action(_ title: String, _ symbol: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Label(title, systemImage: symbol).labelStyle(.titleAndIcon) }.buttonStyle(.borderless).fixedSize().help(help)
    }

    private var summary: String {
        let all = model.entries.count, shown = model.displayedEntries.count
        return shown == all ? L("\(all) 项", all == 1 ? "1 item" : "\(all) items") : L("找到 \(shown) 项，共 \(all) 项", "\(shown) of \(all) items")
    }

    private var selected: String {
        let items = model.selectedEntries
        let bytes = items.filter { !$0.isDirectory }.reduce(UInt64(0)) { $0 &+ $1.size }
        return bytes > 0 ? L("已选 \(items.count) 项，共 \(fmt(bytes))", "\(items.count) selected, \(fmt(bytes))") : L("已选 \(items.count) 项", "\(items.count) selected")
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

extension VolumeInfo {
    /// Orange once the disc is nearly full.
    var tint: Color { usedFraction > 0.9 ? .orange : .accentColor }
    var storageHelp: String {
        knowsUsage
            ? L("已用 \(fmt(used))，可用 \(fmt(free))，共 \(fmt(total))", "\(fmt(used)) used, \(fmt(free)) available, \(fmt(total)) total")
            : L("容量 \(fmt(total))", "\(fmt(total)) capacity")
    }
}

/// Sizes come from the disc, so a damaged one can claim anything.
func fmt(_ n: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file) }
