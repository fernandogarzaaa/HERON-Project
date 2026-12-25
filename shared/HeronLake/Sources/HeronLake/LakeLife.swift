import SwiftUI

/// Where the things on a lake stand. The Mac's wide picture and a phone's tall one have the same things in other places.
public struct LakePlaces: Sendable {
    /// Where the island meets the water. What stands on it is placed from here.
    public var island: CGPoint
    /// How large the pictures are, against a scene 220 high.
    public var scale: Double
    public var ducks, otter, turtle, lilies, lantern, boat, balloon: CGPoint

    public init(island: CGPoint, scale: Double, ducks: CGPoint, otter: CGPoint, turtle: CGPoint, lilies: CGPoint, lantern: CGPoint, boat: CGPoint, balloon: CGPoint) {
        self.island = island
        self.scale = scale
        self.ducks = ducks
        self.otter = otter
        self.turtle = turtle
        self.lilies = lilies
        self.lantern = lantern
        self.boat = boat
        self.balloon = balloon
    }

    /// The scene of 900 by 220 that the Mac and the browser draw.
    public static let wide = LakePlaces(island: CGPoint(x: 446, y: 157), scale: 1, ducks: CGPoint(x: 384, y: 197), otter: CGPoint(x: 752, y: 200),
                                        turtle: CGPoint(x: 742, y: 172), lilies: CGPoint(x: 300, y: 190), lantern: CGPoint(x: 512, y: 160),
                                        boat: CGPoint(x: 250, y: 172), balloon: CGPoint(x: 560, y: 76))

    /// A picture that fills a view, with the water beginning at `line`. What is far away moves less as the camera moves.
    static func filling(_ size: CGSize, line: Double, pan: Double) -> LakePlaces {
        let w: Double = size.width, deep: Double = size.height - line, scale = w / 390 * 0.85
        func at(_ x: Double, _ down: Double) -> CGPoint { CGPoint(x: x * w - pan * (8 + 40 * down), y: line + down * deep) }
        let island = at(0.36, 0.035), sky = CGPoint(x: 0.6 * w - pan * 7, y: line * 0.42)
        return LakePlaces(island: island, scale: scale, ducks: at(0.12, 0.17), otter: at(0.84, 0.2), turtle: at(0.74, 0.09), lilies: at(0.3, 0.25),
                          lantern: island.moved(66 * scale, 3 * scale), boat: at(0.13, 0.075), balloon: sky)
    }
}

extension CGPoint {
    func moved(_ right: Double, _ down: Double) -> CGPoint { CGPoint(x: x + right, y: y + down) }
}

/// Draws a day on a lake: its clouds or rainbow, the island in its season, what grew on it and who visits. Everything is a
/// function of the time, so a picture can be drawn for any moment, and `t` = 0 is a still one.
public struct LakeLife {
    let sky: LakeSky
    let day: LakeDay
    let t: Double
    private let art: LakePictures?
    private let colors: LakeColors
    private let light: Double

    public init(sky: LakeSky, day: LakeDay, t: Double = 0) {
        self.sky = sky
        self.day = day
        self.t = t
        art = LakePictures.all
        colors = LakeColors(sky: sky, day: day)
        light = LakePictures.all?.light[sky.rawValue] ?? 1
    }

    private var air: LakePictures.Air? { art?.air[day.weather] }

    /// How much of the sun is left behind the clouds, from 0 to 1.
    public var sunshine: Double { 1 - (air?.grey ?? 0) * 0.8 }

    private func wave(_ period: Double, _ offset: Double = 0) -> Double { sin(2 * .pi * (t + offset) / period) }

    private func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> Path { Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)) }

    /// A picture at a place. The hour dims it, except for a lit window.
    private func draw(_ shapes: [LakePictures.Shape]?, _ ctx: GraphicsContext, _ at: CGPoint, _ scale: Double, bob: Double = 0, lit: Double? = nil) {
        guard let shapes else { return }
        var c = ctx
        c.translateBy(x: at.x, y: at.y + bob * scale)
        c.scaleBy(x: scale, y: scale)
        for shape in shapes {
            let paint = (shape.glows ? shape.color : shape.color.dimmed(0.3 + 0.7 * (lit ?? light))).color
            if let width = shape.width {
                c.stroke(shape.path, with: .color(paint), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            } else {
                c.fill(shape.path, with: .color(paint))
            }
        }
    }

    // MARK: The sky

    /// The rainbow, the clouds and the balloon, behind the hills. `sky` is the part of the picture above the water.
    public func drawSky(_ ctx: GraphicsContext, in size: CGSize, places: LakePlaces) {
        guard let art, let air else { return }
        let w: Double = size.width, h: Double = size.height, k = places.scale
        if air.rainbow > 0 {
            // It stands behind the island, and comes down on both sides of it.
            let middle = places.island.moved(-46 * k, 39 * k)
            for (i, colour) in art.bow.enumerated() {
                let r = (168 - Double(i) * 5) * k
                ctx.stroke(oval(middle.x, middle.y, r, r), with: .color(LakeRGB(colour).color.opacity(0.5 * air.rainbow)), lineWidth: 5.2 * k)
            }
        }
        let white = LakeRGB(255, 255, 255).mixed(with: colors.skyTop, sky == .night ? 0.72 : 0.1)
        let tone = white.mixed(with: colors.skyTop.dimmed(0.8), min(1, air.grey)).color.opacity(0.5 + air.grey * 0.45)
        let sizes: [Double] = [1, 0.8, 1.25, 0.9, 1.4, 1.1, 1.5, 1, 1.3], drift = 35 * k * wave(180 - day.wind * 100)
        // A narrow picture has room for fewer.
        let clouds = Int((Double(air.clouds) * min(1, w / k / 600)).rounded(.up))
        for i in 0..<clouds {
            let n = Double(i), s = sizes[i % sizes.count] * k
            let x = (n * 0.381 + 0.08).truncatingRemainder(dividingBy: 1.02) * w + drift
            let y = (0.2 + (n * 0.29).truncatingRemainder(dividingBy: 1) * 0.5) * h
            var cloud = oval(x, y, 46 * s, 9 * s)
            cloud.addPath(oval(x - 14 * s, y - 8 * s, 19 * s, 12 * s))
            cloud.addPath(oval(x + 10 * s, y - 11 * s, 21 * s, 15 * s))
            cloud.addPath(oval(x + 28 * s, y - 3 * s, 14 * s, 8 * s))
            ctx.fill(cloud, with: .color(tone))
        }
        if grew("balloon") { draw(art.grown["balloon"], ctx, places.balloon, k, bob: 3 * wave(9)) }
    }

    /// Snow on the hills of the wide scene.
    public func drawSnowOnHills(_ ctx: GraphicsContext) {
        guard art?.land[day.season]?.snowy == true else { return }
        ctx.fill(Self.snowOnHills, with: .color(LakeRGB(244, 249, 253).dimmed(0.35 + 0.65 * light).color.opacity(0.85)))
    }

    private static let snowOnHills = LakeOutline.path("M40 113 Q100 98 160 113 Q130 109 112 116 Q86 108 40 113 Z M462 109 Q510 90 556 106 Q526 104 508 113 Q486 104 462 109 Z M640 126 Q720 116 800 120 Q740 121 700 128 Q670 122 640 126 Z")

    // MARK: On the water

    private func grew(_ id: String) -> Bool { day.focus.grown.contains { $0.id == id } }

    /// The island, what grew, and the visitors.
    public func drawWater(_ ctx: GraphicsContext, places: LakePlaces) {
        guard let art else { return }
        let k = places.scale
        func onIsland(_ x: Double, _ y: Double) -> CGPoint { places.island.moved(x * k, y * k) }
        func bob(_ offset: Double = 0) -> Double { -0.8 + 0.8 * wave(6.8, offset) }
        draw(art.island[day.season], ctx, places.island, k)
        if grew("hut") { draw(art.grown["hut"], ctx, onIsland(-52, -3), k) }
        if grew("lantern") { draw(art.grown["lantern"], ctx, places.lantern, k) }
        if grew("boat") { draw(art.grown["boat"], ctx, places.boat, k, bob: bob(1)) }
        if grew("lilies") { draw(art.grown["lilies"], ctx, places.lilies, k, bob: bob(2)) }
        for visitor in day.visitors {
            switch visitor.id {
            case "ducks":
                let swim = 14 * k * wave(48)
                draw(art.visitors["duck"], ctx, places.ducks.moved(swim, 0), k, bob: bob())
                for i in 0..<max(0, min(8, visitor.count)) {
                    let behind = (32 + Double(i) * 17) * k, at = places.ducks.moved(swim + behind, i % 2 == 0 ? -k : 1.5 * k)
                    draw(art.visitors["duckling"], ctx, at, k, bob: bob(Double(i) * 0.7))
                }
            case "otter": draw(art.visitors["otter"], ctx, places.otter, k, bob: bob(3))
            case "turtle": draw(art.visitors["turtle"], ctx, places.turtle, k * 0.9)
            case "deer": draw(art.visitors["deer"], ctx, onIsland(-16, -5), k)
            case "owl":
                // It sits in the tree, or on the ground under a palm.
                let at = ["dry", "rainy"].contains(day.season) ? onIsland(44, -4) : day.season == "winter" ? onIsland(36, -52) : onIsland(34, -48)
                // It comes for the night, so the dark hides it less.
                draw(art.visitors["owl"], ctx, at, k, lit: max(light, 0.6))
            default: break
            }
        }
    }

    /// The rod Heron holds while the owner focuses, at Heron's feet.
    public func drawRod(_ ctx: GraphicsContext, at feet: CGPoint, scale: Double = 1) {
        if day.focus.until != nil { draw(art?.grown["rod"], ctx, feet, scale) }
    }

    // MARK: In the air

    /// Whether anything falls or hangs in the air, so a view for it is needed.
    public var hasAir: Bool { (air?.fog ?? 0) > 0.3 || falling != nil }

    private var falling: (kind: String, LakePictures.Falls)? {
        let kind = ["rain", "snow"].contains(day.weather) ? day.weather : day.season
        return art?.falls[kind].map { (kind, $0) }
    }

    /// Rain, snow, petals, leaves or fog, in front of everything. `line` is where the water begins.
    public func drawAir(_ ctx: GraphicsContext, in size: CGSize, line: Double, scale k: Double) {
        guard let air else { return }
        let w: Double = size.width, h: Double = size.height
        if air.fog > 0.3 {
            let mist = LakeRGB(235, 240, 243).dimmed(0.3 + 0.7 * light).color
            let shade = Gradient(stops: [.init(color: mist.opacity(air.fog * 0.55), location: 0), .init(color: mist.opacity(air.fog * 0.5), location: 0.45), .init(color: mist.opacity(0), location: 1)])
            for i in 0..<3 {
                let n = Double(i), wide = w * 0.8
                var c = ctx
                c.translateBy(x: w * (0.5 + 0.067 * n) + 35 * k * wave(120, n * 20), y: line + (-30 + 36 * n) * k)
                // A round fade, pressed flat.
                c.scaleBy(x: 1, y: (42 + 6 * n) * k / wide)
                c.fill(oval(0, 0, wide, wide), with: .radialGradient(shade, center: .zero, startRadius: 0, endRadius: wide))
            }
        }
        guard let (kind, falls) = falling else { return }
        let rain = kind == "rain", high = h / k + 28
        let paints = falls.colours.map { LakeRGB($0).color.opacity(rain ? 0.5 : 0.9) }
        for i in 0..<falls.count {
            let speed = falls.speed / (0.75 + Self.dice(i, 4) * 0.5)
            let down = (t * speed / high + Self.dice(i, 2)).truncatingRemainder(dividingBy: 1)
            let sway = (Self.dice(i, 3) - 0.5) * 2 * falls.sway * sin(down * .pi)
            let lean = rain ? (4 + day.wind * 10) * .pi / 180 : Self.dice(i, 5) * .pi
            var c = ctx
            c.translateBy(x: Self.dice(i, 1) * w + sway * k, y: (down * high - 14) * k)
            c.rotate(by: .radians(lean))
            c.fill(oval(0, 0, falls.width / 2 * k, falls.height / 2 * k), with: .color(paints[i % paints.count]))
        }
    }

    /// Numbers that look random and are the same every time.
    static func dice(_ i: Int, _ k: Int) -> Double {
        let v = sin(Double(i) * 127.1 + Double(k) * 311.7) * 43758.5453
        return v - v.rounded(.down)
    }
}

/// What falls or hangs in front of the lake, as a view of its own: the phone's characters stand between it and the water.
/// It is empty, and costs nothing, on a clear day.
public struct LakeAir: View {
    let sky: LakeSky
    let day: LakeDay?
    let still: Bool
    /// Where the water begins, in parts of the height.
    let horizon: Double

    public init(sky: LakeSky, day: LakeDay?, still: Bool, horizon: Double) { (self.sky, self.day, self.still, self.horizon) = (sky, day, still, horizon) }

    public var body: some View {
        if let day, LakeLife(sky: sky, day: day).hasAir {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: still)) { context in
                let t = still ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100_000)
                let life = LakeLife(sky: sky, day: day, t: t)
                Canvas { ctx, size in life.drawAir(ctx, in: size, line: size.height * horizon, scale: size.width / 390) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
