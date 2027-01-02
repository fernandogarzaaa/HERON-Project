#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import Metal
import SceneKit
import simd
import HeronAvatar
import HeronPlaces

/// The room as its owner arranged it: a dolls' house with two walls, open towards the viewer. `OfficePlanner` says what stands
/// where, and here it is drawn.
@MainActor
public final class OfficeRoom {
    struct Desk {
        var spot: OfficeSpot
        /// Where the light of the screen is, and which way the desk faces.
        var screen: SIMD3<Float>
        var turn: Float
        var item: SIMD3<Float>
    }

    static let desksInARow = 4
    /// The way towards the sun or moon that shines in through the windows: behind the back wall, 35 degrees to the left
    /// of straight out, 40 degrees up.
    static let windowSun = v3(-0.439, 0.643, -0.628)
    /// The middle and width of each window in the back wall, as `WINDOWS` in `room.js`.
    static let windows: [(middle: Float, width: Float)] = [(-2.7, 5.0), (2.05, 1.6)]
    /// Soft shadows and the ground under the room, which no click should find.
    static let shadeCategory = 1 << 6

    let node = SCNNode()
    let night: Bool
    public let bounds: OfficeBuilt.Bounds
    public let standing: [OfficeBuilt.Standing]
    let desks: [Desk]
    let seats: [OfficeSpot]
    let rests: [OfficeSpot]
    let waits: [OfficeSpot]
    /// Two facing spots for a chat: "coffee", "pond" and "lounge". A place whose furniture is gone is missing.
    let chats: [String: [OfficeSpot]]
    let paths: OfficePaths

    private let mat: SCNNode
    private let board = SCNNode()
    private var furniture: [String: OfficeFurniture] = [:]
    private let shell: OfficeFurniture
    private var shown: OfficeNow.Board??

    /// Called when the view from the windows has come. It is photographed away from the main thread, so the room opens at once.
    var onView: (() -> Void)?

    /// `outside` is the place seen through the windows (`OfficeOutside.place`). `now` has it there at once, for a still picture.
    init(_ built: OfficeBuilt, night: Bool, outside: String = "lake", now: Bool = true) {
        self.night = night
        bounds = built.bounds
        standing = built.standing
        desks = built.desks.map { d in
            Desk(spot: OfficeSpot(d), screen: v3(d.lid[0], d.lid[1], d.lid[2]), turn: d.turn, item: v3(d.item[0], d.item[1], d.item[2]))
        }
        seats = built.seats.map { OfficeSpot($0) }
        rests = built.idle.map { OfficeSpot($0) }
        waits = built.waits.map { OfficeSpot($0) }
        chats = built.chats.mapValues { pair in pair.map { OfficeSpot($0) } }
        paths = OfficePaths(built.grid)

        mat = OfficeRoom.disc(inner: 1.42, outer: 1.62, .gold)
        let clay = OfficeLight.clay(night: night, lamps: night ? OfficeFurniture.lamps(built) : [], room: true,
                                    corner: SIMD2<Float>(built.bounds.x0, built.bounds.z0), boards: OfficeFurniture.boards(built))
        var code = clay.shaderModifiers ?? [:]
        code[.fragment] = (code[.fragment] ?? "") + Self.windowLight(night: night, bounds: built.bounds)
        clay.shaderModifiers = code
        shell = OfficeFurniture(built.shell, clay: clay, night: night)
        node.addChildNode(shell.node)
        for piece in built.pieces {
            // A modelled body where there is one; otherwise the plain shapes. What moves is the same either way.
            let made = OfficeFurniture(piece, clay: clay, night: night, body: OfficeModels.node(for: piece, night: night))
            node.addChildNode(made.node)
            furniture[piece.id] = made
            if piece.wall == nil, !["rug", "carpet", "stripes", "mat", "pond"].contains(piece.kind) {
                Self.addShade(under: made.node, scale: piece.scale)
            }
        }
        mat.simdPosition = v3(built.mat.x, 0.045, built.mat.z)
        mat.opacity = 0
        node.addChildNode(mat)
        addWindow(built, outside: outside, now: now)
        addBoard(built.board)
        addGround()
    }

    /// A flat ring on the floor.
    static func disc(inner: CGFloat, outer: CGFloat, _ color: OfficeColor) -> SCNNode {
        let geometry = SCNShape(path: OfficePlatform.ring(inner: inner, outer: outer), extrusionDepth: 0)
        geometry.materials = [OfficeLight.flat(color)]
        let node = SCNNode(geometry: geometry)
        node.simdOrientation = simd_quatf(angle: -.pi / 2, axis: v3(1, 0, 0))
        node.castsShadow = false
        return node
    }

    /// The windows are real openings in the back wall. Behind them hangs a picture taken of the 3D place, and not the place
    /// itself: the camera looks down, so real ground behind the wall would fill each window and hide its sky, and the
    /// place would spill out around the little room.
    private func addWindow(_ built: OfficeBuilt, outside: String, now: Bool) {
        let view = OfficeLight.flat(.white)
        if let seen = now ? OfficeOutside.picture(outside, night: night) : OfficeOutside.known(outside, night: night) {
            view.diffuse.contents = seen
        } else {
            if !now {
                let night = self.night
                Task { [weak self] in
                    // A room that is gone before its turn comes needs no view.
                    guard self != nil, let seen = await OfficeOutside.take(outside, night: night) else { return }
                    view.diffuse.contents = seen
                    self?.onView?()
                }
            }
            // Until it has come, and without a graphics chip to take it, the flat drawing of the view.
            view.diffuse.contents = OfficeSketch.image(built.view, width: 512, height: 128, scale: 2)
        }
        view.diffuse.mipFilter = .linear
        // The places are as clear by moonlight as by day. Through a window at night they are dim and blue.
        if night { view.multiply.contents = OfficeColor(0x5A6C99).platformColor }
        addSheet(built.sky, view, to: SCNNode())
        // Glass in the openings: it adds a faint slanted reflection and takes nothing from the view.
        let glass = OfficeLight.flat(.white)
        glass.diffuse.contents = Self.reflection(strength: night ? 0.05 : 0.11)
        glass.blendMode = .add
        glass.writesToDepthBuffer = false
        let pane = SCNNode()
        addSheet(built.sky, glass, to: pane)
        pane.simdPosition.z = bounds.z0 - 0.07
        pane.renderingOrder = 1
    }

    /// Sunlight, or moonlight, through the windows, in the shape of their panes. It is worked out in the room's own
    /// surface: from each point, does the way to the sun leave through a pane? So it lies across floor, rugs and desk
    /// tops alike, and its edges stay sharp, which a shadow picture of the whole room does not manage.
    private static func windowLight(night: Bool, bounds: OfficeBuilt.Bounds) -> String {
        let way = windowSun
        // Over the sill, and under the rail at the top of the window.
        let sill: Float = 1.06, top = bounds.h - 0.45
        let glow = night ? v3(0.11, 0.16, 0.27) : v3(0.68, 0.58, 0.42)
        var panes = ""
        for window in windows {
            let count = max(1, (window.width / 1.35).rounded()), each = window.width / count
            for i in 0..<Int(count) {
                // The posts between the panes are 6 cm wide.
                let left = window.middle - window.width / 2 + each * Float(i) + 0.03, right = left + each - 0.06
                panes += """

                officePane = max(officePane, smoothstep(\(left) - officeEdge, \(left) + officeEdge, officeHit.x) * (1.0 - smoothstep(\(right) - officeEdge, \(right) + officeEdge, officeHit.x)));
                """
            }
        }
        return """

        float3 officeLitAt = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 officeLitOut = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        float3 officeWindowSun = float3(\(way.x), \(way.y), \(way.z));
        float officeReachBack = (officeLitAt.z - (\(bounds.z0))) / (\(-way.z));
        float2 officeHit = officeLitAt.xy + officeWindowSun.xy * officeReachBack;
        float officeEdge = 0.015 + 0.02 * max(officeReachBack, 0.0);
        float officePane = 0.0;\(panes)
        officePane *= smoothstep(\(sill) - officeEdge, \(sill) + officeEdge, officeHit.y) * (1.0 - smoothstep(\(top) - officeEdge, \(top) + officeEdge, officeHit.y)) * step(0.0, officeReachBack);
        _output.color.rgb += _surface.diffuse.rgb * float3(\(glow.x), \(glow.y), \(glow.z)) * saturate(dot(officeLitOut, officeWindowSun)) * officePane * _output.color.a;
        """
    }

    /// The room stands on something: the soft shadow where the floor slab touches, and nothing else, so the page keeps
    /// its own colour. The sun's shadow of the whole room is not drawn there: it looked like a fault.
    private func addGround() {
        let middle = v3((bounds.x0 + bounds.x1) / 2, 0, (bounds.z0 + bounds.z1) / 2)
        // The slab is a quarter metre wider than the floor on every side. The shadow reaches half a metre beyond it.
        let slab = SIMD2<Float>(bounds.x1 - bounds.x0 + 0.5, bounds.z1 - bounds.z0 + 0.5) / 2, half = slab + SIMD2<Float>(repeating: 0.5)
        let picture = Self.soft(half: half, inner: slab - SIMD2<Float>(repeating: 0.15), fall: 0.65, strength: night ? 0.35 : 0.22)
        let ground = Self.lying(half.x * 2, half.y * 2, Self.shade(picture))
        ground.name = "ground"
        // A little to the viewer's left, away from the sun.
        ground.simdPosition = middle + v3(-0.15, -0.37, 0.08)
        ground.renderingOrder = -1
        node.addChildNode(ground)
    }

    /// A soft dark patch where a piece stands, which the sun can't give inside the shade of the walls.
    private static func addShade(under piece: SCNNode, scale: Float) {
        guard let body = piece.childNodes.first, scale > 0 else { return }
        let low: SIMD3<Float>, high: SIMD3<Float>
        if let shape = body.geometry {
            let (a, b) = shape.boundingBox
            (low, high) = (v3(Float(a.x), Float(a.y), Float(a.z)), v3(Float(b.x), Float(b.y), Float(b.z)))
        } else if body.name?.hasPrefix("model.") == true, let around = OfficeModels.bounds(of: body) {
            (low, high) = around
        } else {
            return
        }
        let wide = high.x - low.x, deep = high.z - low.z
        guard high.y - low.y > 0.15, wide > 0, deep > 0, wide < 4, deep < 4 else { return }
        let half = SIMD2<Float>(wide, deep) / 2 + SIMD2<Float>(repeating: 0.14)
        let patch = lying(half.x * 2, half.y * 2, shade(soft(half: half, inner: half - SIMD2<Float>(repeating: 0.3), fall: 0.3, strength: 0.26)))
        patch.simdPosition = v3((low.x + high.x) / 2, 0.047 / scale, (low.z + high.z) / 2)
        piece.addChildNode(patch)
    }

    /// A flat sheet on the floor that casts no shadow.
    private static func lying(_ width: Float, _ depth: Float, _ material: SCNMaterial) -> SCNNode {
        let plane = SCNPlane(width: CGFloat(width), height: CGFloat(depth))
        plane.materials = [material]
        let node = SCNNode(geometry: plane)
        node.simdOrientation = simd_quatf(angle: -.pi / 2, axis: v3(1, 0, 0))
        node.castsShadow = false
        node.categoryBitMask = shadeCategory
        return node
    }

    private static func shade(_ picture: CGImage?) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = picture
        material.writesToDepthBuffer = false
        return material
    }

    /// Black that is strongest inside a rounded rectangle of half size `inner` and gone `fall` metres outside it, on a
    /// sheet of half size `half`.
    private static func soft(half: SIMD2<Float>, inner: SIMD2<Float>, fall: Float, strength: Float) -> CGImage? {
        image(width: 128, height: 128) { u, v in
            let at = SIMD2<Float>(abs(u * 2 - 1), abs(v * 2 - 1)) * half
            let out = simd_length(simd_max(at - inner, SIMD2<Float>(repeating: 0)))
            let t = max(0, 1 - out / fall)
            return SIMD4<Float>(0, 0, 0, strength * t * t * (3 - 2 * t))
        }
    }

    /// Two slanted streaks of light on black, to be added onto what is behind.
    private static func reflection(strength: Float) -> CGImage? {
        image(width: 512, height: 128) { u, v in
            // Measured in window heights along a slant.
            let along = (u * 9.4 + v * 1.9 * 0.7) / 1.9
            let turn = along - (along / 1.7).rounded(.down) * 1.7
            let streak = max(0, 1 - abs(turn - 0.5) / 0.22) + max(0, 1 - abs(turn - 0.9) / 0.07) * 0.6
            let light = strength * min(1, streak) * (1 - v * 0.5)
            return SIMD4<Float>(light, light, light, 1)
        }
    }

    /// A picture from a colour at each point, from 0 to 1 across and down. The colour's parts are already multiplied by how solid it is.
    private static func image(width: Int, height: Int, _ color: (Float, Float) -> SIMD4<Float>) -> CGImage? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = color((Float(x) + 0.5) / Float(width), (Float(y) + 0.5) / Float(height))
                for i in 0..<4 { bytes.append(UInt8(max(0, min(255, (c[i] * 255).rounded())))) }
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private func addBoard(_ place: OfficeBuilt.Sheet) {
        let sheet = OfficeLight.flat(.white)
        sheet.diffuse.mipFilter = .linear
        sheet.diffuse.maxAnisotropy = 8
        if night { sheet.multiply.contents = OfficeColor(0xC9D2DC).platformColor }
        addSheet(place, sheet, to: board)
    }

    private func addSheet(_ place: OfficeBuilt.Sheet, _ material: SCNMaterial, to sheet: SCNNode) {
        let plane = SCNPlane(width: CGFloat(place.w), height: CGFloat(place.h))
        plane.materials = [material]
        sheet.geometry = plane
        sheet.simdPosition = v3(place.x, place.y, place.z)
        sheet.castsShadow = false
        node.addChildNode(sheet)
    }

    /// The team's own task list goes on the board.
    func show(_ next: OfficeNow.Board?) {
        if let shown, shown == next { return }
        shown = .some(next)
        board.geometry?.firstMaterial?.diffuse.contents = OfficePictures.board(next)
    }

    /// Shows a piece where it is being dragged to. nil puts it back.
    func hold(_ id: String, at place: SIMD3<Float>?, wall: String?) {
        guard let piece = furniture[id]?.node, let home = standing.first(where: { $0.id == id }) else { return }
        let wall = place == nil ? home.wall : wall
        piece.simdPosition = place ?? v3(Float(home.x), Float(home.y ?? 0), Float(home.z))
        if let wall { piece.simdOrientation = simd_quatf(angle: wall == "left" ? .pi / 2 : 0, axis: v3(0, 1, 0)) }
    }

    func step(time t: Float, waiting: Bool, still: Bool, date: Date) {
        mat.opacity = waiting ? CGFloat(still ? 0.8 : 0.62 + sin(t * 3) * 0.25) : 0
        shell.step(time: t, still: still, date: date)
        for piece in furniture.values { piece.step(time: t, still: still, date: date) }
    }
}

/// What is outside the windows: one of the app's 3D places, photographed once and kept.
@MainActor
enum OfficeOutside {
    private static var taken: [String: OfficePlatform.Picture] = [:]
    /// Pictures being taken right now, so that rooms opened one after another share one instead of each building the place.
    private(set) static var underway: [String: Task<OfficePlatform.Picture?, Never>] = [:]

    /// For a test that takes the first one.
    static func forget() { taken = [:] }

    /// The place that shows what the owner chose to see. Hills are the lake's, or the garden's in the garden room.
    static func place(style: String, view: String) -> String {
        switch view {
        case "sea": "beach"
        case "city", "forest", "snow", "space": view
        default: style == "garden" ? "garden" : "lake"
        }
    }

    /// The place as seen from a window, by day or at night. nil when there is no graphics chip or no such place.
    static func picture(_ place: String, night: Bool) -> OfficePlatform.Picture? {
        if let known = known(place, night: night) { return known }
        let hour = night ? "night" : "day"
        guard let colors = colors(place, hour), let built = PlaceScenery.build(place, hour: hour, colors: colors),
              let shoot = assemble(built, light: PlaceScenery.light(place, hour: hour, colors: colors)) else { return nil }
        let picture = shoot.take()
        taken[place + " " + hour] = picture
        return picture
    }

    /// The same without holding up the page: the place is built and photographed away from the main thread.
    static func take(_ place: String, night: Bool) async -> OfficePlatform.Picture? {
        if let known = known(place, night: night) { return known }
        let hour = night ? "night" : "day", key = place + " " + hour
        if let job = underway[key] { return await job.value }
        let job = Task { await shot(place, hour) }
        underway[key] = job
        let picture = await job.value
        underway[key] = nil
        if let picture { taken[key] = picture }
        return picture
    }

    private static func shot(_ place: String, _ hour: String) async -> OfficePlatform.Picture? {
        guard let colors = colors(place, hour), let made = await PlaceScenery.made(place, hour: hour, colors: colors),
              let shoot = assemble(made.built, light: made.light) else { return nil }
        // Hand the finished scene over before another thread reads it.
        SCNTransaction.flush()
        return await Task.detached(priority: .userInitiated) { shoot.take() }.value
    }

    /// The picture, if it has been taken already.
    static func known(_ place: String, night: Bool) -> OfficePlatform.Picture? { taken[place + " " + (night ? "night" : "day")] }

    private static func colors(_ place: String, _ hour: String) -> [String]? {
        let all = PlaceBook.shared.scenes[place]?.colors
        return all?[hour] ?? all?["day"]
    }

    /// A scene ready to be photographed. `@unchecked`: it is handed to one background task and not touched again.
    private struct Shoot: @unchecked Sendable {
        let renderer: SCNRenderer

        /// The shape of the sheet behind the windows, 9.4 by 1.9 metres.
        func take() -> OfficePlatform.Picture {
            renderer.snapshot(atTime: 0, with: CGSize(width: 1504, height: 304), antialiasingMode: .multisampling4X)
        }
    }

    private static func assemble(_ built: PlaceScenery.Built, light: PlaceScenery.Light?) -> Shoot? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let scene = SCNScene()
        built.node.simdPosition.y = -PlaceScenery.waterLevel
        scene.rootNode.addChildNode(built.node)
        scene.background.contents = built.sky
        scene.fogColor = built.air
        scene.fogStartDistance = built.airFrom
        scene.fogEndDistance = built.airTo
        scene.fogDensityExponent = 1.4
        AvatarCharacter.light(scene, place: light)
        let sun = SCNNode(), lamp = SCNLight()
        lamp.type = .directional
        if let light {
            lamp.color = light.sun
            lamp.intensity = light.sunStrength
        }
        sun.light = lamp
        // From the left, as in the room, and enough in front to light what faces the window.
        sun.simdPosition = v3(-5, 7, 4)
        sun.simdLook(at: v3(0, 0, 0))
        scene.rootNode.addChildNode(sun)
        let lens = SCNCamera()
        lens.projectionDirection = .horizontal
        lens.fieldOfView = 74
        lens.zNear = 0.5
        lens.zFar = 6000
        let eye = SCNNode()
        eye.camera = lens
        // Standing height, looking a little up: the far shore low in the window and the sky above it.
        eye.simdPosition = v3(0, 1.8, 6)
        eye.simdEulerAngles = SIMD3<Float>(3 * Float.pi / 180, 0, 0)
        scene.rootNode.addChildNode(eye)
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = eye
        return Shoot(renderer: renderer)
    }
}

/// The team's board, drawn when it changes.
enum OfficePictures {
    private static func draw(_ width: Int, _ height: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Measured from the top left, like a page.
        c.translateBy(x: 0, y: CGFloat(height))
        c.scaleBy(x: 1, y: -1)
        OfficePlatform.writing(in: c) { body(c) }
        return c.makeImage()
    }

    static func board(_ board: OfficeNow.Board?) -> CGImage? {
        let ink = OfficeColor(0x26323D).platformColor, quiet = OfficeColor(0x6A7885).platformColor, green = OfficeColor(0x3FA277).platformColor
        func text(_ s: String, _ size: CGFloat, _ color: PlatformColor, bold: Bool = false, in box: CGRect, _ align: NSTextAlignment = .left) {
            let style = NSMutableParagraphStyle()
            style.alignment = align
            style.lineBreakMode = .byTruncatingTail
            let font = OfficePlatform.Font.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
                .draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }
        return draw(1024, 536) { c in
            c.setFillColor(OfficeColor(0xFBFAF6).platformColor.cgColor)
            c.fill(CGRect(x: 0, y: 0, width: 1024, height: 536))
            guard let board, !board.tasks.isEmpty else {
                text(board == nil ? "No team at work" : "Planning…", 52, ink, bold: true, in: CGRect(x: 60, y: 205, width: 904, height: 66), .center)
                text(board?.title ?? "Start one from the Agents page", 34, quiet, in: CGRect(x: 60, y: 284, width: 904, height: 46), .center)
                return
            }
            let done = board.tasks.filter { $0.state == "done" }, live = board.tasks.filter { $0.state != "done" && $0.state != "dropped" }
            text(board.title.isEmpty ? "Team" : board.title, 44, ink, bold: true, in: CGRect(x: 48, y: 34, width: 740, height: 56))
            text("\(done.count) of \(board.tasks.count)", 38, quiet, in: CGRect(x: 796, y: 38, width: 180, height: 50), .right)
            let rows = (done.suffix(max(1, 6 - live.count)) + live).prefix(6)
            for (i, task) in rows.enumerated() {
                let y = 142 + CGFloat(i) * 66, ok = task.state == "done"
                c.addPath(CGPath(roundedRect: CGRect(x: 50, y: y - 18, width: 36, height: 36), cornerWidth: 8, cornerHeight: 8, transform: nil))
                c.setLineWidth(5)
                if ok {
                    c.setFillColor(green.cgColor)
                    c.fillPath()
                    c.addLines(between: [CGPoint(x: 58, y: y), CGPoint(x: 66, y: y + 8), CGPoint(x: 79, y: y - 8)])
                    c.setStrokeColor(PlatformColor.white.cgColor)
                } else {
                    c.setStrokeColor(OfficeColor(0x93A1AD).platformColor.cgColor)
                }
                c.strokePath()
                text(task.title, 36, ok ? OfficeColor(0x8996A1).platformColor : ink, in: CGRect(x: 110, y: y - 23, width: 620, height: 48))
                text(task.state == "review" ? "in review" : task.owner, 30, quiet, in: CGRect(x: 744, y: y - 19, width: 232, height: 40), .right)
            }
        }
    }
}
