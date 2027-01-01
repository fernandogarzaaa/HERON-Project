import XCTest
import CoreGraphics
import ImageIO
import Metal
import SceneKit
import UniformTypeIdentifiers
@testable import HeronAvatar

@MainActor
final class PlaceSceneryTests: XCTestCase {
    /// Eight colours as a place gives them: sky above and at the horizon, sun, far and near ridge, two for the ground, what grows in front.
    private static let colors = ["#7fb6e6", "#d9ecf7", "#fff4c9", "#8fb08a", "#6f9a66", "#5e93a8", "#3f7f96", "#4c7f4a"]
    private static let scenes = ["lake", "beach", "snow", "forest", "desert", "city", "garden", "space"]

    func testEveryPlaceIsBuiltOnTheMacToo() throws {
        for scene in Self.scenes {
            let built = try XCTUnwrap(PlaceScenery.build(scene, hour: "day", colors: Self.colors), scene)
            XCTAssertFalse(built.node.childNodes.isEmpty, scene)
            XCTAssertGreaterThan(built.sky.width, 0, scene)
        }
        XCTAssertNil(PlaceScenery.build("lake", hour: "day", colors: ["#ffffff"]), "a place needs all eight colours")
        XCTAssertNil(PlaceScenery.build("nowhere", hour: "day", colors: Self.colors))
    }

    func testACharacterStandsInAPlaceAndCanLeaveIt() {
        let stage = AvatarStage(look: AgentLook(), mood: .idle, framing: .call, light: true)
        let nodes = stage.scene.rootNode.childNodes.count
        let lake = AvatarScenery(scene: "lake", hour: "day", colors: Self.colors)
        XCTAssertTrue(stage.surround(lake))
        XCTAssertFalse(stage.surround(lake), "the same place is not built twice")
        XCTAssertEqual(stage.scene.rootNode.childNodes.count, nodes + 1)
        XCTAssertGreaterThan(stage.scene.fogEndDistance, 0)
        XCTAssertEqual(stage.camera.camera?.wantsDepthOfField, true)
        XCTAssertTrue(stage.surround(nil))
        XCTAssertEqual(stage.scene.rootNode.childNodes.count, nodes)
        XCTAssertEqual(stage.scene.fogEndDistance, 0)
        XCTAssertEqual(stage.camera.camera?.wantsDepthOfField, false)
        XCTAssertTrue(stage.surround(AvatarScenery(scene: "nowhere", hour: "day", colors: Self.colors)), "an unknown place is nothing around")
        XCTAssertEqual(stage.scene.rootNode.childNodes.count, nodes)
    }

    // MARK: Pictures for a reviewer, when `HERON_PROOF_DIR` names a folder

    func test_renderACallInEveryPlace() throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no graphics chip to draw with") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.autoenablesDefaultLighting = false
        let size = CGSize(width: 1280, height: 800)
        // The same call with the lens wide open, to see how soft the place can get.
        AvatarStage.placeStop = 0.2
        defer { AvatarStage.placeStop = 0.45 }
        for pass in ["soft", ""] {
        if pass.isEmpty { AvatarStage.placeStop = 0.45 }
        for scene in (pass.isEmpty ? Self.scenes : ["lake"]) {
            for hour in scene == "lake" && pass.isEmpty ? ["dawn", "day", "dusk", "night"] : ["day"] {
                let stage = AvatarStage(look: AgentLook(), mood: .speaking, framing: .call, light: false, now: true)
                stage.surround(AvatarScenery(scene: scene, hour: hour, colors: Self.colors))
                stage.fit(size)
                stage.step(1, still: true)
                renderer.scene = stage.scene
                renderer.pointOfView = stage.camera
                let drawn = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
                let picture = try XCTUnwrap(drawn.cgImage(forProposedRect: nil, context: nil, hints: nil))
                let url = dir.appendingPathComponent("call-\(scene)-\(hour)\(pass).png") as CFURL
                let file = try XCTUnwrap(CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(file, picture, nil)
                XCTAssertTrue(CGImageDestinationFinalize(file))
            }
        }
        }
    }
}
