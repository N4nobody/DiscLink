import SwiftUI

/// The disc the window is built around, with a ring that shows how full it is or, while
/// something is running, how far it has got.
struct DiscArt: View {
    /// Part of the ring that is filled; nil while working means the end isn't known.
    var fraction: Double?
    var tint = Color.accentColor
    var working = false
    var showsRing = true
    /// Makes the colors wander over the disc; without it they stay where they are.
    var light: DiscLight?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var windowState
    @Environment(\.colorScheme) private var colorScheme

    private var moves: Bool { !reduceMotion && (working || (light != nil && windowState != .inactive)) }

    var body: some View {
        GeometryReader { g in
            let size = min(g.size.width, g.size.height)
            let line = max(3, size * 0.045)
            // No `@State` with this toolchain, so the motion comes from the clock.
            TimelineView(.animation(minimumInterval: working ? 1 / 30 : 1 / 24, paused: !moves)) { time in
                let turn = working && moves ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3) / 3 : 0
                ZStack {
                    ring(line, turn: turn).opacity(showsRing ? 1 : 0)
                    DiscSurface(angle: light?.angle(at: time.date, moving: moves) ?? 0)
                        .rotationEffect(.degrees(turn * 360))
                        .padding(showsRing ? line * 2 : 0)
                }
            }
            .background {
                // Outside the clock: a shadow of the moving layers would be worked out for every frame.
                Annulus(hole: 0.33).fill(.black.opacity(colorScheme == .dark ? 0.5 : 0.18), style: FillStyle(eoFill: true))
                    .padding(size * 0.01)
                    .blur(radius: size * 0.03)
                    .offset(y: size * 0.018)
                    .padding(showsRing ? line * 2 : 0)
            }
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func ring(_ line: CGFloat, turn: Double) -> some View {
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

/// Where the light falls on the disc: it drifts by itself and leans towards the pointer.
@MainActor
final class DiscLight: ObservableObject {
    private var current = 0.0
    private var last: Date?

    func angle(at date: Date, moving: Bool) -> Double {
        guard moving else { last = nil; return current }
        let t = date.timeIntervalSinceReferenceDate
        let goal = pointer * 60 + sin(t * 0.45) * 18 + sin(t * 0.19) * 8
        let step = last.map { min(0.1, max(0, date.timeIntervalSince($0))) } ?? 0
        last = date
        current += (goal - current) * (1 - exp(-step * 3))
        return current
    }

    /// -1 at the left edge of the window, 1 at the right one, and a little more beyond them.
    private var pointer: Double {
        guard let frame = NSApp.keyWindow?.frame, frame.width > 0 else { return 0 }
        return min(1.4, max(-1.4, (NSEvent.mouseLocation.x - frame.midX) / (frame.width / 2)))
    }
}

/// The recorded side of a disc: polished metal that splits the light into its colors.
///
/// Only the light turns, as the grooves look the same from every side. Every layer is drawn
/// once and then merely rotated, which keeps the motion cheap.
struct DiscSurface: View {
    var angle: Double

    var body: some View {
        ZStack {
            // Each fan runs through the spectrum from the hub to the rim, as on a real disc.
            Reflections(metal: true, fans: [.init(at: 38, from: 0.02, width: 0.12, strength: 0.80), .init(at: 218, from: 0.10, width: 0.12, strength: 0.80)])
                .rotationEffect(.degrees(angle))
            Reflections(fans: [.init(at: 118, from: -0.12, width: 0.08, strength: 0.55), .init(at: 298, from: -0.04, width: 0.08, strength: 0.55)])
                .rotationEffect(.degrees(angle * 1.5))
            Reflections(fans: [.init(at: 338, from: -0.20, width: 0.05, strength: 0.30), .init(at: 158, from: 0.16, width: 0.05, strength: 0.30)])
                .rotationEffect(.degrees(angle * 0.6))
            Pressing()
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// The part of the disc that changes with the light.
private struct Reflections: View {
    struct Fan: Equatable {
        /// Direction in degrees, where the spectrum starts, how wide it is (of a full turn) and how strong.
        let at: Double, from: CGFloat, width: Double, strength: Double

        init(at: Double, from: CGFloat, width: Double, strength: Double) {
            (self.at, self.from, self.width, self.strength) = (at, from, width, strength)
        }
    }

    var metal = false
    let fans: [Fan]

    var body: some View {
        GeometryReader { g in
            let size = min(g.size.width, g.size.height)
            ZStack {
                if metal { Circle().fill(AngularGradient(stops: Self.silver, center: .center)) }
                ForEach(fans, id: \.at) { fan in
                    Circle()
                        .fill(RadialGradient(colors: Self.spectrum, center: .center, startRadius: size * (0.14 + fan.from), endRadius: size * (0.54 + fan.from)))
                        .mask { wedge(fan) }
                }
            }
            .mask(Annulus(hole: 0.33).fill(style: FillStyle(eoFill: true)))
            .drawingGroup()
        }
    }

    private func wedge(_ f: Fan) -> some View {
        AngularGradient(stops: [
            .init(color: .clear, location: 0.5 - f.width), .init(color: .black.opacity(f.strength * 0.45), location: 0.5 - f.width * 0.45),
            .init(color: .black.opacity(f.strength), location: 0.5), .init(color: .black.opacity(f.strength * 0.45), location: 0.5 + f.width * 0.45),
            .init(color: .clear, location: 0.5 + f.width),
        ], center: .center, angle: .degrees(f.at - 180))
    }

    private static let silver: [Gradient.Stop] = {
        let levels = [0.94, 0.80, 0.86, 0.66, 0.76, 0.62, 0.72, 0.84, 0.93, 0.98, 0.88, 0.94, 0.79, 0.85, 0.65, 0.77, 0.61, 0.73, 0.86, 0.95, 0.90, 0.94]
        return levels.enumerated().map { i, v in
            .init(color: Color(red: v * 0.975, green: v * 0.985, blue: min(1, v * 1.01)), location: Double(i) / Double(levels.count - 1))
        }
    }()

    private static let spectrum: [Color] = {
        let once = [
            Color(red: 0.55, green: 0.36, blue: 1.00), Color(red: 0.24, green: 0.52, blue: 1.00), Color(red: 0.16, green: 0.84, blue: 0.95),
            Color(red: 0.30, green: 0.93, blue: 0.55), Color(red: 0.98, green: 0.90, blue: 0.30), Color(red: 1.00, green: 0.58, blue: 0.26),
            Color(red: 1.00, green: 0.34, blue: 0.52),
        ]
        return once + once.prefix(3)
    }()
}

/// The part that stays the same: grooves, rim, and the clear plastic around the hole with the
/// raised ring discs are stacked on.
private struct Pressing: View {
    var body: some View {
        GeometryReader { g in
            let size = min(g.size.width, g.size.height)
            ZStack {
                ZStack {
                    Grooves().stroke(.white.opacity(0.16), lineWidth: max(0.3, size * 0.0008))
                    // Darker towards the hub, so the metal doesn't look like paper.
                    Circle().fill(RadialGradient(colors: [.black.opacity(0.20), .clear], center: .center, startRadius: size * 0.15, endRadius: size * 0.42))
                }
                .mask(Annulus(hole: 0.33).fill(style: FillStyle(eoFill: true)))
                Circle().strokeBorder(.white.opacity(0.75), lineWidth: min(2.5, max(0.5, size * 0.006)))
                ZStack {
                    Annulus(hole: 0.13 / 0.33)
                        .fill(LinearGradient(colors: [.white.opacity(0.62), .white.opacity(0.30)], startPoint: .topLeading, endPoint: .bottomTrailing), style: FillStyle(eoFill: true))
                    Circle().strokeBorder(.white.opacity(0.9), lineWidth: min(2.5, max(0.5, size * 0.004)))
                    Circle().strokeBorder(.white.opacity(0.55), lineWidth: max(0.5, size * 0.006)).padding(size * 0.035)
                    Circle().strokeBorder(.black.opacity(0.10), lineWidth: max(0.5, size * 0.002)).padding(size * 0.042)
                    Circle().stroke(.black.opacity(0.18), lineWidth: 0.5)
                }
                .frame(width: size * 0.33, height: size * 0.33)
                Circle().stroke(.black.opacity(0.16), lineWidth: 0.5).frame(width: size * 0.13, height: size * 0.13)
            }
            .frame(width: size, height: size)
            .drawingGroup()
        }
    }

    private struct Grooves: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            for i in 0..<26 {
                let inset = r.width * (0.015 + 0.0122 * CGFloat(i))
                p.addEllipse(in: r.insetBy(dx: inset, dy: inset))
            }
            return p
        }
    }
}

/// A circle with a round hole; `hole` is the hole's share of the diameter. Fill it with the even-odd rule.
private struct Annulus: Shape {
    let hole: CGFloat

    func path(in r: CGRect) -> Path {
        var p = Path(ellipseIn: r)
        p.addEllipse(in: r.insetBy(dx: r.width * (1 - hole) / 2, dy: r.height * (1 - hole) / 2))
        return p
    }
}

/// A breath of color behind the disc; the rest of the window is plain.
///
/// In full screen the toolbar has its own background, so color below it would end in a hard edge.
/// Where the page shows through and the system keeps the top of the screen black, beside a camera
/// housing, the page grows out of that black in dark mode.
struct DiscGlow: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    var tint = Color.accentColor
    var height: CGFloat
    /// The page is visible through the toolbar in full screen.
    var reachesTop = false

    private var colors: [Color] {
        let glow = [tint.opacity(0.16), tint.opacity(0.05), .clear]
        guard model.isFullScreen else { return glow }
        guard reachesTop, model.fullScreenBarIsClear else { return [.clear] }
        guard model.belowCamera else { return glow }
        return colorScheme == .dark ? [.black, .black.opacity(0.45), .clear] : [.clear]
    }

    var body: some View {
        LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .controlBackgroundColor))
            .ignoresSafeArea()
    }
}
