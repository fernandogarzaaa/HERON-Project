import SwiftUI

/// Draws one picture. All of it is a function of the time, so a picture can be drawn for any moment.
public struct LakePainter {
    let sky: LakeSky
    let t: Double
    let pan: Double

    /// Where the water begins, in parts of the height.
    let horizon: Double
    private let colors: LakeColors
    private let life: LakeLife?

    /// Without a day it is the lake at that hour, as before Heron says what today is like.
    public init(sky: LakeSky, day: LakeDay? = nil, t: Double = 0, pan: Double = 0, horizon: Double) {
        self.sky = sky
        self.t = t
        self.pan = pan
        self.horizon = horizon
        colors = LakeColors(sky: sky, day: day)
        life = day.map { LakeLife(sky: sky, day: $0, t: t) }
    }

    private func fade(_ a: Color, _ b: Color, _ from: Double, _ to: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: [a, b]), startPoint: CGPoint(x: 0, y: from), endPoint: CGPoint(x: 0, y: to))
    }

    private func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> Path { Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)) }

    public func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height, line = h * horizon, unit = w / 390
        ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: line + 1)), with: fade(colors.top, colors.low, 0, line))
        let sun = CGPoint(x: sky.sun.x * w - pan * 6, y: sky.sun.y * line), r = w * 0.062
        let places = LakePlaces.filling(size, line: line, pan: pan)
        drawSky(ctx, w, line, unit, sun, r)
        life?.drawSky(ctx, in: CGSize(width: w, height: line), places: places)
        hills(ctx, w, line, h * 0.13, seed: 1.2, slide: pan * 0.05, colors.far)
        hills(ctx, w, line, h * 0.07, seed: 4.1, slide: pan * 0.1, colors.near)
        ctx.fill(Path(CGRect(x: 0, y: line, width: w, height: h - line)), with: fade(colors.waterTop, colors.waterLow, line, h))
        drawLight(ctx, w, h, line, unit, sun, r)
        life?.drawWater(ctx, places: places)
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
        let shine = life?.sunshine ?? 1, glow = Gradient(colors: [colors.sun.opacity(0.5 * shine), colors.sun.opacity(0)])
        ctx.fill(oval(sun.x, sun.y, r * 5, r * 5), with: .radialGradient(glow, center: sun, startRadius: r, endRadius: r * 5))
        ctx.fill(oval(sun.x, sun.y, r, r), with: .color(colors.sun.opacity(shine)))
        if sky == .night {
            for (x, y, s) in [(-0.3, -0.2, 0.26), (0.3, 0.25, 0.19), (0.05, 0.5, 0.12)] {
                ctx.fill(oval(sun.x + x * r, sun.y + y * r, s * r, s * r), with: .color(colors.low.opacity(0.16)))
            }
            return
        }
        // A day brings its own clouds.
        guard life == nil else { return }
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
        let shine = life?.sunshine ?? 1
        for i in 0..<15 {
            let n = Double(i), y = line + 3 + n * n * 0.9 * h / 360
            let half = r * (0.75 + 0.3 * sin(t * 1.7 + n * 2.1)) * (1 + n * 0.05)
            ctx.fill(Path(CGRect(x: sun.x - half + sin(t + n) * 3, y: y, width: half * 2, height: 1.5 + n * 0.16)), with: .color(colors.sun.opacity(0.42 * shine * (1 - n / 15))))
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
            ctx.stroke(stem, with: .color(colors.reed), style: StrokeStyle(lineWidth: 2.6 * unit, lineCap: .round))
            if i % 2 == 0 { ctx.fill(oval(x + bend, y - l, 3.4 * unit, 13 * unit), with: .color(colors.reed)) }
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
