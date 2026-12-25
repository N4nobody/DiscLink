import SwiftUI
import UDFKit

/// No disc is open: say what to do next, what is being read, or why it didn't work.
struct DiscStage: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            DiscArt(look: hasDisc ? .disc : .outline, fraction: model.busy?.fraction, working: model.busy != nil)
                .frame(width: 168, height: 168)
                .overlay(alignment: .bottomTrailing) { badge }
                .padding(.bottom, 22)
            if let busy = model.busy {
                working(busy)
            } else if model.foreignDisc {
                foreign
            } else if model.interruptedDisc {
                interrupted
            } else if let error = model.openError {
                message(L("无法读取这张光盘", "Can't Read This Disc"), error) {
                    if let s = model.source { button(L("重试", "Try Again"), main: true) { Task { await model.open(s) } } }
                }
            } else {
                start
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { DiscGlow(height: 340) }
    }

    private var hasDisc: Bool { model.busy != nil || model.source != nil || model.drives.contains(where: \.hasDisc) }

    @ViewBuilder
    private var badge: some View {
        if model.busy == nil, model.interruptedDisc || (model.openError != nil && !model.foreignDisc) {
            Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor).font(.system(size: 34))
                .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
        }
    }

    // MARK: States

    @ViewBuilder
    private var start: some View {
        if let d = model.drives.first(where: \.hasDisc) {
            message(L("光驱里有一张光盘", "There's a Disc in the Drive"), d.displayName) {
                button(L("打开光盘", "Open Disc"), main: true) { Task { await model.open(.drive(d)) } }
                button(L("推出", "Eject")) { Task { await model.eject(d) } }
                openImage
            }
        } else if let d = model.drives.first {
            message(L("放入光盘，会自动打开", "Insert a Disc to Open It"), formats) {
                button(L("打开托盘", "Open Tray"), main: true) { Task { await model.eject(d) } }
                openImage
            }
        } else {
            message(L("连接光驱，或打开一个光盘镜像", "Connect a Drive or Open a Disc Image"), formats) { openImage }
        }
    }

    private var formats: String {
        L("支持 Windows“类似于 USB 闪存驱动器”格式的光盘", "Works with discs formatted in Windows as “Like a USB flash drive”")
    }

    private var openImage: some View { button(L("打开镜像…", "Open Disc Image…"), main: model.drives.isEmpty) { model.openImagePanel() } }

    private func working(_ busy: Busy) -> some View {
        message(busy.title, busy.detail ?? " ") {
            if busy.cancel != nil {
                let stopping = busy.cancel?.isCancelled == true
                button(stopping ? L("正在取消…", "Cancelling…") : L("取消", "Cancel")) { model.cancelOperation() }
                    .keyboardShortcut(.cancelAction).disabled(stopping)
            }
        }
        .monospacedDigit()
    }

    /// The disc is fine, just not for this app; point to where it does work.
    private var foreign: some View {
        let isDrive = model.currentDrive != nil
        return message(isDrive ? L("这张光盘不是 UDF 格式", "This Isn't a UDF Disc") : L("这个镜像不是 UDF 格式", "This Isn't a UDF Disc Image"),
                       isDrive
                           ? L("\(AppName.display)负责 Windows“类似于 USB 闪存驱动器”格式的光盘。这张盘已经交还给 macOS：普通的数据盘、音乐 CD 和影碟，过几秒就能照常在访达里使用。如果是空白盘，请先在 Windows 上格式化。",
                               "\(AppName.display) works with discs formatted in Windows as “Like a USB flash drive”. This one has been handed back to macOS: data discs, music CDs and movies will be in the Finder in a few seconds, as usual. If it's blank, format it in Windows first.")
                           : L("可以在访达里双击它，让 macOS 试着打开。", "Try double-clicking it in the Finder to open it with macOS.")) {
            button(isDrive ? L("在访达中打开", "Open in Finder") : L("在访达中显示", "Show in Finder"), main: true) { model.revealForeignDisc() }
        }
        .help(model.openError ?? "")
    }

    /// There is no file table where it should be. The earlier files can usually still be found.
    private var interrupted: some View {
        message(L("上次写入没有完成", "The Last Write Didn't Finish"),
                L("写入时如果断电、拔线或程序意外退出，光盘的文件目录就没有写完，所以现在打不开。之前写好的文件一般还在盘上，可以往回找出来。\n\n查找只读取光盘，不会改动它；数据多的盘可能要几分钟。",
                  "If the power fails, the drive is unplugged or the app quits unexpectedly during a write, the disc's file table is left unfinished, so it can't be opened now. The files written before that are usually still there and can be found.\n\nSearching only reads the disc and never changes it. It can take a few minutes on a disc with a lot of data.")) {
            button(L("查找之前的文件", "Find the Earlier Files"), main: true) { Task { await model.recoverFiles() } }
        }
        .help(model.openError ?? "")
    }

    // MARK: Pieces

    private func message(_ title: String, _ detail: String, @ViewBuilder actions: () -> some View) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.title.weight(.semibold))
            Text(detail).foregroundStyle(.secondary).frame(maxWidth: 460)
            HStack(spacing: 10) { actions() }.controlSize(.large).glassGroup().padding(.top, 12)
        }
        .multilineTextAlignment(.center)
    }

    @ViewBuilder
    private func button(_ title: String, main: Bool = false, _ run: @escaping () -> Void) -> some View {
        if main { Button(title, action: run).prominentButton() } else { Button(title, action: run).glassButton() }
    }
}
