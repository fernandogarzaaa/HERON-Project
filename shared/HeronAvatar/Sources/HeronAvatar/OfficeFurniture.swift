import SceneKit
import Metal
import simd
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Draws what `room.js` describes: furniture, walls and floor. The browser draws the same shapes with three.js.
@MainActor
public final class OfficeFurniture {
    public let node = SCNNode()
    private var ticks: [(Float, Bool, Date) -> Void] = []

    /// `clay` is the room's surface, shared by all its pieces. `flat` pieces lie on the floor and cast no shadow.
    /// `body` replaces the plain shapes of `parts`; what moves or glows stays.
    public init(_ model: OfficeModel, clay: SCNMaterial, night: Bool, flat: Bool = false, body: SCNNode? = nil) {
        if let body {
            node.addChildNode(body)
        } else if !model.parts.isEmpty {
            let shape = OfficeShape()
            for part in model.parts { shape.add(part) }
            let solid = shape.node(clay)
            solid.castsShadow = !flat
            node.addChildNode(solid)
        }
        for one in model.live { bring(one, clay: clay, night: night) }
    }

    public convenience init(_ piece: OfficeBuilt.Piece, clay: SCNMaterial, night: Bool, body: SCNNode? = nil) {
        self.init(OfficeModel(parts: piece.parts, live: piece.live), clay: clay, night: night, flat: ["rug", "carpet", "stripes", "mat"].contains(piece.kind), body: body)
        node.simdPosition = v3(piece.x, piece.y, piece.z)
        node.simdOrientation = simd_quatf(angle: piece.yaw, axis: v3(0, 1, 0))
        node.simdScale = SIMD3(repeating: piece.scale)
        node.name = "piece:" + piece.id
    }

    public func step(time: Float, still: Bool, date: Date) { for tick in ticks { tick(time, still, date) } }

    /// The lamps of a room that light what is around them, at most `most`: each one costs the graphics chip on every surface.
    public static func lamps(_ room: OfficeBuilt, most: Int = 6) -> [OfficeLamp] {
        func light(_ one: OfficeLive) -> OfficeLamp? {
            switch one.kind {
            case "lamp": OfficeLamp(at: one.at - v3(0, 0.2, 0))
            case "glow": OfficeLamp(at: one.at, reach: one.reach ?? 4.5, power: 0.6)
            case "flame": OfficeLamp(at: one.at + v3(0, 0.5, 0.7), color: OfficeColor(0xFF9E5E), reach: one.reach ?? 5, power: 0.8)
            default: nil
            }
        }
        var all = room.shell.live.compactMap(light)
        for piece in room.pieces {
            let turn = simd_quatf(angle: piece.yaw, axis: v3(0, 1, 0))
            for var lamp in piece.live.compactMap(light) {
                lamp.at = v3(piece.x, piece.y, piece.z) + turn.act(lamp.at * piece.scale)
                all.append(lamp)
            }
        }
        return Array(all.prefix(most))
    }

    /// How wide each board of the room's floor is. nil when the floor is not made of boards.
    public static func boards(_ room: OfficeBuilt) -> Float? {
        let wide = room.bounds.x1 - room.bounds.x0
        // A board is a thin box as long as the room and less than a metre across.
        let count = room.shell.parts.filter { part in
            let n = part.numbers
            guard part.kind == "box", n.count == 10 else { return false }
            return abs(n[0] - wide) < 0.001 && abs(n[1] - 0.04) < 0.001 && n[2] < 1
        }.count
        return count > 0 ? (room.bounds.z1 - room.bounds.z0) / Float(count) : nil
    }

    // MARK: What moves or glows

    private func put(_ geometry: SCNGeometry, _ material: SCNMaterial, at: SIMD3<Float>) -> SCNNode {
        geometry.materials = [material]
        let made = SCNNode(geometry: geometry)
        made.simdPosition = at
        made.castsShadow = false
        node.addChildNode(made)
        return made
    }

    private static func ball(_ radius: Float) -> SCNSphere {
        let ball = SCNSphere(radius: CGFloat(radius))
        ball.segmentCount = 14
        return ball
    }

    private func bring(_ one: OfficeLive, clay: SCNMaterial, night: Bool) {
        let at = one.at
        switch one.kind {
        case "water": water(one, clay: clay, night: night)
        case "steam":
            for i in 0..<3 {
                let puff = put(Self.ball(0.035), OfficeLight.flat(OfficeColor(0xFFFFFF)), at: at)
                puff.opacity = 0
                ticks.append { t, still, _ in
                    if still { return }
                    let k = (t / 2.6 + Float(i) / 3).truncatingRemainder(dividingBy: 1)
                    puff.simdPosition = v3(at.x + sin(k * 5 + Float(i)) * 0.025, at.y - 0.02 + k * 0.34, at.z)
                    puff.simdScale = SIMD3(repeating: 0.6 + k)
                    puff.opacity = CGFloat(0.42 * sin(k * .pi))
                }
            }
        case "hands": hands(at)
        case "lamp":
            if night { _ = put(Self.ball(0.12), OfficeLight.flat(OfficeColor(0xFFE3B5)), at: at) }
        case "glow":
            _ = put(Self.ball(one.r ?? 0.1), OfficeLight.flat(OfficeColor(night ? 0xFFE3B5 : 0xFFF6E2)), at: at)
        case "bulb":
            _ = put(Self.ball(one.r ?? 0.03), OfficeLight.flat(night ? OfficeColor(0xFFF0C9) : OfficeColor(css: one.color ?? "")), at: at)
        case "neon": neon(one, night: night)
        case "flame": flame(at)
        case "panel":
            let sheet = OfficeLight.flat(.white)
            sheet.diffuse.contents = OfficeSketch.image(OfficePlanner.shared.art(one.art ?? "heron"), width: 180, height: 130, scale: 2)
            sheet.diffuse.mipFilter = .linear
            if night && one.art != "game" { sheet.multiply.contents = OfficeColor(0xA9B4C0).platformColor }
            let picture = put(SCNPlane(width: CGFloat(one.w ?? 0.9), height: CGFloat(one.h ?? 0.65)), sheet, at: at)
            picture.simdOrientation = simd_quatf(angle: one.rx ?? 0, axis: v3(1, 0, 0))
        case "tank": tank(one, clay: clay, night: night)
        default: break
        }
    }

    private func water(_ one: OfficeLive, clay: SCNMaterial, night: Bool) {
        let at = one.at, shape = OfficeShape()
        shape.cylinder(1, 1, 0.01, OfficeColor(night ? 0x2F6A86 : 0x6FBBD3), 0, 0, 0, sides: 48)
        let pond = shape.node(clay)
        pond.simdPosition = at - v3(0, 0.005, 0)
        pond.simdScale = v3(one.w ?? 1, 1, one.d ?? 1)
        pond.castsShadow = false
        node.addChildNode(pond)
        for i in 0..<3 {
            let ring = OfficeShape()
            ring.ring(0.97, 0.03, OfficeColor(0xFFFFFF), 0, 0, 0, scale: v3(1, 1, 0.02))
            let ripple = ring.node(OfficeLight.flat(OfficeColor(0xFFFFFF)))
            ripple.simdPosition = at + v3(-0.2, 0.007, -0.1)
            ripple.simdOrientation = simd_quatf(angle: -.pi / 2, axis: v3(1, 0, 0))
            ripple.castsShadow = false
            ripple.opacity = 0
            node.addChildNode(ripple)
            ticks.append { t, still, _ in
                if still { return }
                let k = (t / 4.5 + Float(i) / 3).truncatingRemainder(dividingBy: 1)
                ripple.simdScale = v3(0.08 + k * 0.72, 0.05 + k * 0.48, 1)
                ripple.opacity = CGFloat(0.5 * (1 - k))
            }
        }
    }

    private func hands(_ at: SIMD3<Float>) {
        var pins: [SCNNode] = []
        let sizes: [(Float, CGFloat)] = [(0.13, 0.022), (0.2, 0.014)]
        for (i, size) in sizes.enumerated() {
            let box = SCNBox(width: size.1, height: CGFloat(size.0), length: 0.008, chamferRadius: 0)
            box.materials = [OfficeLight.flat(.ink)]
            let hand = SCNNode(geometry: box), pin = SCNNode()
            hand.simdPosition = v3(0, size.0 / 2, 0)
            hand.castsShadow = false
            pin.simdPosition = at + v3(0, 0, Float(i) * 0.004)
            pin.addChildNode(hand)
            node.addChildNode(pin)
            pins.append(pin)
        }
        ticks.append { _, _, date in
            let time = Calendar.current.dateComponents([.hour, .minute], from: date)
            let minutes = Float(time.minute ?? 0) / 60, hours = (Float((time.hour ?? 0) % 12) + minutes) / 12
            pins[0].simdOrientation = simd_quatf(angle: -hours * 2 * .pi, axis: v3(0, 0, 1))
            pins[1].simdOrientation = simd_quatf(angle: -minutes * 2 * .pi, axis: v3(0, 0, 1))
        }
    }

    private func neon(_ one: OfficeLive, night: Bool) {
        let color = OfficeColor(css: one.color ?? ""), size = (one.w ?? 0.6) / 34
        // `tube` bends in the plane x = 0, so the heart is drawn there and turned to face the room.
        let path: [SIMD3<Float>] = (0...60).map { i in
            let a = Float(i) / 60 * 2 * .pi, s = sin(a)
            let up: Float = 13 * cos(a) - 5 * cos(2 * a) - 2 * cos(3 * a) - cos(4 * a)
            return v3(0, up * size, 16 * s * s * s * size)
        }
        func heart(_ paint: OfficeColor) -> SCNNode {
            let shape = OfficeShape()
            shape.tube(path, 0.022, paint)
            let made = shape.node(OfficeLight.flat(OfficeColor(0xFFFFFF)))
            made.simdPosition = one.at
            made.simdOrientation = simd_quatf(angle: .pi / 2, axis: v3(0, 1, 0))
            made.castsShadow = false
            node.addChildNode(made)
            return made
        }
        _ = heart(night ? OfficeColor(rgb: color.rgb * 0.65 + SIMD3<Float>(repeating: 0.35)) : color)
        if night {
            let halo = heart(color)
            halo.simdScale = v3(2.4, 1.05, 1.05)
            halo.opacity = 0.3
        }
    }

    private func flame(_ at: SIMD3<Float>) {
        let tongues: [(UInt32, Float, Float, Float)] = [(0xE8743B, 0.13, 0.42, 0), (0xF2A25C, 0.09, 0.3, 0.03), (0xFBE3A4, 0.05, 0.18, 0.06)]
        for (i, tongue) in tongues.enumerated() {
            let (paint, r, h, z) = tongue, x = at.x + Float(i - 1) * 0.03, n = Float(i)
            let made = put(Self.ball(1), OfficeLight.flat(OfficeColor(paint)), at: v3(x, at.y + h * 0.42, at.z + z))
            made.simdScale = v3(r, h / 2, r * 0.7)
            ticks.append { t, still, _ in
                if still { return }
                let slow: Float = sin(t * (7 + n * 2.3) + n) * 0.1, quick: Float = sin(t * 13.7 + n * 2) * 0.06
                let k = 1 + slow + quick
                made.simdScale = v3(r * (2 - k), h / 2 * k, r * 0.7)
                made.simdPosition = v3(x + sin(t * 5 + n) * 0.012, at.y + h * 0.42 * k, at.z + z)
            }
        }
    }

    private func tank(_ one: OfficeLive, clay: SCNMaterial, night: Bool) {
        let at = one.at, w = one.w ?? 1.2, glass = OfficeLight.flat(OfficeColor(night ? 0x5FB2CC : 0x9ED8EA))
        glass.transparency = 0.38
        glass.writesToDepthBuffer = false
        let box = put(SCNBox(width: CGFloat(w), height: CGFloat(one.h ?? 0.58), length: CGFloat(one.d ?? 0.42), chamferRadius: 0), glass, at: at)
        box.renderingOrder = 2
        let colors: [UInt32] = [0xE8743B, 0xF2E58C, 0xD66F94]
        for (i, color) in colors.enumerated() {
            let shape = OfficeShape(), n = Float(i)
            shape.ball(0.05, OfficeColor(color), 0, 0, 0, scale: v3(1.3, 0.8, 0.5), sides: 12, rows: 8)
            shape.cone(0.035, 0.06, OfficeColor(color), -0.08, 0, 0, rz: -.pi / 2)
            let fish = shape.node(clay), deep = at.y - 0.12 + n * 0.12, z = at.z + (n - 1) * 0.08
            fish.castsShadow = false
            fish.simdPosition = v3(at.x + (n - 1) * 0.3, deep, z)
            node.addChildNode(fish)
            ticks.append { t, still, _ in
                if still { return }
                let a = t * (0.35 + n * 0.09) + n * 2
                fish.simdPosition = v3(at.x + sin(a) * (w / 2 - 0.14), deep + sin(t * 0.8 + n) * 0.025, z)
                fish.simdOrientation = simd_quatf(angle: cos(a) > 0 ? 0 : .pi, axis: v3(0, 1, 0))
            }
        }
    }
}

/// Still pictures of furniture, for choosing it. Each one is drawn once and kept.
@MainActor
public enum OfficeThing {
    private static let kept: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 120
        return cache
    }()
    private static let device = MTLCreateSystemDefaultDevice()

    /// A square picture with a clear background, in the colours of `plan`. nil on a computer that can't draw in 3D.
    public static func image(_ kind: String, in plan: OfficePlan, pixels: Int) -> CGImage? {
        let key = "\(kind)|\(plan.wood)|\(plan.cloth)|\(plan.accent)|\(pixels)" as NSString
        if let known = kept.object(forKey: key) { return known }
        guard let device, let model = OfficePlanner.shared.model(kind, in: plan) else { return nil }
        let scene = SCNScene(), thing = OfficeFurniture(model, clay: OfficeLight.clay(night: false), night: false)
        thing.step(time: 1.3, still: false, date: Date())
        scene.rootNode.addChildNode(thing.node)
        let sun = SCNNode(), light = SCNLight()
        light.type = .directional
        light.color = OfficeColor(0xFFF3DF).platformColor
        light.intensity = CGFloat(1.75 / Float.pi * 1000)
        sun.light = light
        sun.simdPosition = v3(3, 6, 5)
        sun.simdLook(at: v3(0, 0, 0))
        scene.rootNode.addChildNode(sun)

        let (low, high) = thing.node.boundingBox
        let a = v3(Float(low.x), Float(low.y), Float(low.z)), b = v3(Float(high.x), Float(high.y), Float(high.z))
        let choice = OfficePlanner.shared.choices.kind(kind), middle = (a + b) / 2
        let (side, up): (Float, Float) = choice?.hangs == true ? (0.35, 0.12) : choice?.flat == true ? (0.4, 0.75) : (0.6, 0.4)
        let far = simd_length(b - a) / 2 / sin(11 * Float.pi / 180) * 0.92
        let camera = SCNNode(), lens = SCNCamera()
        lens.fieldOfView = 22
        lens.zNear = 0.1
        lens.zFar = 60
        camera.camera = lens
        camera.simdPosition = middle + v3(sin(side) * cos(up), sin(up), cos(side) * cos(up)) * far
        camera.simdLook(at: middle)
        scene.rootNode.addChildNode(camera)

        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        renderer.autoenablesDefaultLighting = false
        let drawn = renderer.snapshot(atTime: 0, with: CGSize(width: pixels, height: pixels), antialiasingMode: .multisampling4X)
        #if canImport(AppKit)
        let picture = drawn.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let picture = drawn.cgImage
        #endif
        if let picture { kept.setObject(picture, forKey: key) }
        return picture
    }
}

/// The flat drawings of `room.js`: the view from the window, and what hangs in frames.
public enum OfficeSketch {
    public static func image(_ strokes: [OfficeStroke], width: Int, height: Int, scale: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width * scale, height: height * scale, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Measured from the top left, like a page.
        c.translateBy(x: 0, y: CGFloat(height * scale))
        c.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        c.setLineCap(.round)
        c.setLineJoin(.round)
        func paint(_ one: OfficeStroke, _ i: Int = 0) -> CGColor { OfficeColor(css: i < one.colors.count ? one.colors[i] : "").platformColor.cgColor }
        func trace(_ one: OfficeStroke) {
            c.beginPath()
            for i in stride(from: 0, to: max(0, one.points.count - 1), by: 2) {
                let p = CGPoint(x: one.points[i], y: one.points[i + 1])
                if i == 0 { c.move(to: p) } else { c.addLine(to: p) }
            }
        }
        for one in strokes {
            c.setAlpha(1)
            switch one.kind {
            case "fade":
                if let fade = CGGradient(colorsSpace: space, colors: [paint(one), paint(one, 1)] as CFArray, locations: [0, 1]) {
                    c.drawLinearGradient(fade, start: .zero, end: CGPoint(x: 0, y: height), options: [])
                }
            case "disc" where one.numbers.count == 4:
                let n = one.numbers
                c.setAlpha(n[0])
                c.setFillColor(paint(one))
                c.fillEllipse(in: CGRect(x: n[1] - n[3], y: n[2] - n[3], width: n[3] * 2, height: n[3] * 2))
            case "poly":
                c.setAlpha(one.numbers.first ?? 1)
                c.setFillColor(paint(one))
                trace(one)
                c.fillPath()
            case "line":
                c.setStrokeColor(paint(one))
                c.setLineWidth(one.numbers.first ?? 1)
                trace(one)
                c.strokePath()
            default: break
            }
        }
        return c.makeImage()
    }
}
