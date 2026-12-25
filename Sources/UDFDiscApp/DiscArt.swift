import SwiftUI

/// The disc the window is built around, with a ring that shows how full it is or, while
/// something is running, how far it has got.
struct DiscArt: View {
    enum Look { case disc, outline }
    var look = Look.disc
    /// Part of the ring that is filled; nil while working means the end isn't known.
    var fraction: Double?
    var tint = Color.accentColor
    var working = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { g in
            let size = min(g.size.width, g.size.height)
            let line = max(3, size * 0.045)
            // No `@State` with this toolchain, so the motion comes from the clock.
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !working || reduceMotion)) { time in
                let turn = working && !reduceMotion ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3) / 3 : 0
                ZStack {
                    ring(line, turn: turn)
                    if look == .disc {
                        disc(size).rotationEffect(.degrees(turn * 360)).padding(line * 2)
                    } else {
                        outline(size).padding(line * 2)
                    }
                }
            }
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func ring(_ line: CGFloat, turn: Double) -> some View {
        if look == .disc || working {
            Circle().stroke(.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: line).padding(line / 2)
            let moving = working && fraction == nil
            let part = moving ? 0.22 : min(1, max(0, fraction ?? 0))
            if part > 0 {
                Circle().trim(from: 0, to: max(0.004, part))
                    .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90 + (moving ? turn * 360 : 0)))
                    .padding(line / 2)
                    .animation(moving ? nil : .easeOut(duration: 0.3), value: part)
            }
        }
    }

    private func disc(_ size: CGFloat) -> some View {
        let silver = [0.97, 0.82, 0.93, 0.77, 0.90, 0.98, 0.84, 0.92, 0.78, 0.89, 0.97].map { Color(red: $0 * 0.985, green: $0 * 0.995, blue: $0) }
        let rainbow: [Color] = [.clear, .pink.opacity(0.22), .orange.opacity(0.16), .mint.opacity(0.22), .cyan.opacity(0.26), .indigo.opacity(0.18), .clear,
                                .clear, .pink.opacity(0.16), .mint.opacity(0.18), .cyan.opacity(0.22), .clear, .clear]
        return ZStack {
            Circle().fill(AngularGradient(colors: silver, center: .center))
            Circle().fill(AngularGradient(colors: rainbow, center: .center, angle: .degrees(20)))
            Circle().strokeBorder(.white.opacity(0.7), lineWidth: max(0.5, size * 0.008))
            ForEach([0.11, 0.17, 0.23], id: \.self) { inset in
                Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.5).padding(size * inset)
            }
            // The clear plastic around the hole.
            Circle().fill(.white.opacity(0.55)).overlay(Circle().strokeBorder(.black.opacity(0.10), lineWidth: 0.5)).padding(size * 0.29)
        }
        .mask(Hole(ratio: 0.15).fill(style: FillStyle(eoFill: true)))
        .overlay(Hole(ratio: 0.15).stroke(.black.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.18), radius: size * 0.035, y: size * 0.018)
    }

    private func outline(_ size: CGFloat) -> some View {
        ZStack {
            Circle().fill(.primary.opacity(0.035))
            Circle().strokeBorder(.tertiary, style: StrokeStyle(lineWidth: max(1, size * 0.012), dash: [size * 0.045, size * 0.035]))
            Circle().strokeBorder(.quaternary, lineWidth: 1).frame(width: size * 0.3, height: size * 0.3)
            Circle().strokeBorder(.tertiary, lineWidth: 1).frame(width: size * 0.12, height: size * 0.12)
        }
    }

    private struct Hole: Shape {
        let ratio: CGFloat
        func path(in r: CGRect) -> Path {
            var p = Path(ellipseIn: r)
            p.addEllipse(in: r.insetBy(dx: r.width * (1 - ratio) / 2, dy: r.height * (1 - ratio) / 2))
            return p
        }
    }
}

/// A breath of color behind the disc; the rest of the window is plain.
struct DiscGlow: View {
    var tint = Color.accentColor
    var height: CGFloat

    var body: some View {
        LinearGradient(colors: [tint.opacity(0.16), tint.opacity(0.05), .clear], startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .controlBackgroundColor))
            .ignoresSafeArea()
    }
}
