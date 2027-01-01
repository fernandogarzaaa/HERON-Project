import AppKit
import HeronAvatar
import HeronLake
import SwiftUI

/// What Heron is doing on the guide's lake, and what it says.
struct GuideScene: Equatable {
    var mood: AvatarMood
    var line: String
    /// 0 at the first step and 1 at the last. The sun climbs with it, or in dark mode the evening turns to night.
    var progress: Double
    /// A page stands beside Heron: the first job is done.
    var hasCatch = false
    /// The owner is waited for: the rings at Heron's feet are gold.
    var waiting = false
}

/// The lake behind the guide, with Heron standing in the free space beside the panel. The scene is decoration and hidden
/// from VoiceOver, but for what Heron says. Reduce Motion draws it still.
struct GuideLakeView: View {
    let scene: GuideScene
    let look: AgentLook
    /// How much of the right side the panel covers.
    let covered: CGFloat
    var agentName = "Heron"
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @Environment(\.controlActiveState) private var controlActive
    @State private var caughtAt: Date?

    private var still: Bool { reduceMotion || snapshotMode }

    var body: some View {
        GeometryReader { geo in
            let free = max(220, geo.size.width - covered)
            let side = min(free * 1.05, geo.size.height * 0.62)
            let waterline = geo.size.height * GuideLakePainter.waterline
            let feet = CGPoint(x: free / 2, y: min(geo.size.height * 0.86, waterline + side * 0.42))
            ZStack(alignment: .topLeading) {
                if !snapshotMode, LakeStage3D.canShow {
                    // The 3D lake holds Heron itself, on the same spot.
                    LakeStageView(framing: .guide(covered: covered),
                                  shown: LakeStage3D.Shown(look: look, mood: scene.mood, hour: hour, waiting: scene.waiting, gold: NSColor(theme.waitingMark)),
                                  still: reduceMotion, paused: controlActive == .inactive)
                } else {
                    sky(theme.isDark ? .dusk : .dawn)
                    sky(theme.isDark ? .night : .day).opacity(scene.progress)
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: still || controlActive == .inactive)) { context in
                        Canvas { ctx, size in
                            GuideLakePainter.drawWater(ctx, size, t: still ? 0 : context.date.timeIntervalSinceReferenceDate, still: still, feet: feet,
                                                       ring: scene.waiting ? theme.waitingMark : .white)
                        }
                    }
                    GuideHeron(look: look, mood: scene.mood)
                        .frame(width: side, height: side)
                        .position(x: feet.x, y: feet.y - side * 0.44)
                }
                if scene.hasCatch {
                    CaughtPage(still: still)
                        .position(x: min(feet.x + side * 0.36, free - 34), y: feet.y - side * 0.4)
                }
                if !scene.line.isEmpty {
                    SpeechBubble(text: scene.line, agentName: agentName)
                        .frame(maxWidth: min(300, free - 24))
                        .position(x: feet.x, y: max(44, feet.y - side * 1.0))
                        .id(scene.line)
                        .transition(.opacity)
                }
                if let caughtAt, !still { FallingFeathers(start: caughtAt) }
            }
            .animation(Motion.animation(Motion.slow, reduceMotion: reduceMotion), value: scene)
        }
        .clipped()
        .onChange(of: scene.hasCatch) { _, has in caughtAt = has ? Date() : nil }
    }

    /// The 3D lake stands at one hour at a time: dawn turns to day as the steps go, or in dark mode dusk to night.
    private var hour: Int {
        theme.isDark ? (scene.progress < 0.5 ? 19 : 23) : (scene.progress < 0.34 ? 7 : 13)
    }

    private func sky(_ sky: LakeSky) -> some View {
        Canvas { ctx, size in GuideLakePainter.drawLand(ctx, size, palette: sky.palette, sun: scene.progress, night: sky == .night) }
            .accessibilityHidden(true)
    }
}

/// Heron in the guide. One place, so a character with more moves can take over without touching the steps.
struct GuideHeron: View {
    let look: AgentLook
    let mood: AvatarMood
    @Environment(\.heronSnapshotMode) private var snapshotMode

    var body: some View {
        Group {
            if snapshotMode {
                if let picture = AvatarPicture.image(look: look, mood: mood, framing: .full, pixels: 900) {
                    Image(decorative: picture, scale: 1).resizable().scaledToFit()
                }
            } else {
                AvatarFigure(look: look, mood: mood, framing: .full)
            }
        }
        .accessibilityHidden(true)
    }
}

/// What Heron says, over its head.
private struct SpeechBubble: View {
    let text: String
    let agentName: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Text(text)
            .font(HeronFont.title3).foregroundStyle(theme.ink)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(theme.window))
            .accessibilityLabel("\(agentName) says: \(text)")
    }
}

/// The page of the first job, up out of the water.
private struct CaughtPage: View {
    let still: Bool
    @State private var risen = false

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Color(hex: 0xFFFDF8))
            .frame(width: 46, height: 58)
            .overlay {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach([28.0, 24, 27, 16], id: \.self) { Capsule().fill(Color(hex: 0x9DB9C6)).frame(width: $0, height: 3) }
                }
            }
            .rotationEffect(.degrees(8))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
            .offset(y: risen || still ? 0 : 150)
            .opacity(risen || still ? 1 : 0)
            .onAppear { withAnimation(still ? nil : .spring(duration: 0.9, bounce: 0.35)) { risen = true } }
            .accessibilityHidden(true)
    }
}

/// A few feathers, once, for the first catch. They are gone after five seconds.
private struct FallingFeathers: View {
    let start: Date
    private static let colors: [UInt32] = [0xFFFFFF, 0xA9CDEB, 0x2F9A93, 0xD77A94]
    private static let duration = 5.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { context in
            let age = context.date.timeIntervalSince(start)
            Canvas { ctx, size in
                guard age < Self.duration else { return }
                for i in 0..<34 {
                    // Spread without a random source, so every frame agrees on where each feather is.
                    let seed = Double(i) * 0.618_034
                    let across = seed.truncatingRemainder(dividingBy: 1)
                    let speed = 0.24 + 0.16 * (seed * 7).truncatingRemainder(dividingBy: 1)
                    let y = -30 + (age - Double(i % 9) * 0.12) * speed * size.height
                    guard y > -30 else { continue }
                    var c = ctx
                    c.opacity = min(1, max(0, (Self.duration - age) / 1.2))
                    c.translateBy(x: across * size.width + 26 * sin(age * 1.7 + seed * 9), y: y)
                    c.rotate(by: .degrees(42 * sin(age * 2.1 + seed * 5)))
                    var feather = Path()
                    feather.move(to: CGPoint(x: 0, y: -13))
                    feather.addQuadCurve(to: CGPoint(x: 0, y: 11), control: CGPoint(x: 8, y: 0))
                    feather.addQuadCurve(to: CGPoint(x: 0, y: -13), control: CGPoint(x: -8, y: 0))
                    c.fill(feather, with: .color(Color(hex: Self.colors[i % Self.colors.count])))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Draws the guide's lake for a view of any size: the land once, the water every frame.
enum GuideLakePainter {
    /// Where the water starts, as a share of the height.
    static let waterline = 0.56

    static func drawLand(_ ctx: GraphicsContext, _ size: CGSize, palette: LakeSky.Palette, sun: Double, night: Bool) {
        let w = size.width, h = size.height, line = h * waterline
        func gradient(_ a: Color, _ b: Color, _ from: Double, _ to: Double) -> GraphicsContext.Shading {
            .linearGradient(Gradient(colors: [a, b]), startPoint: CGPoint(x: 0, y: from), endPoint: CGPoint(x: 0, y: to))
        }
        func disc(_ x: Double, _ y: Double, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
        ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: line + 1)), with: gradient(palette.skyTop, palette.skyLow, 0, line))
        if night {
            for i in 0..<26 {
                let x = (Double(i) * 0.618_034).truncatingRemainder(dividingBy: 1) * w
                let y = (Double(i) * 0.381_966 * 1.7).truncatingRemainder(dividingBy: 1) * line * 0.7
                ctx.fill(disc(x, y, i % 3 == 0 ? 1.8 : 1.1), with: .color(.white.opacity(0.75)))
            }
        }
        let sunAt = CGPoint(x: w * 0.13, y: line * (0.78 - 0.56 * sun))
        ctx.fill(disc(sunAt.x, sunAt.y, 62), with: .color(palette.sun.opacity(0.22)))
        ctx.fill(disc(sunAt.x, sunAt.y, 34), with: .color(palette.sun))
        // Two rows of hills, each a chain of soft curves.
        func hills(_ heights: [Double], _ color: Color) {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: line + 2))
            let step = w / Double(heights.count - 1)
            p.addLine(to: CGPoint(x: 0, y: line - heights[0] * h))
            for i in 1..<heights.count {
                let x = Double(i) * step, y = line - heights[i] * h, before = line - heights[i - 1] * h
                p.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x - step / 2, y: before), control2: CGPoint(x: x - step / 2, y: y))
            }
            p.addLine(to: CGPoint(x: w, y: line + 2))
            p.closeSubpath()
            ctx.fill(p, with: .color(color))
        }
        hills([0.10, 0.17, 0.09, 0.19, 0.11, 0.15], palette.far)
        hills([0.03, 0.08, 0.035, 0.07, 0.10, 0.05], palette.near)
        ctx.fill(Path(CGRect(x: 0, y: line, width: w, height: h - line)), with: gradient(palette.waterTop, palette.waterLow, line, h))
        // Reeds in the near corner.
        for i in 0..<9 {
            let foot = w * 0.012 + Double(i) * 13, height = h * (0.15 + 0.09 * Double((i * 37) % 10) / 10)
            var stem = Path()
            stem.move(to: CGPoint(x: foot, y: h))
            stem.addQuadCurve(to: CGPoint(x: foot + (i % 2 == 0 ? -7 : 10), y: h - height), control: CGPoint(x: foot, y: h - height / 2))
            ctx.stroke(stem, with: .color(palette.reed), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
        }
    }

    static func drawWater(_ ctx: GraphicsContext, _ size: CGSize, t: Double, still: Bool, feet: CGPoint, ring: Color) {
        let line = size.height * waterline, depth = size.height - line
        // Glints drift along the surface, the near ones wider and slower.
        for i in 0..<6 {
            let y = line + depth * (0.07 + 0.15 * Double(i)), gap = 210 + Double(i) * 34
            let shift = (t * (26 - Double(i) * 3) + Double(i) * 77).truncatingRemainder(dividingBy: gap)
            var p = Path()
            var x = shift - gap
            while x < size.width {
                p.move(to: CGPoint(x: x, y: y))
                p.addLine(to: CGPoint(x: x + 44 + Double(i) * 10, y: y))
                x += gap
            }
            ctx.stroke(p, with: .color(.white.opacity(0.42 - 0.05 * Double(i))), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        // Rings spread from Heron's feet.
        for i in 0..<2 {
            let p = still ? 0.35 + 0.35 * Double(i) : ((t + Double(i) * 1.5) / 3).truncatingRemainder(dividingBy: 1)
            let rx = 36 + 120 * p, ry = rx * 0.24
            ctx.stroke(Path(ellipseIn: CGRect(x: feet.x - rx, y: feet.y - ry, width: rx * 2, height: ry * 2)),
                       with: .color(ring.opacity(0.8 * (1 - p))), lineWidth: 2)
        }
    }
}
