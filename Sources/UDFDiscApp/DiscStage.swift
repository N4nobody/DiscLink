// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UDFKit

/// No disc is open. While there is none, a big one rises from the bottom of the window like an
/// invitation; once there is one, it moves to the middle, and the text says what is being read
/// or why it didn't work.
struct DiscStage: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var light = DiscLight()
    @StateObject private var stage = StageState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            let place = Placement(window: g.size, waiting: waiting, risen: stage.risen, targeted: stage.targeted)
            ZStack(alignment: .top) {
                DiscAura().frame(width: place.disc * 1.24, height: place.disc * 1.24)
                    .position(x: g.size.width / 2, y: place.center)
                    .opacity(waiting ? 1 : 0.55)
                DiscArt(fraction: model.busy?.fraction, working: model.busy != nil, showsRing: !waiting, light: light)
                    .overlay(alignment: .bottomTrailing) { badge.modifier(Appearing(visible: hasProblem, after: arrival, leaving: nil)) }
                    .frame(width: place.disc, height: place.disc)
                    .position(x: g.size.width / 2, y: place.center)
                let settled = Placement(window: g.size, waiting: false, risen: true, targeted: false)
                invitation.frame(width: g.size.width, height: g.size.height * 0.50 - Placement.titlebar).offset(y: Placement.titlebar)
                    .modifier(Appearing(visible: waiting, after: arrival))
                ZStack(alignment: .top) {
                    text.frame(width: g.size.width, height: max(0, g.size.height - settled.textTop), alignment: .top).offset(y: settled.textTop)
                    sourceMenu.position(x: g.size.width / 2, y: settled.menu)
                }
                .modifier(Appearing(visible: !waiting, after: arrival))
            }
            .contentShape(.rect)
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .spring(duration: 0.75, bounce: 0.18), value: waiting)
        .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.3), value: stage.targeted)
        .background { DiscGlow(height: 340) }
        .overlay { if stage.targeted { DropHighlight().allowsHitTesting(false).ignoresSafeArea() } }
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.isWorking, let url = urls.lazy.map({ ($0 as NSURL).filePathURL ?? $0 }).first(where: { $0.isFileURL && !$0.hasDirectoryPath }) else { return false }
            model.addImage(url)
            return true
        } isTargeted: { stage.targeted = $0 && !model.isWorking }
        .onAppear {
            guard !stage.risen else { return }
            withAnimation(reduceMotion ? nil : .spring(duration: 1.1, bounce: 0.16)) { stage.risen = true }
        }
    }

    /// Nothing to show yet, neither a disc nor a message about one.
    private var waiting: Bool { model.busy == nil && model.source == nil && model.openError == nil && !model.drives.contains(where: \.hasDisc) }

    /// How long the disc takes to get to its place; the text waits for it.
    private var arrival: Double { reduceMotion ? 0 : 0.4 }

    /// Fades in once the disc is there, and out right away, so nothing is ever drawn across it.
    private struct Appearing: ViewModifier {
        let visible: Bool
        let after: Double
        var leaving: Animation? = .easeOut(duration: 0.1)

        func body(content: Content) -> some View {
            content
                .opacity(visible ? 1 : 0)
                .animation(visible ? .easeOut(duration: 0.3).delay(after) : leaving, value: visible)
                .allowsHitTesting(visible)
                .disabled(!visible)
                .accessibilityHidden(!visible)
        }
    }

    /// Where things go. Everything hangs on the height of the window, so the picture stays the
    /// same whatever its shape: the big disc always starts halfway down and shows its hole above
    /// the bottom edge, and the smaller one always sits at the same level.
    private struct Placement {
        static let titlebar: CGFloat = 52
        let disc, center: CGFloat
        /// Around the smaller disc: the drive menu above it, the text below.
        var menu: CGFloat { center - disc / 2 - 42 }
        var textTop: CGFloat { center + disc / 2 + 24 }

        init(window: CGSize, waiting: Bool, risen: Bool, targeted: Bool) {
            if waiting {
                disc = window.height * 0.78
                center = window.height * (risen ? (targeted ? 0.46 : 0.50) : 1.05) + disc / 2
            } else {
                disc = min(220, max(150, window.height * 0.30))
                center = window.height * 0.37
            }
        }
    }

    @ViewBuilder
    private var text: some View {
        if let busy = model.busy {
            working(busy)
        } else if let blank = model.blankDisc {
            self.blank(blank)
        } else if model.foreignDisc {
            foreign
        } else if model.interruptedDisc {
            interrupted
        } else if let error = model.openError {
            message(model.formatFailed ? L("格式化没有完成", "The Disc Wasn't Formatted") : L("无法读取这张光盘", "Can't Read This Disc"), error) {
                if let s = model.source { button(L("重试", "Try Again"), main: true) { Task { await model.open(s) } } }
            }
        } else if let d = model.drives.first(where: \.hasDisc) {
            message(L("光驱里有一张光盘", "There's a Disc in the Drive"), d.displayName) {
                button(L("打开光盘", "Open Disc"), main: true) { Task { await model.open(.drive(d)) } }
                button(L("推出", "Eject")) { Task { await model.eject(d) } }
                openImage
            }
        }
    }

    private var hasProblem: Bool { model.busy == nil && (model.interruptedDisc || (model.openError != nil && !model.foreignDisc && model.blankDisc == nil)) }

    private var badge: some View {
        Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor).font(.system(size: 34))
            .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
    }

    // MARK: States

    @ViewBuilder
    private var invitation: some View {
        if let d = model.drives.first {
            welcome(L("放入光盘", "Insert a Disc")) {
                button(L("打开托盘", "Open Tray"), main: true) { Task { await model.eject(d) } }
                openImage
            }
        } else {
            welcome(L("接上光驱，放入光盘", "Connect a Drive, Insert a Disc")) { openImage }
        }
    }

    private func welcome(_ title: String, @ViewBuilder actions: () -> some View) -> some View {
        VStack(spacing: 10) {
            sourceMenu.padding(.bottom, 6)
            Text(stage.targeted ? L("松开，打开这个镜像", "Drop to Open This Image") : title).font(.system(size: 34, weight: .bold))
            Text(L("Windows“类似于 USB 闪存驱动器”格式的光盘会自动打开，镜像文件可以直接拖进来。",
                   "Discs formatted in Windows as “Like a USB flash drive” open automatically. Or drop an image here."))
                .foregroundStyle(.secondary).frame(maxWidth: 620)
            HStack(spacing: 10) { actions() }.controlSize(.extraLarge).glassGroup().padding(.top, 10)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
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

    /// Nothing on it yet: offer to format it the way Windows does.
    private func blank(_ disc: BlankDisc) -> some View {
        let isDrive = model.currentDrive != nil
        let purpose = L("格式化之后，就能像 U 盘一样往里放文件，在 Windows 上也能继续读写。", "Once it's formatted you can put files on it like on a USB drive, and go on in Windows too.")
        let caution = !disc.isRewritable ? L("这种盘只能格式化一次。", "This kind of disc can be formatted only once.")
            : disc.needsLongFormat ? L("光驱要先处理整张盘，可能要十几分钟到一小时。", "The drive has to go over the whole disc first, which can take from a quarter of an hour to an hour.") : nil
        return message(isDrive ? L("这是一张空白盘", "This Disc Is Blank") : L("这是一个空白镜像", "This Image Is Blank"),
                       "\(disc.profile) · \(fmt(disc.capacity))\n\n" + [purpose, caution].compactMap { $0 }.joined(separator: "\n")) {
            button(L("格式化…", "Format…"), main: true) { model.askToFormat() }
            if let d = model.currentDrive { button(L("推出", "Eject")) { Task { await model.eject(d) } } }
        }
    }

    /// The disc is fine, just not for this app; point to where it does work.
    private var foreign: some View {
        let isDrive = model.currentDrive != nil
        return message(isDrive ? L("这张光盘不是 UDF 格式", "This Isn't a UDF Disc") : L("这个镜像不是 UDF 格式", "This Isn't a UDF Disc Image"),
                       isDrive
                           ? L("\(AppName.display)负责 Windows“类似于 USB 闪存驱动器”格式的光盘。这张盘已经交还给 macOS：普通的数据盘、音乐 CD 和影碟，过几秒就能照常在访达里使用。空白的 BD-R 还不支持。",
                               "\(AppName.display) works with discs formatted in Windows as “Like a USB flash drive”. This one has been handed back to macOS: data discs, music CDs and movies will be in the Finder in a few seconds, as usual. Blank BD-R discs aren't supported yet.")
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

    /// Belongs to the page here; next to the files it is in the toolbar.
    private var sourceMenu: some View {
        SourceMenu().menuStyle(.button).glassButton().controlSize(.large).fixedSize()
    }

    private func message(_ title: String, _ detail: String, @ViewBuilder actions: () -> some View) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.title.weight(.semibold))
            Text(detail).foregroundStyle(.secondary).frame(maxWidth: 460)
            HStack(spacing: 10) { actions() }.controlSize(.large).glassGroup().padding(.top, 12)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
    }

    @ViewBuilder
    private func button(_ title: String, main: Bool = false, _ run: @escaping () -> Void) -> some View {
        if main { Button(title, action: run).prominentButton() } else { Button(title, action: run).glassButton() }
    }
}

@MainActor
private final class StageState: ObservableObject {
    @Published var risen = false
    @Published var targeted = false
}

/// The colors the disc throws onto the wall behind it.
private struct DiscAura: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { g in
            Circle()
                .fill(AngularGradient(colors: [.purple, .blue, .cyan, .mint, .orange, .pink, .purple], center: .center, angle: .degrees(150)))
                .padding(g.size.width * 0.07)
                .blur(radius: g.size.width * 0.07)
                .opacity(colorScheme == .dark ? 0.50 : 0.42)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
