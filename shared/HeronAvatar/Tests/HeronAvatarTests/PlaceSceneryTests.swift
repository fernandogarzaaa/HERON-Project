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

    @MainActor
    func testAPlaceIsBuiltWhileTheMainThreadGoesOn() async throws {
        let stage = AvatarStage(look: AgentLook(), mood: .idle, framing: .call, light: true)
        let nodes = stage.scene.rootNode.childNodes.count
        let arrived = expectation(description: "the place has come")
        stage.onReady = { if !stage.awaitsPlace, stage.scene.rootNode.childNodes.count == nodes + 1 { arrived.fulfill() } }
        arrived.assertForOverFulfill = false
        XCTAssertTrue(stage.surround(AvatarScenery(scene: "lake", hour: "dusk", colors: Self.colors), soon: true))
        XCTAssertTrue(stage.awaitsPlace, "it returned before the place was built")
        XCTAssertEqual(stage.scene.rootNode.childNodes.count, nodes)
        await fulfillment(of: [arrived], timeout: 60)
        let now = AvatarStage(look: AgentLook(), mood: .idle, framing: .call, light: true)
        now.surround(AvatarScenery(scene: "lake", hour: "dusk", colors: Self.colors))
        XCTAssertEqual(stage.scene.fogEndDistance, now.scene.fogEndDistance)
        func pieces(_ stage: AvatarStage) -> Int {
            var count = 0
            stage.scene.rootNode.enumerateHierarchy { node, _ in if node.geometry != nil { count += 1 } }
            return count
        }
        XCTAssertEqual(pieces(stage), pieces(now), "both ways make the same place")
    }

    @MainActor
    func testAPlaceNoLongerWantedNeverArrives() async throws {
        let stage = AvatarStage(look: AgentLook(), mood: .idle, framing: .call, light: true)
        let nodes = stage.scene.rootNode.childNodes.count
        stage.surround(AvatarScenery(scene: "lake", hour: "day", colors: Self.colors), soon: true)
        stage.surround(nil)
        XCTAssertFalse(stage.awaitsPlace)
        _ = await PlaceScenery.made("lake", hour: "day", colors: Self.colors)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(stage.scene.rootNode.childNodes.count, nodes)
    }

    func testEveryPlaceLightsWhoStandsInItByItsHour() throws {
        for scene in Self.scenes {
            var rims: [String: CGFloat] = [:]
            for hour in ["dawn", "day", "dusk", "night"] {
                let light = try XCTUnwrap(PlaceScenery.light(scene, hour: hour, colors: Self.colors), "\(scene) \(hour)")
                XCTAssertEqual(light.environment.count, 6, "\(scene) \(hour)")
                XCTAssertGreaterThan(light.environmentStrength, 0)
                XCTAssertGreaterThan(light.sunStrength, 0)
                rims[hour] = light.rimStrength
            }
            XCTAssertLessThan(try XCTUnwrap(rims["night"]), try XCTUnwrap(rims["day"]), scene)
            if scene == "space" { XCTAssertLessThan(try XCTUnwrap(rims["day"]), 30, "no sky, so almost no edge") }
        }
        XCTAssertNil(PlaceScenery.light("lake", hour: "day", colors: ["#ffffff"]))
        XCTAssertNil(PlaceScenery.light("nowhere", hour: "day", colors: Self.colors))
        PlaceScenery.matchesPlace = false
        defer { PlaceScenery.matchesPlace = true }
        XCTAssertNil(PlaceScenery.light("lake", hour: "day", colors: Self.colors))
    }

    func testLeavingAPlaceBringsTheStudioLightBack() {
        let stage = AvatarStage(look: AgentLook(), mood: .idle, framing: .call, light: true)
        func lamps() -> [String] {
            stage.scene.rootNode.childNodes.compactMap(\.light).map { "\($0.color) \($0.intensity)" }
        }
        let before = lamps(), shine = stage.scene.lightingEnvironment.intensity
        stage.surround(AvatarScenery(scene: "snow", hour: "night", colors: Self.colors))
        XCTAssertNotEqual(lamps(), before)
        XCTAssertLessThan(stage.scene.lightingEnvironment.intensity, shine)
        // From one place straight to another, and then out: what comes back is the studio's, not the first place's.
        stage.surround(AvatarScenery(scene: "desert", hour: "dusk", colors: Self.colors))
        stage.surround(nil)
        XCTAssertEqual(lamps(), before)
        XCTAssertEqual(stage.scene.lightingEnvironment.intensity, shine, accuracy: 0.001)
    }

    // MARK: Pictures for a reviewer, when `HERON_PROOF_DIR` names a folder

    /// Every character close up in every place, by day and at night, in the place's light and in the studio's as it was.
    func test_renderEveryCharacterInEveryPlacesLight() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no graphics chip to draw with") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.autoenablesDefaultLighting = false

        // Each character in the colours it was sculpted in.
        let looks: [AgentLook] = AgentLook.bodies.map { body in
            var look = AgentLook()
            (look.body, look.wear) = (body, body == "heron" ? "scarf" : "none")
            if let traits = CompanionBody(rawValue: body)?.traits {
                look.color = AgentLook.colors.first { OfficeColor.named($0) == traits.natural[.coat] } ?? "clay"
                look.outfit = AgentLook.colors.first { OfficeColor.named($0) == traits.natural[.outfit] } ?? "cream"
            } else if body == "bear" { (look.color, look.outfit) = ("clay", "cream") }
            return look
        }
        // Building each once keeps its shapes, so one stage can change from one to the next.
        for look in looks { _ = AvatarStage(look: look, mood: .idle, framing: .call, light: false, now: true) }

        let tile = CGSize(width: 300, height: 380), across = 6, down = (looks.count + across - 1) / across
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        for scene in Self.scenes {
            for hour in ["day", "night"] {
                let colors = Self.colorsAt(hour)
                let stage = AvatarStage(look: looks[0], mood: .idle, framing: .call, light: false, now: true)
                stage.surround(AvatarScenery(scene: scene, hour: hour, colors: colors))
                stage.fit(tile)
                let sheets = try ["before", "after"].map { _ in
                    try XCTUnwrap(CGContext(data: nil, width: Int(tile.width) * across, height: Int(tile.height) * down, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                }
                for (index, look) in looks.enumerated() {
                    try await Self.change(stage, to: look)
                    let place = CGRect(x: CGFloat(index % across) * tile.width, y: CGFloat(down - 1 - index / across) * tile.height,
                                       width: tile.width, height: tile.height)
                    for (sheet, matches) in zip(sheets, [false, true]) {
                        PlaceScenery.matchesPlace = matches
                        stage.shine(PlaceScenery.light(scene, hour: hour, colors: colors))
                        PlaceScenery.matchesPlace = true
                        // Long enough for the pop of a new look to be over.
                        stage.step(2, still: true)
                        renderer.scene = stage.scene
                        renderer.pointOfView = stage.camera
                        let drawn = renderer.snapshot(atTime: 0, with: tile, antialiasingMode: .multisampling4X)
                        sheet.draw(try XCTUnwrap(drawn.cgImage(forProposedRect: nil, context: nil, hints: nil)), in: place)
                    }
                }
                for (sheet, name) in zip(sheets, ["before", "after"]) {
                    let url = dir.appendingPathComponent("fit-\(scene)-\(hour)-\(name).png") as CFURL
                    let file = try XCTUnwrap(CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil))
                    CGImageDestinationAddImage(file, try XCTUnwrap(sheet.makeImage()), nil)
                    XCTAssertTrue(CGImageDestinationFinalize(file))
                }
            }
        }
    }

    /// Puts another character on the stage and waits until it stands there.
    private static func change(_ stage: AvatarStage, to look: AgentLook) async throws {
        guard stage.look != look else { return }
        var arrived = false
        stage.onReady = { arrived = true }
        stage.show(look: look, mood: .idle)
        for _ in 0..<600 where !arrived { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(arrived, "\(look.body) did not arrive")
    }

    /// The places' own colours at night are dark. These stand in for them where a picture needs the night.
    private static func colorsAt(_ hour: String) -> [String] {
        hour == "night" ? ["#0b1830", "#24466b", "#f1f0dc", "#1c3048", "#132740", "#14304a", "#0c1c34", "#12261f"] : colors
    }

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
