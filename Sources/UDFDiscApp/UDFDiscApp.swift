// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import UDFKit

enum AppName {
    /// Shown in the menu bar, the window and the Finder (the bundle uses the same name).
    static var display: String { L("光盘通", "DiscLink") }
}

/// The project's web pages; opened in the browser, and only when asked for.
enum Links {
    static let project = "https://github.com/N4nobody/DiscLink"
    static var guide: String { project + "/blob/main/docs/" + L("guide.md", "guide.en.md") }
    static let releases = project + "/releases"
    static let issues = project + "/issues"
    static func open(_ link: String) { if let url = URL(string: link) { NSWorkspace.shared.open(url) } }
}

@main
struct UDFDiscApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    init() {
        // An image path on the command line is ours to open. AppKit would take it for a document and show no window.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
    }

    var body: some Scene {
        Window(AppName.display, id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 680, minHeight: 460)
                .onAppear {
                    delegate.model = model
                    // `UDFDiscApp <image>` opens an image straight away (handy for testing).
                    let images = CommandLine.arguments.dropFirst().filter {
                        !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0)   // skip values like -AppleLanguages (en)
                    }
                    model.didLaunch(openingImage: !images.isEmpty)
                    for arg in images { model.addImage(URL(fileURLWithPath: arg)) }
                }
        }
        .defaultSize(width: 880, height: 640)
        .windowToolbarStyle(.unified(showsTitle: false))   // the name is next to the disc
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(L("添加文件…", "Add Files…")) { model.addPanel() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(!model.acceptsCommands || !model.canWrite)
                Button(L("新建文件夹…", "New Folder…")) { model.askForFolderName() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(!model.acceptsCommands || !model.canWrite)
                Divider()
                Button(L("打开", "Open")) { Task { await model.activate(model.selection) } }
                    .keyboardShortcut(.downArrow, modifiers: .command)
                    .disabled(!model.acceptsCommands || model.selection.count != 1)
                Button(L("预览", "Quick Look")) { if let e = model.previewableEntry { Task { await model.preview(e) } } }
                    .keyboardShortcut("y")
                    .disabled(!model.acceptsCommands || model.previewableEntry == nil)
                Button(L("重命名", "Rename")) { model.askForNewName() }
                    .disabled(!model.acceptsCommands || model.renamableEntry == nil)
                Button(L("导出…", "Export…")) { model.exportPanel(model.selectedEntries) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(!model.acceptsCommands || model.selection.isEmpty)
                Button(L("删除…", "Delete…")) { model.confirmingDelete = true }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(!model.acceptsCommands || !model.canWrite || model.selection.isEmpty)
                Divider()
                Button(L("打开镜像…", "Open Disc Image…")) { model.openImagePanel() }.keyboardShortcut("o").disabled(model.isWorking)
                Button(L("格式化空白盘…", "Format Blank Disc…")) { model.askToFormat() }.disabled(model.blankDisc == nil || model.isWorking)
                Button(L("推出光盘", "Eject Disc")) {
                    if let d = model.currentDrive { Task { await model.eject(d) } }
                }
                .keyboardShortcut("e")
                .disabled(model.currentDrive == nil || model.isWorking)
                Button(L("关闭光盘", "Close Disc")) { Task { await model.closeSource() } }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                    .disabled(model.source == nil || model.isWorking)
            }
            CommandGroup(after: .textEditing) {
                Button(L("在此文件夹中查找", "Find in This Folder")) { FilterField.focus() }
                .keyboardShortcut("f")
                .disabled(!model.acceptsCommands)
            }
            // View menu: Sort By, like the Finder.
            CommandGroup(after: .toolbar) {
                Divider()
                SortMenu().environmentObject(model)
                Divider()
                Button(L("上一级文件夹", "Enclosing Folder")) { Task { await model.goUp() } }
                    .keyboardShortcut(.upArrow, modifiers: .command)
                    .disabled(!model.acceptsCommands || model.pathComponents.isEmpty)
                Button(L("刷新", "Refresh")) { Task { await model.refresh() } }
                    .keyboardShortcut("r")
                    .disabled(!model.acceptsCommands)
            }
            CommandGroup(replacing: .help) {
                Button(L("使用说明", "User Guide")) { Links.open(Links.guide) }
                Button(L("查看新版本", "See New Versions")) { Links.open(Links.releases) }
                Button(L("报告问题", "Report a Problem")) { Links.open(Links.issues) }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Built as a plain executable, so make sure it behaves like a normal app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting now would freeze until the drive is done, so say what is going on instead.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard MainActor.assumeIsolated({ model?.busy?.writes == true }) else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = L("正在写入光盘", "The Disc Is Being Written")
        alert.informativeText = L("请等写入完成，或先取消写入，再退出。", "Wait until writing has finished, or cancel it first, then quit.")
        alert.addButton(withTitle: L("好", "OK"))
        alert.runModal()
        return .terminateCancel
    }

    /// Give the drive back to macOS before quitting.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.closeSynchronously() }
    }
}
