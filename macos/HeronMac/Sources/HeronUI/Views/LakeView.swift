import AppKit
import HeronAvatar
import SwiftUI
import HeronCore

extension LakeSky {
    /// The scene's colours: the water and the land, which the season and the weather change, and the heron.
    struct Palette: Sendable {
        let land: LakeColors
        let bird, wing, pale, dark: Color

        var skyTop: Color { land.top }
        var skyLow: Color { land.low }
        var sun: Color { land.sun }
        var far: Color { land.far }
        var near: Color { land.near }
        var waterTop: Color { land.waterTop }
        var waterLow: Color { land.waterLow }
        var reed: Color { land.reed }
    }

    var palette: Palette { palette(on: nil) }

    func palette(on day: LakeDay?) -> Palette {
        func p(_ bird: UInt32, _ wing: UInt32, _ pale: UInt32, _ dark: UInt32) -> Palette {
            Palette(land: LakeColors(sky: self, day: day), bird: Color(hex: bird), wing: Color(hex: wing), pale: Color(hex: pale), dark: Color(hex: dark))
        }
        return switch self {
        case .dawn: p(0x5B6B7D, 0x435264, 0xEEF3F6, 0x22303C)
        case .day: p(0x5E7486, 0x465B6D, 0xEEF3F6, 0x22303C)
        case .dusk: p(0x33445A, 0x243347, 0xC9D2DC, 0x131D29)
        case .night: p(0x6E88A0, 0x4F6A84, 0xC5D4E1, 0x0A1420)
        }
    }

    /// Where the sun, or at night the moon, stands in the scene.
    static func sunPosition(hour: Int) -> CGPoint {
        if at(hour: hour) == .night { return CGPoint(x: 250, y: 66) }
        return CGPoint(x: 140 + Double(max(0, hour - 5)) * 26, y: 62 + Double(abs(hour - 13)) * 5)
    }
}

/// How the heron holds its neck, and whether it has a fish.
struct LakePose: Equatable, Sendable {
    var neckDegrees = 0.0
    var neckStretch = 1.0
    var fishOpacity = 0.0

    /// Down in 0.35 s, up again with a fish by 0.9 s, and the fish is gone by 1.65 s.
    static let catchDuration = 1.65

    static func at(sinceCatch t: Double?, sinceLook: Double?) -> LakePose {
        if let t, t >= 0, t < catchDuration {
            let dip = smooth(t / 0.35) - smooth((t - 0.48) / 0.42)
            let fish = t < 0.32 ? 0 : 1 - smooth((t - 1.3) / 0.35)
            return LakePose(neckDegrees: -100 * dip, neckStretch: 1 + 0.22 * dip, fishOpacity: fish)
        }
        if let l = sinceLook, l >= 0, l < 1.8 {
            return LakePose(neckDegrees: -9 * (smooth(l / 0.35) - smooth((l - 1.4) / 0.4)))
        }
        return LakePose()
    }

    /// 0 to 1 with a soft start and end, held outside the range.
    static func smooth(_ x: Double) -> Double {
        let c = min(1, max(0, x))
        return c * c * (3 - 2 * c)
    }
}

/// What has touched the lake: rings on the water, where the heron last looked, and its last catch.
@MainActor
@Observable
final class LakeScene {
    struct Ring: Equatable, Sendable {
        var center: CGPoint
        var width: Double
        var start: Date
    }

    static let ringDuration = 1.9
    private(set) var rings: [Ring] = []
    private(set) var lookedAt: Date?
    private(set) var caughtAt: Date?
    @ObservationIgnored private var lastHover = Date.distantPast

    /// The pointer crossed the water. Rings are at least 0.14 s apart, so a fast move leaves a trail and not a blur.
    func hover(at p: CGPoint, now: Date = Date()) {
        guard LakeGeometry.isWater(p), now.timeIntervalSince(lastHover) >= 0.14 else { return }
        lastHover = now
        add(p, 26, now)
        look(now)
    }

    func tap(at p: CGPoint, now: Date = Date()) {
        guard LakeGeometry.isWater(p) else { return }
        add(p, 80, now)
        add(p, 50, now.addingTimeInterval(0.22))
        look(now)
    }

    /// A task is finished: the heron catches a fish.
    func catchFish(now: Date = Date()) {
        caughtAt = now
        add(LakeGeometry.beakInWater, 60, now.addingTimeInterval(0.3))
        add(LakeGeometry.beakInWater, 90, now.addingTimeInterval(0.48))
    }

    private func look(_ now: Date) {
        // A look in progress is held, not started again, so the head does not twitch.
        if let l = lookedAt, now.timeIntervalSince(l) < 1.8 { return }
        lookedAt = now
    }

    private func add(_ p: CGPoint, _ width: Double, _ start: Date) {
        rings.removeAll { start.timeIntervalSince($0.start) > Self.ringDuration }
        rings.append(Ring(center: p, width: width, start: start))
    }
}

/// The scene is drawn at 900 by 220 and scaled to fill, keeping its right edge and its bottom.
enum LakeGeometry {
    static let size = CGSize(width: 900, height: 220)
    static let waterline = 148.0
    static let freeSky = 14.0
    static let feet = CGPoint(x: 655, y: 172)
    static let beakInWater = CGPoint(x: 588, y: 173)

    static func scale(for view: CGSize) -> Double { max(view.width / size.width, view.height / size.height) }

    static func origin(for view: CGSize) -> CGPoint {
        let s = scale(for: view)
        // What doesn't fit goes from the water at the bottom: only this much of the sky is above the heron's head.
        return CGPoint(x: view.width - size.width * s, y: -min(size.height * s - view.height, freeSky * s))
    }

    /// A point in the view, as a point in the scene.
    static func scenePoint(_ p: CGPoint, in view: CGSize) -> CGPoint {
        let s = scale(for: view), o = origin(for: view)
        guard s > 0 else { return .zero }
        return CGPoint(x: (p.x - o.x) / s, y: (p.y - o.y) / s)
    }

    static func isWater(_ p: CGPoint) -> Bool { p.y > waterline }
}

/// The lake at the top of Today: Heron in the water of the 3D lake under a sky that follows the hour, with the season, the weather and
/// the visitors of the owner's day once the core has told them. It is decoration, so it is
/// hidden from VoiceOver; everything it hints at is said in words below it. Reduce Motion draws it still.
struct LakeView: View {
    let scene: LakeScene
    let hour: Int
    /// Something waits for the owner: the rings at the heron's legs are gold.
    let waiting: Bool
    /// nil: the plain lake of the hour.
    var day: LakeDay?
    /// The owner's Heron, which wades in the 3D lake.
    var look = AgentLook()
    /// Across the whole top of the page, without corners of its own.
    var edgeToEdge = false
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @Environment(\.controlActiveState) private var controlActive
    @Environment(\.scenesRest) private var rests
    @State private var touch = LakeTouch()

    private var still: Bool { reduceMotion || snapshotMode }

    var body: some View {
        // A wide window gives it more height, so filling the width doesn't cut off the heron's head.
        Color.clear
            .aspectRatio(edgeToEdge ? 5 : 4.4, contentMode: .fit)
            .frame(maxWidth: .infinity, minHeight: edgeToEdge ? 150 : 180, maxHeight: edgeToEdge ? 250 : 300)
            // A picture of the page can't hold the live 3D view, and some computers can't draw it: both keep the painting.
            .overlay {
                if !snapshotMode, LakeStage3D.canShow { place } else { picture }
            }
            .clipShape(RoundedRectangle(cornerRadius: edgeToEdge ? 0 : Radius.sheet, style: .continuous))
            .accessibilityHidden(true)
    }

    private var place: some View {
        GeometryReader { geo in
            ZStack {
                LakeStageView(framing: .banner,
                              shown: LakeStage3D.Shown(look: look, hour: hour, day: day, waiting: waiting, gold: NSColor(theme.waitingMark)),
                              still: reduceMotion, paused: rests || controlActive == .inactive, caughtAt: scene.caughtAt, touch: touch)
                // Rain, snow, leaves and fog fall in front of everything. Most days have none, and then nothing is drawn here.
                if let day, LakeLife(sky: LakeSky.at(hour: hour), day: day, t: 0).hasAir {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: still || rests || controlActive == .inactive)) { context in
                        Canvas { ctx, size in
                            let t = still ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100_000)
                            LakeLife(sky: LakeSky.at(hour: hour), day: day, t: t).drawAir(ctx, in: size, line: size.height * 0.45, scale: size.height / 220)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard !reduceMotion else { return }
                if case .active(let p) = phase { touch.stage?.hover(at: p) } else { touch.stage?.hover(at: nil) }
            }
            .onTapGesture(coordinateSpace: .local) { p in
                if !reduceMotion { touch.stage?.tap(at: p) }
            }
        }
    }

    private var picture: some View {
        GeometryReader { geo in
            // Paused behind other windows, so it costs nothing while nobody looks.
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: still || rests || controlActive == .inactive)) { context in
                let painter = TodayLakePainter(palette: LakeSky.at(hour: hour).palette(on: day), day: day, hour: hour, now: context.date, still: still,
                                          rings: still ? [] : scene.rings, lookedAt: scene.lookedAt, caughtAt: scene.caughtAt,
                                          legRing: waiting ? theme.waitingMark : Color.white)
                Canvas { ctx, size in painter.draw(ctx, size) }
            }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                if !still, case .active(let p) = phase { scene.hover(at: LakeGeometry.scenePoint(p, in: geo.size)) }
            }
            .onTapGesture(coordinateSpace: .local) { p in
                if !still { scene.tap(at: LakeGeometry.scenePoint(p, in: geo.size)) }
            }
        }
    }
}

/// Draws one frame. Everything is a function of the time, so a frame can be drawn for any moment.
struct TodayLakePainter {
    let palette: LakeSky.Palette
    var day: LakeDay?
    let hour: Int
    let now: Date
    let still: Bool
    let rings: [LakeScene.Ring]
    let lookedAt: Date?
    let caughtAt: Date?
    let legRing: Color
    /// False where a 3D character stands in the water instead.
    var showsHeron = true
    /// False where words stand in front of the lake.
    var showsReeds = true

    private var t: Double { still ? 0 : now.timeIntervalSinceReferenceDate }
    private var sky: LakeSky { LakeSky.at(hour: hour) }
    private var life: LakeLife? { day.map { LakeLife(sky: sky, day: $0, t: still ? 0 : t.truncatingRemainder(dividingBy: 100_000)) } }

    /// Back and forth between -1 and 1 over `period` seconds.
    private func wave(_ period: Double, _ offset: Double = 0) -> Double { sin(2 * .pi * (t + offset) / period) }

    func draw(_ context: GraphicsContext, _ size: CGSize) {
        var ctx = context
        let s = LakeGeometry.scale(for: size), o = LakeGeometry.origin(for: size)
        ctx.translateBy(x: o.x, y: o.y)
        ctx.scaleBy(x: s, y: s)
        let life = self.life, above = CGSize(width: LakeGeometry.size.width, height: LakeGeometry.waterline)
        // Drawn large, the lake grows but its stars stay small.
        drawSky(ctx, life, starScale: min(1, 1.4 / s))
        life?.drawSky(ctx, in: above, places: .wide)
        drawHills(ctx)
        life?.drawSnowOnHills(ctx)
        drawWater(ctx)
        life?.drawWater(ctx, places: .wide)
        drawRings(ctx)
        life?.drawRod(ctx, at: LakeGeometry.feet)
        if showsHeron { drawHeron(ctx) }
        if showsReeds {
            drawReeds(ctx, x: 812, count: 9, offset: 0)
            drawReeds(ctx, x: 20, count: 6, offset: 3)
        }
        life?.drawAir(ctx, in: LakeGeometry.size, line: LakeGeometry.waterline, scale: 1)
    }

    private func gradient(_ a: Color, _ b: Color, from: Double, to: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: [a, b]), startPoint: CGPoint(x: 0, y: from), endPoint: CGPoint(x: 0, y: to))
    }

    private func disc(_ c: CGPoint, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)) }

    private func drawSky(_ ctx: GraphicsContext, _ life: LakeLife?, starScale: Double) {
        ctx.fill(Path(CGRect(x: 0, y: 0, width: 900, height: 150)), with: gradient(palette.skyTop, palette.skyLow, from: 0, to: 150))
        if sky == .night {
            let stars: [(Double, Double)] = [(60, 30), (130, 62), (190, 34), (340, 40), (402, 74), (470, 30), (548, 52), (720, 34), (792, 60), (860, 38)]
            for (i, star) in stars.enumerated() {
                let glow = still ? 0.9 : 0.62 + 0.38 * wave(4, Double(i) * 0.7)
                ctx.fill(disc(CGPoint(x: star.0, y: star.1), (i % 3 == 0 ? 1.7 : 1.1) * starScale), with: .color(.white.opacity(glow)))
            }
        }
        let sun = LakeSky.sunPosition(hour: hour)
        let shine = life?.sunshine ?? 1
        ctx.fill(disc(sun, 34), with: .color(palette.sun.opacity(0.22 * shine)))
        ctx.fill(disc(sun, 19), with: .color(palette.sun.opacity(shine)))
        // A day brings its own clouds.
        if sky != .night, life == nil {
            let drift = 35 * wave(180)
            cloud(ctx, x: 300 + drift, y: 62, scale: 1, opacity: 0.55)
            cloud(ctx, x: 96 + drift, y: 88, scale: 0.72, opacity: 0.4)
        }
    }

    private func cloud(_ ctx: GraphicsContext, x: Double, y: Double, scale: Double, opacity: Double) {
        var c = ctx
        c.translateBy(x: x, y: y)
        c.scaleBy(x: scale, y: scale)
        var p = Path()
        p.move(to: .zero)
        p.addQuadCurve(to: CGPoint(x: 30, y: -10), control: CGPoint(x: 10, y: -18))
        p.addQuadCurve(to: CGPoint(x: 62, y: -14), control: CGPoint(x: 42, y: -26))
        p.addQuadCurve(to: CGPoint(x: 86, y: 0), control: CGPoint(x: 84, y: -18))
        p.closeSubpath()
        c.fill(p, with: .color(.white.opacity(opacity)))
    }

    private func drawHills(_ ctx: GraphicsContext) {
        var far = Path()
        far.move(to: CGPoint(x: 0, y: 132))
        far.addQuadCurve(to: CGPoint(x: 190, y: 122), control: CGPoint(x: 90, y: 92))
        far.addQuadCurve(to: CGPoint(x: 400, y: 112), control: CGPoint(x: 290, y: 152))
        far.addQuadCurve(to: CGPoint(x: 610, y: 124), control: CGPoint(x: 510, y: 72))
        far.addQuadCurve(to: CGPoint(x: 900, y: 100), control: CGPoint(x: 710, y: 176))
        far.addLine(to: CGPoint(x: 900, y: 152))
        far.addLine(to: CGPoint(x: 0, y: 152))
        far.closeSubpath()
        ctx.fill(far, with: .color(palette.far))
        var near = Path()
        near.move(to: CGPoint(x: 0, y: 142))
        near.addQuadCurve(to: CGPoint(x: 260, y: 138), control: CGPoint(x: 120, y: 118))
        near.addQuadCurve(to: CGPoint(x: 560, y: 136), control: CGPoint(x: 400, y: 158))
        near.addQuadCurve(to: CGPoint(x: 900, y: 126), control: CGPoint(x: 720, y: 114))
        near.addLine(to: CGPoint(x: 900, y: 152))
        near.addLine(to: CGPoint(x: 0, y: 152))
        near.closeSubpath()
        ctx.fill(near, with: .color(palette.near))
    }

    private func drawWater(_ ctx: GraphicsContext) {
        ctx.fill(Path(CGRect(x: 0, y: LakeGeometry.waterline, width: 900, height: 72)),
                 with: gradient(palette.waterTop, palette.waterLow, from: LakeGeometry.waterline, to: 220))
        if showsHeron { drawReflection(ctx) }
        // Glints drift along the surface, the near ones more slowly.
        let lines: [(y: Double, offset: Double, opacity: Double)] = [(158, 0, 0.5), (170, 60, 0.35), (186, 20, 0.28), (204, 110, 0.2)]
        for (i, line) in lines.enumerated() {
            let speed = 332 / (11 + Double(i) * 4)
            let shift = (t * speed).truncatingRemainder(dividingBy: 166)
            var p = Path()
            var x = -line.offset - 166 + shift
            while x < 900 {
                p.move(to: CGPoint(x: x, y: line.y))
                p.addLine(to: CGPoint(x: x + 46, y: line.y))
                x += 166
            }
            ctx.stroke(p, with: .color(.white.opacity(line.opacity)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
    }

    private func drawReflection(_ ctx: GraphicsContext) {
        var mirror = ctx
        mirror.translateBy(x: LakeGeometry.feet.x, y: LakeGeometry.feet.y)
        mirror.scaleBy(x: 1, y: -0.42)
        mirror.fill(bodyPath, with: .color(palette.dark.opacity(0.2)))
    }

    private func drawRings(_ ctx: GraphicsContext) {
        guard !still else { return }
        for r in rings { ring(ctx, r.center, r.width, age: now.timeIntervalSince(r.start), color: .white) }
        // Rings also spread from the heron's legs now and then.
        if showsHeron { ring(ctx, CGPoint(x: 659, y: 172), 44, age: t.truncatingRemainder(dividingBy: 2.6), color: legRing) }
    }

    private func ring(_ ctx: GraphicsContext, _ c: CGPoint, _ width: Double, age: Double, color: Color) {
        guard age >= 0, age < LakeScene.ringDuration else { return }
        let p = age / LakeScene.ringDuration
        let eased = 1 - (1 - p) * (1 - p)
        let rx = width * (0.12 + 0.88 * eased), ry = rx * 0.24
        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2)),
                   with: .color(color.opacity(0.85 * (1 - eased))), lineWidth: 1.4)
    }

    // MARK: The heron. Its feet are at the origin and it faces left.

    private var bodyPath: Path {
        var p = Path()
        p.move(to: CGPoint(x: -18, y: -72))
        p.addCurve(to: CGPoint(x: 25, y: -77), control1: CGPoint(x: -16, y: -88), control2: CGPoint(x: 8, y: -90))
        p.addCurve(to: CGPoint(x: 55, y: -42), control1: CGPoint(x: 39, y: -66), control2: CGPoint(x: 49, y: -54))
        p.addCurve(to: CGPoint(x: 1, y: -46), control1: CGPoint(x: 38, y: -41), control2: CGPoint(x: 14, y: -41))
        p.addCurve(to: CGPoint(x: -18, y: -72), control1: CGPoint(x: -11, y: -51), control2: CGPoint(x: -19, y: -60))
        p.closeSubpath()
        return p
    }

    private func drawHeron(_ ctx: GraphicsContext) {
        var c = ctx
        c.translateBy(x: LakeGeometry.feet.x, y: LakeGeometry.feet.y)
        var legs = Path()
        legs.addLines([CGPoint(x: -1, y: 0), CGPoint(x: 1, y: -24), CGPoint(x: -1, y: -48)])
        legs.addLines([CGPoint(x: 9, y: 0), CGPoint(x: 12, y: -23), CGPoint(x: 9, y: -47)])
        c.stroke(legs, with: .color(palette.dark), style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
        c.translateBy(x: 0, y: -0.8 + 0.8 * wave(10))

        var tail = Path()
        tail.move(to: CGPoint(x: 26, y: -49))
        tail.addCurve(to: CGPoint(x: 60, y: -30), control1: CGPoint(x: 40, y: -46), control2: CGPoint(x: 52, y: -38))
        tail.addCurve(to: CGPoint(x: 22, y: -42), control1: CGPoint(x: 44, y: -32), control2: CGPoint(x: 30, y: -36))
        tail.closeSubpath()
        c.fill(tail, with: .color(palette.wing))
        c.fill(bodyPath, with: .color(palette.bird))
        var wing = Path()
        wing.move(to: CGPoint(x: -6, y: -77))
        wing.addCurve(to: CGPoint(x: 50, y: -43), control1: CGPoint(x: 12, y: -84), control2: CGPoint(x: 28, y: -72))
        wing.addCurve(to: CGPoint(x: -6, y: -77), control1: CGPoint(x: 30, y: -45), control2: CGPoint(x: 6, y: -50))
        wing.closeSubpath()
        c.fill(wing, with: .color(palette.wing))
        var plumes = Path()
        plumes.move(to: CGPoint(x: -16, y: -66))
        plumes.addCurve(to: CGPoint(x: -8, y: -44), control1: CGPoint(x: -16, y: -57), control2: CGPoint(x: -13, y: -50))
        plumes.move(to: CGPoint(x: -12, y: -62))
        plumes.addCurve(to: CGPoint(x: -3, y: -46), control1: CGPoint(x: -11, y: -55), control2: CGPoint(x: -8, y: -50))
        c.stroke(plumes, with: .color(palette.pale), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        drawHead(c)
    }

    private func drawHead(_ ctx: GraphicsContext) {
        let pose = still ? LakePose() : LakePose.at(sinceCatch: caughtAt.map { now.timeIntervalSince($0) },
                                                   sinceLook: lookedAt.map { now.timeIntervalSince($0) })
        var c = ctx
        // The neck turns where it meets the body.
        c.translateBy(x: -9, y: -72)
        c.rotate(by: .degrees(pose.neckDegrees))
        c.scaleBy(x: 1, y: pose.neckStretch)
        c.translateBy(x: 9, y: 72)

        var neck = Path()
        neck.move(to: CGPoint(x: -9, y: -72))
        neck.addCurve(to: CGPoint(x: -17, y: -102), control1: CGPoint(x: -27, y: -80), control2: CGPoint(x: -30, y: -93))
        neck.addCurve(to: CGPoint(x: -21, y: -127), control1: CGPoint(x: -5, y: -110), control2: CGPoint(x: -8, y: -124))
        c.stroke(neck, with: .color(palette.pale), style: StrokeStyle(lineWidth: 8.5, lineCap: .round))
        var head = Path()
        head.move(to: CGPoint(x: -28, y: -131.5))
        head.addCurve(to: CGPoint(x: -9, y: -129), control1: CGPoint(x: -24, y: -137), control2: CGPoint(x: -13, y: -136))
        head.addCurve(to: CGPoint(x: -29, y: -125), control1: CGPoint(x: -12, y: -122), control2: CGPoint(x: -24, y: -121))
        head.closeSubpath()
        c.fill(head, with: .color(palette.pale))
        var crest = Path()
        crest.move(to: CGPoint(x: -27, y: -132))
        crest.addCurve(to: CGPoint(x: 14, y: -123), control1: CGPoint(x: -20, y: -138), control2: CGPoint(x: -8, y: -135))
        crest.addCurve(to: CGPoint(x: -18, y: -129), control1: CGPoint(x: 2, y: -126), control2: CGPoint(x: -8, y: -127))
        crest.closeSubpath()
        c.fill(crest, with: .color(palette.dark))
        var beak = Path()
        beak.addLines([CGPoint(x: -28, y: -131), CGPoint(x: -64, y: -122.5), CGPoint(x: -28, y: -124.5)])
        beak.closeSubpath()
        c.fill(beak, with: .color(Color(hex: 0xD98A5B)))
        let blinking = !still && t.truncatingRemainder(dividingBy: 6) > 5.85
        c.fill(disc(CGPoint(x: -23, y: -128.5), blinking ? 2.3 : 1.7), with: .color(blinking ? palette.pale : palette.dark))
        if pose.fishOpacity > 0 { drawFish(c, opacity: pose.fishOpacity) }
    }

    /// Held across the tip of the beak, wriggling.
    private func drawFish(_ ctx: GraphicsContext, opacity: Double) {
        var c = ctx
        c.opacity = opacity
        c.translateBy(x: -58, y: -135)
        c.rotate(by: .degrees(16 * wave(0.4)))
        var fish = Path()
        fish.move(to: .zero)
        fish.addQuadCurve(to: CGPoint(x: 0, y: 22), control: CGPoint(x: -8, y: 10))
        fish.addLine(to: CGPoint(x: -6, y: 30))
        fish.addLine(to: CGPoint(x: 6, y: 30))
        fish.addLine(to: CGPoint(x: 0, y: 22))
        fish.addQuadCurve(to: .zero, control: CGPoint(x: 8, y: 10))
        fish.closeSubpath()
        c.fill(fish, with: .color(palette.pale))
        c.stroke(fish, with: .color(palette.wing), lineWidth: 1.2)
    }

    private func drawReeds(_ ctx: GraphicsContext, x: Double, count: Int, offset: Double) {
        var c = ctx
        let middle = CGPoint(x: x + Double(count) * 4.5, y: 222)
        c.translateBy(x: middle.x, y: middle.y)
        c.rotate(by: .degrees(0.3 + 1.9 * wave(14, offset)))
        c.translateBy(x: -middle.x, y: -middle.y)
        for i in 0..<count {
            let height = Double(58 + (i * 37) % 46)
            let foot = x + Double(i) * 9
            let tip = CGPoint(x: foot + (i % 2 == 0 ? -5 : 7), y: 222 - height)
            var stem = Path()
            stem.move(to: CGPoint(x: foot, y: 222))
            stem.addQuadCurve(to: tip, control: CGPoint(x: foot, y: 222 - height / 2))
            c.stroke(stem, with: .color(palette.reed), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            if i % 2 == 1 {
                var head = Path()
                head.move(to: tip)
                head.addLine(to: CGPoint(x: tip.x, y: tip.y + 14))
                c.stroke(head, with: .color(palette.reed), style: StrokeStyle(lineWidth: 6, lineCap: .round))
            }
        }
    }
}
