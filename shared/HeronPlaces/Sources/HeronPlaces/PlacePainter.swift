import SwiftUI

/// Everything behind the characters, painted flat: sky, ridges, floor and what grows in front. All of it is a function of the
/// time, so a picture can be drawn for any moment. The sample page's painter.js draws the same.
public struct PlacePainter {
    private let book = PlaceBook.shared
    private let place: HeronPlace
    private let scene: PlaceBook.Scene
    /// `dawn`, `day`, `dusk` or `night`.
    private let hour: String
    private let t: Double
    private let pan: Double
    /// The horizon, in parts of the height.
    private let horizon: Double
    private let c: [PlaceColor]

    public init(_ place: HeronPlace, hour: String, t: Double = 0, pan: Double = 0, horizon: Double) {
        let known = PlaceBook.shared.scenes[place.scene] == nil ? HeronPlace() : place
        (self.place, self.hour, self.t, self.pan, self.horizon) = (known, hour, t, pan, horizon)
        // The lake is always in the file; a test checks it.
        scene = PlaceBook.shared.scenes[known.scene]!
        c = PlaceBook.shared.colors(known, hour)
    }

    private struct Frame { let w: Double, h: Double, line: Double, u: Double }

    private var isNight: Bool { hour == "night" || scene.stars == true }
    private var light: Double { book.light[hour] ?? 1 }

    private var sunAt: CGPoint {
        switch hour {
        case "dawn": CGPoint(x: 0.2, y: 0.72)
        case "dusk": CGPoint(x: 0.17, y: 0.66)
        default: CGPoint(x: 0.8, y: 0.3)
        }
    }

    private func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> Path { Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)) }
    private func part(_ x: Double) -> Double { x - x.rounded(.down) }
    private func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    private func shape(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }

    private func fade(_ a: PlaceColor, _ b: PlaceColor, _ from: Double, _ to: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: [a.color(), b.color()]), startPoint: point(0, from), endPoint: point(0, to))
    }

    public func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        // A view that has no size yet. The windows of the city are counted by dividing by the width.
        guard size.width > 0, size.height > 0 else { return }
        let f = Frame(w: size.width, h: size.height, line: size.height * horizon, u: size.width / 390)
        let sun = point(sunAt.x * f.w - pan * 6 * f.u, sunAt.y * f.line), r = f.w * 0.062
        ctx.fill(Path(CGRect(x: 0, y: 0, width: f.w, height: f.line + 1)), with: fade(c[0], c[1], 0, f.line))
        drawSky(ctx, f, sun, r)
        for ridge in scene.ridges { draw(ridge, ctx, f) }
        ctx.fill(Path(CGRect(x: 0, y: f.line, width: f.w, height: f.h - f.line)), with: fade(c[5], c[6], f.line, f.h))
        if scene.isWater { drawWater(ctx, f, sun, r) } else { drawGround(ctx, f) }
        drawFront(ctx, f)
        if place.air == "fireflies" { drawFireflies(ctx, f) }
    }

    // MARK: Sky

    private func drawSky(_ ctx: GraphicsContext, _ f: Frame, _ sun: CGPoint, _ r: Double) {
        if isNight {
            for i in 0..<46 {
                let n = Double(i), x = part(n * 0.618), y = (n * 0.377).truncatingRemainder(dividingBy: 0.92)
                let size = (i % 5 == 0 ? 1.4 : 0.8) * f.u
                ctx.fill(oval(x * f.w, y * f.line, size, size), with: .color(.white.opacity(0.55 + 0.45 * sin(t * 1.3 + x * 40))))
            }
        }
        if scene.earth == true { drawEarth(ctx, sun, r * 1.25) } else {
            let glow = Gradient(colors: [c[2].color(0.5), c[2].color(0)])
            ctx.fill(oval(sun.x, sun.y, r * 5, r * 5), with: .radialGradient(glow, center: sun, startRadius: r, endRadius: r * 5))
            ctx.fill(oval(sun.x, sun.y, r, r), with: .color(c[2].color()))
            if hour == "night" {
                for (x, y, s) in [(-0.3, -0.2, 0.26), (0.3, 0.25, 0.19), (0.05, 0.5, 0.12)] {
                    ctx.fill(oval(sun.x + x * r, sun.y + y * r, s * r, s * r), with: .color(c[1].color(0.16)))
                }
            }
        }
        if !isNight { drawClouds(ctx, f) }
    }

    private func drawEarth(_ ctx: GraphicsContext, _ at: CGPoint, _ r: Double) {
        let ball = oval(at.x, at.y, r, r), green = PlaceColor(0x74A552).color()
        var g = ctx
        g.clip(to: ball)
        g.fill(ball, with: .color(PlaceColor(0x3F7CAC).color()))
        g.fill(oval(at.x - r * 0.35, at.y - r * 0.3, r * 0.5, r * 0.34), with: .color(green))
        g.fill(oval(at.x + r * 0.45, at.y + r * 0.35, r * 0.42, r * 0.5), with: .color(green))
        for (x, y, a, b) in [(0.0, -0.95, 0.6, 0.22), (0.1, 0.05, 0.8, 0.09), (-0.3, 0.55, 0.6, 0.1)] {
            g.fill(oval(at.x + x * r, at.y + y * r, a * r, b * r), with: .color(.white.opacity(0.75)))
        }
        g.fill(oval(at.x + r * 0.75, at.y + r * 0.55, r * 1.1, r * 1.2), with: .color(PlaceColor(0x060B18).color(0.42)))
    }

    private func drawClouds(_ ctx: GraphicsContext, _ f: Frame) {
        let all = [(0.12, 0.3, 1.0), (0.62, 0.5, 0.7), (1.02, 0.2, 0.85)]
        for (x, y, s) in all.prefix(scene.clouds) {
            let cx = ((x + t * 0.004).truncatingRemainder(dividingBy: 1.3) - 0.15) * f.w, cy = y * f.line, k = s * f.u
            var cloud = oval(cx, cy, 40 * k, 9 * k)
            cloud.addPath(oval(cx - 9 * k, cy - 8 * k, 17 * k, 11 * k))
            cloud.addPath(oval(cx + 13 * k, cy - 6 * k, 14 * k, 8 * k))
            ctx.fill(cloud, with: .color(.white.opacity(0.5)))
        }
    }

    // MARK: At the horizon

    private func draw(_ ridge: PlaceBook.Ridge, _ ctx: GraphicsContext, _ f: Frame) {
        let color = c[min(7, max(0, ridge.color))], tall = f.h * ridge.tall, off = pan * ridge.slide
        switch ridge.plan {
        case .number(let plan):
            if ["pines", "blossoms"].contains(ridge.kind) { drawTrees(ctx, f, ridge.kind, color, tall, count: Int(plan), off) } else { drawHills(ctx, f, ridge.kind, color, tall, plan, off) }
        case .list(let list):
            for (n, one) in list.enumerated() where one.count == 3 {
                let x = (one[0] - off) * f.w, high = one[1] * tall, wide = one[2] * f.w
                switch ridge.kind {
                case "peaks": drawPeak(ctx, f, color, x, high, wide)
                case "cone": drawVolcano(ctx, f, color, x, high, wide)
                case "isles": drawIsle(ctx, f, color, x, high, wide)
                case "mesas": drawMesa(ctx, f, color, x, high, wide)
                default: drawTower(ctx, f, color, x, high, wide, n)
                }
            }
        }
    }

    private func drawHills(_ ctx: GraphicsContext, _ f: Frame, _ kind: String, _ color: PlaceColor, _ tall: Double, _ seed: Double, _ off: Double) {
        func up(_ v: Double) -> Double {
            switch kind {
            case "dunes":
                let wave = pow(abs(sin(v * 1.35 + seed)), 0.8)
                return 0.35 + 0.65 * wave * (0.6 + 0.4 * sin(v * 0.7 + seed))
            case "craters":
                let dip = pow(max(0, sin(v * 5.2 + seed)), 6), edge = pow(max(0, sin(v * 5.2 + seed + 0.9)), 9)
                return 0.5 + 0.2 * sin(v * 2 + seed) - 0.34 * dip + 0.14 * edge
            default:
                return 0.45 + 0.32 * sin(v * 2.3 + seed) + 0.23 * sin(v * 4.9 + seed * 2.7)
            }
        }
        var points = [point(0, f.line + 2)]
        for x in stride(from: 0.0, through: f.w + 6, by: 6) { points.append(point(x, f.line - tall * up(x / f.w * 2.1 + off))) }
        points.append(point(f.w + 6, f.line + 2))
        ctx.fill(shape(points), with: .color(color.color()))
    }

    /// One side of a pine, from the top down: how far out, how high.
    private static let pine: [(Double, Double)] = [(0.42, 0.72), (0.24, 0.70), (0.7, 0.42), (0.42, 0.40), (1, 0.08), (0.12, 0.08), (0.12, 0)]

    private func drawTrees(_ ctx: GraphicsContext, _ f: Frame, _ kind: String, _ color: PlaceColor, _ tall: Double, count: Int, _ off: Double) {
        for i in -3..<(count + 3) {
            let n = Double(i), along = (n + 0.5 + 0.5 * sin(n * 7.3)) / Double(count)
            let x = (along - off) * f.w, k = tall * (0.62 + 0.38 * pow(sin(n * 4.7), 2)), y = f.line + 2
            if kind == "pines" {
                let q = k * 0.26
                var points = [point(x, y - k)]
                points += Self.pine.map { point(x + $0.0 * q, y - $0.1 * k) }
                points += Self.pine.reversed().map { point(x - $0.0 * q, y - $0.1 * k) }
                ctx.fill(shape(points), with: .color(color.color()))
            } else {
                ctx.fill(oval(x, y, k * 0.9, k * 0.5), with: .color(c[4].color()))
                let pink = PlaceColor(i % 2 == 0 ? 0xF9DDE3 : 0xF2BFCB).dimmed(light)
                var crown = Path()
                for (a, b, r) in [(0.0, 0.72, 0.34), (-0.32, 0.5, 0.28), (0.32, 0.52, 0.3)] { crown.addPath(oval(x + a * k, y - b * k, r * k, r * k)) }
                ctx.fill(crown, with: .color(c[4].mixed(pink, 0.85).color()))
            }
        }
        if kind == "pines" { ctx.fill(Path(CGRect(x: 0, y: f.line - tall * 0.09, width: f.w, height: tall * 0.09 + 2)), with: .color(color.color())) }
    }

    /// Snow on a top at `x`, `y`: `flat` is half its width there, `deep` and `wide` how far it comes down.
    private func drawCap(_ ctx: GraphicsContext, _ color: PlaceColor, _ x: Double, _ y: Double, flat: Double, deep d: Double, wide e: Double) {
        let points = [point(x - flat, y), point(x + flat, y), point(x + e, y + d), point(x + e * 0.45, y + d * 0.72), point(x + e * 0.05, y + d * 1.12), point(x - e * 0.4, y + d * 0.7), point(x - e, y + d)]
        ctx.fill(shape(points), with: .color(color.mixed(.white, 0.3 + 0.5 * light).color()))
    }

    private func drawPeak(_ ctx: GraphicsContext, _ f: Frame, _ color: PlaceColor, _ x: Double, _ high: Double, _ wide: Double) {
        let top = f.line - high, low = f.line + 2
        ctx.fill(shape([point(x - wide / 2, low), point(x, top), point(x + wide / 2, low)]), with: .color(color.color()))
        drawCap(ctx, color, x, top, flat: 0, deep: high * 0.34, wide: wide * 0.17)
        ctx.fill(shape([point(x, top), point(x + wide / 2, low), point(x + wide * 0.08, low)]), with: .color(PlaceColor(0x142846).color(0.10)))
    }

    private func drawVolcano(_ ctx: GraphicsContext, _ f: Frame, _ color: PlaceColor, _ x: Double, _ high: Double, _ wide: Double) {
        let top = f.line - high, low = f.line + 2, flat = wide * 0.07, bend = f.line - high * 0.3
        var path = Path()
        path.move(to: point(x - wide / 2, low))
        path.addQuadCurve(to: point(x - flat, top), control: point(x - wide * 0.16, bend))
        path.addLine(to: point(x + flat, top))
        path.addQuadCurve(to: point(x + wide / 2, low), control: point(x + wide * 0.16, bend))
        path.closeSubpath()
        ctx.fill(path, with: .color(color.color()))
        drawCap(ctx, color, x, top, flat: flat, deep: high * 0.26, wide: wide * 0.125)
    }

    private func drawIsle(_ ctx: GraphicsContext, _ f: Frame, _ color: PlaceColor, _ x: Double, _ high: Double, _ wide: Double) {
        let top = f.line - high, low = f.line + 2
        var path = Path()
        path.move(to: point(x - wide / 2, low))
        path.addCurve(to: point(x + wide * 0.12, f.line - high * 0.7), control1: point(x - wide * 0.3, top - high * 0.1), control2: point(x - wide * 0.02, top - high * 0.2))
        path.addCurve(to: point(x + wide / 2, low), control1: point(x + wide * 0.25, f.line - high * 0.62), control2: point(x + wide * 0.34, f.line - high * 0.2))
        path.closeSubpath()
        ctx.fill(path, with: .color(color.color()))
        // The strip of sand.
        ctx.fill(Path(CGRect(x: x - wide * 0.46, y: f.line - 1.4 * f.u, width: wide * 0.92, height: 2.4 * f.u)), with: .color(c[5].mixed(PlaceColor(0xFFF6E2), 0.5).color()))
    }

    private func drawMesa(_ ctx: GraphicsContext, _ f: Frame, _ color: PlaceColor, _ x: Double, _ high: Double, _ wide: Double) {
        let top = f.line - high, low = f.line + 2
        let points = [point(x - wide / 2, low), point(x - wide * 0.36, f.line - high * 0.45), point(x - wide * 0.31, top), point(x + wide * 0.27, top), point(x + wide * 0.33, f.line - high * 0.5), point(x + wide / 2, low)]
        ctx.fill(shape(points), with: .color(color.color()))
        for y in [0.22, 0.42] { ctx.fill(Path(CGRect(x: x - wide * 0.33, y: top + high * y, width: wide * 0.65, height: high * 0.06)), with: .color(PlaceColor(0x50281E).color(0.13))) }
    }

    private func drawTower(_ ctx: GraphicsContext, _ f: Frame, _ color: PlaceColor, _ x: Double, _ high: Double, _ wide: Double, _ n: Int) {
        let top = f.line - high, u = f.u
        var body = Path(CGRect(x: x - wide / 2, y: top, width: wide, height: high + 2))
        if n % 3 == 0 { body.addRect(CGRect(x: x - 0.8 * u, y: top - 9 * u, width: 1.6 * u, height: 9 * u)) }
        if n % 4 == 1 { body.addRect(CGRect(x: x - wide * 0.3, y: top - 4 * u, width: wide * 0.6, height: 5 * u)) }
        ctx.fill(body, with: .color(color.color()))
        let share: Double = ["dawn": 0.25, "day": 0, "dusk": 0.6, "night": 0.62][hour] ?? 0
        let columns = max(2, Int((wide / (7 * u)).rounded())), rows = max(0, Int(high / (8 * u))), step = wide / Double(columns)
        var lit = Path(), dark = Path()
        for a in 0..<columns {
            for b in 0..<rows {
                let window = CGRect(x: x - wide / 2 + (Double(a) + 0.3) * step, y: top + (Double(b) + 0.5) * 8 * u, width: step * 0.42, height: 3.6 * u)
                let seed = Double(n) * 31 + Double(a) * 7.7 + Double(b) * 13.1
                if part(sin(seed * 12.9) * 4375.5) < share { lit.addRect(window) } else { dark.addRect(window) }
            }
        }
        ctx.fill(lit, with: .color(PlaceColor(0xFFE2BE).color(0.85)))
        ctx.fill(dark, with: .color(.white.opacity(0.13)))
    }

    // MARK: The floor

    /// The sun's path on the water, and light on the waves.
    private func drawWater(_ ctx: GraphicsContext, _ f: Frame, _ sun: CGPoint, _ r: Double) {
        for i in 0..<15 {
            let n = Double(i), y = f.line + 3 * f.u + n * n * 0.9 * f.h / 360
            let half = r * (0.75 + 0.3 * sin(t * 1.7 + n * 2.1)) * (1 + n * 0.05)
            ctx.fill(Path(CGRect(x: sun.x - half + sin(t + n) * 3 * f.u, y: y, width: half * 2, height: (1.5 + n * 0.16) * f.u)), with: .color(c[2].color(0.42 * (1 - n / 15))))
        }
        for i in 0..<26 {
            let n = Double(i), d = part(n * 0.618), y = f.line + 8 * f.u + d * d * (f.h - f.line)
            let along = (n * 0.377 + t * 0.006 * (1 + d) + 9 - pan * 0.1 * d).truncatingRemainder(dividingBy: 1.2)
            let bright = (0.10 + 0.10 * sin(t * 0.9 + n * 2)) * (hour == "night" ? 0.5 : 1)
            ctx.fill(Path(CGRect(x: (along - 0.1) * f.w, y: y, width: (14 + d * 46) * f.u, height: (1 + d) * f.u)), with: .color(.white.opacity(bright)))
        }
    }

    /// Marks on sand, snow or rock. They get larger and further apart towards the front.
    private func drawGround(_ ctx: GraphicsContext, _ f: Frame) {
        if scene.tiles == true { return drawTiles(ctx, f) }
        let dark = c[6].mixed(PlaceColor(0x141E2D), 0.35).color(0.28), pale = c[5].mixed(.white, 0.6).color(0.4)
        for i in 0..<26 {
            let n = Double(i), d = 0.08 + 0.92 * part(n * 0.618), y = f.line + d * d * (f.h - f.line)
            let x = (part(n * 0.377 + 0.1) * 1.3 - 0.15) * f.w - pan * 60 * d * f.u, r = (6 + 34 * d) * f.u
            if scene.craters == true, i % 3 == 0 {
                ctx.fill(oval(x, y, r, r * 0.28), with: .color(dark))
                var edge = Path()
                edge.addArc(center: .zero, radius: 1, startAngle: .radians(0.1), endAngle: .radians(.pi - 0.1), clockwise: false)
                let place = CGAffineTransform(translationX: x, y: y + r * 0.06).scaledBy(x: r, y: r * 0.28)
                ctx.stroke(edge.applying(place), with: .color(pale), lineWidth: 2 * f.u * d)
            } else { ctx.fill(oval(x, y, r * 1.5, r * 0.09 + f.u * 0.6), with: .color(i % 2 == 0 ? dark : pale)) }
        }
    }

    private func drawTiles(_ ctx: GraphicsContext, _ f: Frame) {
        let deep = f.h - f.line
        var lines = Path()
        for i in 1..<12 {
            let y = f.line + deep * 0.04725 * (1 / (1 - Double(i) / 12.6) - 1)
            guard y < f.h else { continue }
            lines.move(to: point(0, y))
            lines.addLine(to: point(f.w, y))
        }
        for i in -14...14 {
            let n = Double(i)
            lines.move(to: point(f.w / 2 + n * 7 * f.u - pan * 2 * f.u, f.line))
            lines.addLine(to: point(f.w / 2 + n * 128 * f.u - pan * 90 * f.u, f.h))
        }
        ctx.stroke(lines, with: .color(c[6].mixed(PlaceColor(0x1E2332), 0.4).color(0.3)), lineWidth: 1.2 * f.u)
    }

    // MARK: In front

    private func drawFront(_ ctx: GraphicsContext, _ f: Frame) {
        let kind = scene.front.kind, count = scene.front.count, color = GraphicsContext.Shading.color(c[7].color()), u = f.u
        guard kind != "none" else { return }
        let right = Int((Double(count) * 0.65).rounded(.up)), left = Int(Double(count) * 0.65)
        for i in 0..<count {
            let n = Double(i), side = i < right ? 0.93 + n * 0.024 : -0.03 + (n - Double(left)) * 0.03
            let x = side * f.w - pan * 40 * u, y = f.h * (0.97 + Double(i % 3) * 0.03)
            let long = f.h * (0.34 + part(n * 0.37) * 0.2) * (kind == "grass" ? 0.5 : kind == "bamboo" ? 1.45 : 1)
            let bend = (sin(t * 0.8 + n) * 5 + (i % 2 == 0 ? -5 : 7)) * u * (kind == "grass" ? 2 : 1)
            var stem = Path()
            stem.move(to: point(x, y))
            stem.addQuadCurve(to: point(x + bend, y - long), control: point(x, y - long * 0.6))
            ctx.stroke(stem, with: color, style: StrokeStyle(lineWidth: (kind == "bamboo" ? 7 : 2.6) * u, lineCap: .round))
            switch kind {
            case "reeds": if i % 2 == 0 { ctx.fill(oval(x + bend, y - long, 3.4 * u, 13 * u), with: color) }
            case "grass":
                for way in [-1.0, 1.0] {
                    var blade = Path()
                    blade.move(to: point(x, y))
                    blade.addQuadCurve(to: point(x + bend + way * 20 * u, y - long * 0.72), control: point(x + way * 5 * u, y - long * 0.5))
                    ctx.stroke(blade, with: color, style: StrokeStyle(lineWidth: 2.2 * u, lineCap: .round))
                }
            case "bamboo":
                for k in 1..<6 {
                    let part = Double(k) / 6, way: Double = (i + k) % 2 == 0 ? -1 : 1
                    var g = ctx
                    g.translateBy(x: x + bend * part * part, y: y - long * part)
                    g.rotate(by: .radians(way * (0.5 + 0.1 * sin(t + n + Double(k)))))
                    g.fill(oval(way * 15 * u, 0, 15 * u, 3.6 * u), with: color)
                }
            default: break
            }
        }
    }

    private func drawFireflies(_ ctx: GraphicsContext, _ f: Frame) {
        let bright = isNight || hour == "dusk" ? 1 : 0.55, r = 9 * f.u, green = PlaceColor(0xD6FFC4)
        for i in 0..<14 {
            let n = Double(i), x = (0.5 + 0.5 * sin(n * 2.4 + t * 0.11 * Double(1 + i % 3))) * f.w
            let y = f.line + (0.02 + 0.6 * part(n * 0.29)) * (f.h - f.line) + sin(t * 0.7 + n) * 9 * f.u
            let glow = bright * max(0, sin(t * 1.4 + n * 1.9))
            let shade = Gradient(stops: [.init(color: green.color(glow), location: 0), .init(color: green.color(glow * 0.4), location: 0.25), .init(color: green.color(0), location: 1)])
            ctx.fill(oval(x, y, r, r), with: .radialGradient(shade, center: point(x, y), startRadius: 0, endRadius: r))
        }
    }
}

/// What falls in front of everyone: snow, rain, petals or leaves. Fireflies are part of the picture behind them.
public struct PlaceAir: View {
    private struct Kind { let colors: [UInt32], size: CGSize, speed: Double, sway: Double, count: Int }

    private let air: String
    private let still: Bool
    @Environment(\.scenePhase) private var phase

    public init(_ air: String, still: Bool) { (self.air, self.still) = (air, still) }

    /// Sizes are for a screen 390 points wide. The speed is in screens a second.
    private static let kinds = [
        "snow": Kind(colors: [0xFFFFFF], size: CGSize(width: 5, height: 5), speed: 0.10, sway: 10, count: 70),
        "rain": Kind(colors: [0xDDEBF5], size: CGSize(width: 1.3, height: 22), speed: 1.1, sway: 0, count: 80),
        "petals": Kind(colors: [0xF3B9C8, 0xFBE3EA], size: CGSize(width: 10, height: 6.5), speed: 0.06, sway: 22, count: 26),
        "leaves": Kind(colors: [0xCC6A3C, 0xD98C4A, 0xB4502F], size: CGSize(width: 13, height: 8), speed: 0.07, sway: 28, count: 22),
    ]

    public var body: some View {
        if let kind = Self.kinds[air] {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still || phase != .active)) { context in
                let t = still ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100_000)
                Canvas { ctx, size in draw(ctx, size, kind, t) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func random(_ i: Int, _ k: Double) -> Double {
        let v = sin(Double(i) * 127.1 + k * 311.7) * 43758.5453
        return v - v.rounded(.down)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ kind: Kind, _ t: Double) {
        let u = size.width / 390, tall = size.height + 60 * u
        for i in 0..<kind.count {
            let n = Double(i), near = 0.55 + 0.75 * random(i, 3), speed = kind.speed * near * (0.85 + 0.3 * random(i, 4))
            let y = ((random(i, 2) + t * speed).truncatingRemainder(dividingBy: 1)) * tall - 30 * u
            let x = random(i, 1) * size.width + sin(t * 0.8 + n) * kind.sway * u
            let w = kind.size.width * near * u, h = kind.size.height * near * u
            let flake = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
            var g = ctx
            g.translateBy(x: x, y: y)
            // Petals and leaves turn as they fall, and are seen from the side now and then.
            if kind.sway > 15 {
                g.rotate(by: .radians(t * 0.9 + n))
                g.scaleBy(x: 1, y: 0.35 + 0.65 * abs(cos(t * 1.1 + n * 2)))
            }
            g.fill(kind.sway == 0 ? Path(roundedRect: flake, cornerRadius: w / 2) : Path(ellipseIn: flake), with: .color(PlaceColor(kind.colors[i % kind.colors.count]).color(kind.sway == 0 ? 0.5 : 0.95)))
        }
    }
}
