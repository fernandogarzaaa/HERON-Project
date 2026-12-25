#if os(iOS)
import SwiftUI

/// The sky over the lake. It follows the hour.
enum LakeSky: String, CaseIterable, Sendable {
    case dawn, day, dusk, night

    static func at(hour: Int) -> LakeSky {
        switch hour {
        case 5..<9: .dawn
        case 9..<17: .day
        case 17..<21: .dusk
        default: .night
        }
    }

    static var now: LakeSky { at(hour: Calendar.current.component(.hour, from: .now)) }

    var isDark: Bool { self == .dusk || self == .night }

    /// Sky top and low, sun, far and near hills, water top and low, reeds. They stay clear of gold and violet, which
    /// mean "waiting for you" and "outside content".
    var colors: [UInt32] {
        switch self {
        case .dawn: [0x8FB2D6, 0xF8D5C6, 0xFFF3EC, 0xB9A6A8, 0x7B828F, 0xDDB9B0, 0x6C8CA8, 0x4A5F55]
        case .day: [0xA9CDEB, 0xE6F1F8, 0xFFFFFF, 0x9DB9C6, 0x6E93A0, 0x8FBAD0, 0x4F86A6, 0x3F6650]
        case .dusk: [0x2F4A73, 0xE79A84, 0xFFDCCB, 0x6F6478, 0x3E4A60, 0xC08078, 0x2C4468, 0x22362F]
        case .night: [0x0B1830, 0x24466B, 0xE9F1F8, 0x1D3550, 0x132740, 0x234768, 0x0C1C34, 0x0B1A22]
        }
    }

    /// Where the sun or the moon stands, in parts of the width and of the sky's height.
    var sun: CGPoint {
        switch self {
        case .dawn: CGPoint(x: 0.2, y: 0.72)
        case .day, .night: CGPoint(x: 0.8, y: 0.3)
        case .dusk: CGPoint(x: 0.17, y: 0.66)
        }
    }
}

/// Everything behind the characters, painted flat: sky, hills and water. It is decoration, so VoiceOver passes it by.
struct LakeBackdrop: View {
    let sky: LakeSky
    let still: Bool
    /// How far the camera has moved sideways, read for each picture.
    let pan: @MainActor () -> Double
    /// The camera is on its way. The hills then keep the pace of the characters, or they would lag behind them.
    var moves: @MainActor () -> Bool = { false }
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TimelineView(.animation(minimumInterval: moves() ? 1.0 / 60 : 1.0 / 30, paused: still || phase != .active)) { context in
            let painter = LakePainter(sky: sky, t: still ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100_000), pan: pan())
            Canvas { ctx, size in painter.draw(ctx, size) }
        }
        .accessibilityHidden(true)
    }
}

/// Draws one picture. All of it is a function of the time, so a picture can be drawn for any moment.
struct LakePainter {
    let sky: LakeSky
    let t: Double
    let pan: Double

    /// The horizon, in parts of the height. The 3D camera looks down by as much (`LakeLens`).
    static let horizon = (1 - tan(Double(LakeLens.lift)) / tan(Double(LakeLens.half))) / 2

    private func color(_ i: Int, _ opacity: Double = 1) -> Color { Color(hex: sky.colors[i]).opacity(opacity) }

    private func fade(_ a: Color, _ b: Color, _ from: Double, _ to: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: [a, b]), startPoint: CGPoint(x: 0, y: from), endPoint: CGPoint(x: 0, y: to))
    }

    private func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> Path { Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)) }

    func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height, line = h * Self.horizon, unit = w / 390
        ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: line + 1)), with: fade(color(0), color(1), 0, line))
        let sun = CGPoint(x: sky.sun.x * w - pan * 6, y: sky.sun.y * line), r = w * 0.062
        drawSky(ctx, w, line, unit, sun, r)
        hills(ctx, w, line, h * 0.13, seed: 1.2, slide: pan * 0.05, color(3))
        hills(ctx, w, line, h * 0.07, seed: 4.1, slide: pan * 0.1, color(4))
        ctx.fill(Path(CGRect(x: 0, y: line, width: w, height: h - line)), with: fade(color(5), color(6), line, h))
        drawLight(ctx, w, h, line, unit, sun, r)
        drawReeds(ctx, w, h, unit)
        if sky == .night { drawFireflies(ctx, w, h, line, unit) }
    }

    private func drawSky(_ ctx: GraphicsContext, _ w: Double, _ line: Double, _ unit: Double, _ sun: CGPoint, _ r: Double) {
        if sky == .night {
            for i in 0..<46 {
                let n = Double(i), x = (n * 0.618).truncatingRemainder(dividingBy: 1), y = (n * 0.377).truncatingRemainder(dividingBy: 0.92)
                let size = (i % 5 == 0 ? 1.4 : 0.8) * unit
                ctx.fill(oval(x * w, y * line, size, size), with: .color(.white.opacity(0.55 + 0.45 * sin(t * 1.3 + x * 40))))
            }
        }
        let glow = Gradient(colors: [color(2, 0.5), color(2, 0)])
        ctx.fill(oval(sun.x, sun.y, r * 5, r * 5), with: .radialGradient(glow, center: sun, startRadius: r, endRadius: r * 5))
        ctx.fill(oval(sun.x, sun.y, r, r), with: .color(color(2)))
        if sky == .night {
            for (x, y, s) in [(-0.3, -0.2, 0.26), (0.3, 0.25, 0.19), (0.05, 0.5, 0.12)] {
                ctx.fill(oval(sun.x + x * r, sun.y + y * r, s * r, s * r), with: .color(color(1, 0.16)))
            }
            return
        }
        for (x, y, s) in [(0.12, 0.3, 1.0), (0.62, 0.5, 0.7), (1.02, 0.2, 0.85)] {
            let cx = ((x + t * 0.004).truncatingRemainder(dividingBy: 1.3) - 0.15) * w, cy = y * line, k = s * unit
            var cloud = oval(cx, cy, 40 * k, 9 * k)
            cloud.addPath(oval(cx - 9 * k, cy - 8 * k, 17 * k, 11 * k))
            cloud.addPath(oval(cx + 13 * k, cy - 6 * k, 14 * k, 8 * k))
            ctx.fill(cloud, with: .color(.white.opacity(0.5)))
        }
    }

    private func hills(_ ctx: GraphicsContext, _ w: Double, _ y: Double, _ h: Double, seed: Double, slide: Double, _ color: Color) {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: y + 2))
        for x in stride(from: 0.0, through: w + 6, by: 6) {
            let u = x / w * 2.1 + slide
            let up = 0.45 + 0.32 * sin(u * 2.3 + seed) + 0.23 * sin(u * 4.9 + seed * 2.7)
            path.addLine(to: CGPoint(x: x, y: y - h * up))
        }
        path.addLine(to: CGPoint(x: w + 6, y: y + 2))
        path.closeSubpath()
        ctx.fill(path, with: .color(color))
    }

    /// The sun's path on the water, and light on the waves.
    private func drawLight(_ ctx: GraphicsContext, _ w: Double, _ h: Double, _ line: Double, _ unit: Double, _ sun: CGPoint, _ r: Double) {
        for i in 0..<15 {
            let n = Double(i), y = line + 3 + n * n * 0.9 * h / 360
            let half = r * (0.75 + 0.3 * sin(t * 1.7 + n * 2.1)) * (1 + n * 0.05)
            ctx.fill(Path(CGRect(x: sun.x - half + sin(t + n) * 3, y: y, width: half * 2, height: 1.5 + n * 0.16)), with: .color(color(2, 0.42 * (1 - n / 15))))
        }
        for i in 0..<26 {
            let n = Double(i), d = (n * 0.618).truncatingRemainder(dividingBy: 1), y = line + 8 + d * d * (h - line)
            let along = (n * 0.377 + t * 0.006 * (1 + d) + 9 - pan * 0.1 * d).truncatingRemainder(dividingBy: 1.2)
            let bright = (0.10 + 0.10 * sin(t * 0.9 + n * 2)) * (sky == .night ? 0.5 : 1)
            ctx.fill(Path(CGRect(x: (along - 0.1) * w, y: y, width: (14 + d * 46) * unit, height: 1 + d)), with: .color(.white.opacity(bright)))
        }
    }

    private func drawReeds(_ ctx: GraphicsContext, _ w: Double, _ h: Double, _ unit: Double) {
        for i in 0..<9 {
            let n = Double(i), x = (i < 6 ? 0.93 + n * 0.024 : -0.03 + (n - 6) * 0.03) * w - pan * 40
            let y = h * (0.97 + Double(i % 3) * 0.03), l = h * (0.34 + (n * 0.37).truncatingRemainder(dividingBy: 1) * 0.2)
            let bend = sin(t * 0.8 + n) * 5 + (i % 2 == 0 ? -5 : 7)
            var stem = Path()
            stem.move(to: CGPoint(x: x, y: y))
            stem.addQuadCurve(to: CGPoint(x: x + bend, y: y - l), control: CGPoint(x: x, y: y - l * 0.6))
            ctx.stroke(stem, with: .color(color(7)), style: StrokeStyle(lineWidth: 2.6 * unit, lineCap: .round))
            if i % 2 == 0 { ctx.fill(oval(x + bend, y - l, 3.4 * unit, 13 * unit), with: .color(color(7))) }
        }
    }

    private func drawFireflies(_ ctx: GraphicsContext, _ w: Double, _ h: Double, _ line: Double, _ unit: Double) {
        for i in 0..<12 {
            let n = Double(i), x = (0.5 + 0.5 * sin(n * 2.4 + t * 0.11 * Double(1 + i % 3))) * w
            let y = line + (0.1 + 0.5 * (n * 0.29).truncatingRemainder(dividingBy: 1)) * (h - line) + sin(t * 0.7 + n) * 9
            let glow = max(0, sin(t * 1.4 + n * 1.9)), r = 9 * unit, green = Color(hex: 0xD6FFC4)
            let shade = Gradient(stops: [.init(color: green.opacity(glow), location: 0), .init(color: green.opacity(glow * 0.4), location: 0.25), .init(color: green.opacity(0), location: 1)])
            ctx.fill(oval(x, y, r, r), with: .radialGradient(shade, center: CGPoint(x: x, y: y), startRadius: 0, endRadius: r))
        }
    }
}
#endif
