#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import HeronPlaces
import HeronVisit
import ImageIO
import Metal
import RealityKit
import SceneKit
import simd
import UniformTypeIdentifiers
import XCTest

final class OfficeLookTests: XCTestCase {
    @MainActor
    func testTheWindowShowsARealPlaceAndSunLiesOnTheFloorByDayOnly() throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "no graphics device")
        let day = RealityOffice.room(style: "lakeside", night: false)
        XCTAssertNotNil(day.findEntity(named: "window-vista"))
        XCTAssertNil(day.findEntity(named: "window-landscape"), "the cut-out hills are gone")
        XCTAssertNotNil(day.findEntity(named: "window-patch"))
        XCTAssertNil(RealityOffice.room(style: "lakeside", night: true).findEntity(named: "window-patch"))
    }

    @MainActor
    func testEveryStyleFurnishesItsFeatureFromTheSharedModels() {
        let features: Set<String> = ["fireplace", "arcade", "surfboard", "globe", "flowers", "coffee"]
        func named(_ entity: Entity) -> [String] { [entity.name] + entity.children.flatMap { named($0) } }
        for style in VisitCatalog.officeOrder {
            let room = RealityOffice.room(style: style, night: false)
            XCTAssertTrue(named(room).contains { $0.hasPrefix("model.") && features.contains(String($0.dropFirst(6))) }, style)
        }
    }

    // MARK: Pictures for a reviewer, when `HERON_PROOF_DIR` names a folder

    private func folder() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor
    private func draw(_ node: SCNNode, from eye: SIMD3<Float>, to aim: SIMD3<Float>, into file: URL) throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let scene = SCNScene()
        scene.background.contents = OfficeColor(0xC5DCE8).platformColor
        scene.rootNode.addChildNode(node)
        AvatarCharacter.light(scene)
        for (kind, strength, from) in [(SCNLight.LightType.directional, CGFloat(900), SIMD3<Float>(5, 8, 11)),
                                       (.ambient, 350, SIMD3<Float>(0, 5, 0))] {
            let lamp = SCNNode(), light = SCNLight()
            light.type = kind
            light.intensity = strength
            light.castsShadow = kind == .directional
            lamp.light = light
            lamp.simdPosition = from
            lamp.simdLook(at: SIMD3<Float>(0, 0, 0))
            scene.rootNode.addChildNode(lamp)
        }
        let lens = SCNCamera(), camera = SCNNode()
        lens.fieldOfView = 36
        camera.camera = lens
        camera.simdPosition = eye
        camera.simdLook(at: aim)
        scene.rootNode.addChildNode(camera)
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        let drawn = renderer.snapshot(atTime: 0, with: CGSize(width: 1000, height: 750), antialiasingMode: .multisampling4X)
        #if canImport(AppKit)
        let picture = try XCTUnwrap(drawn.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #else
        let picture = try XCTUnwrap(drawn.cgImage)
        #endif
        let target = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, picture, nil)
        XCTAssertTrue(CGImageDestinationFinalize(target))
    }

    /// Each scene's three homes side by side, flat (before) and built (after).
    @MainActor
    func testProofPicturesOfTheHomes() throws {
        let out = try folder()
        for scene in PlaceBook.sceneOrder {
            let names = try XCTUnwrap(PlaceBook.shared.scenes[scene]?.homes)
            for built in [false, true] {
                let row = SCNNode()
                for (i, name) in names.enumerated() {
                    let shapes = try XCTUnwrap(PlaceBook.shared.homes[name])
                    let home: SCNNode
                    if built {
                        home = OfficeModels.home(shapes.map { one in
                            let kind: OfficeModels.HomeSolid.Kind = switch one.kind {
                            case .box: .box
                            case .cyl: .cylinder
                            case .ball: .ball
                            case .cone: .cone
                            }
                            return OfficeModels.HomeSolid(kind: kind, color: one.color, at: one.at, size: one.size, turn: one.turn)
                        }, night: false)
                    } else {
                        let s = OfficeShape()
                        for one in shapes {
                            let color = OfficeColor(one.color), at = one.at, size = one.size, turn = one.turn
                            switch one.kind {
                            case .box: s.box(size[0], size[1], size[2], color, at.x, at.y, at.z, size[3], rx: turn.x, ry: turn.y, rz: turn.z)
                            case .cyl: s.cylinder(size[0], size[1], size[2], color, at.x, at.y, at.z, rx: turn.x, ry: turn.y, rz: turn.z)
                            case .ball: s.ball(1, color, at.x, at.y, at.z, scale: SIMD3(size[0], size[1], size[2]), rx: turn.x, ry: turn.y, rz: turn.z)
                            case .cone: s.cone(size[0], size[1], color, at.x, at.y, at.z, rx: turn.x, ry: turn.y, rz: turn.z)
                            }
                        }
                        home = s.node(OfficeLight.clay(night: false))
                    }
                    home.simdPosition = SIMD3(Float(i - 1) * 2.5, 0, 0)
                    row.addChildNode(home)
                }
                let file = out.appendingPathComponent("\(scene)-homes-\(built ? "after" : "before").png")
                try draw(row, from: SIMD3(0, 3.4, 9), to: SIMD3(0, 0.35, 0), into: file)
            }
        }
        let sail = OfficeModels.paper()
        sail.diffuse.contents = OfficeColor(0xE39A7C).platformColor
        try draw(OfficeModels.paperBoat(paper: OfficeModels.paper(), sail: sail), from: SIMD3(0.5, 0.55, 1.1), to: SIMD3(0, 0.14, 0),
                 into: out.appendingPathComponent("lake-boat-after.png"))
    }
}
#endif
