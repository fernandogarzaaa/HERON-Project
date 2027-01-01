#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import Combine
import HeronAvatar
import SceneKit
import simd
import XCTest
@testable import HeronVisit

final class PracticePartnerStageTests: XCTestCase {
    private let phone = CGSize(width: 345, height: 214)
    private let vesper: AgentLook = {
        var look = AgentLook()
        look.body = "fox"
        look.color = "clay"
        look.outfit = "night"
        look.wear = "tie"
        look.glasses = "none"
        look.build = "tall"
        return look
    }()

    @MainActor
    func testOnlyPartnersWithSculptedModelsUseTheStudio() {
        for body in AgentLook.bodies + ["unknown"] {
            var look = vesper
            look.body = body
            let stage = PracticePartnerStage(wardrobe: StageWardrobe(look: look, finish: .matte),
                                             still: false, voice: { 0 })
            XCTAssertEqual(stage.usesStudio, ["fox", "bear", "owl", "frog", "person", "dragon"].contains(body), body)
        }
    }

    @MainActor
    func testLoadingTheBundledFoxFramesTheRigInTheStudy() async throws {
        let cast = StudioCast(look: vesper, size: phone, immediate: false)
        guard case .loading = cast.presentation else { return XCTFail("Expected the loading view") }
        let loaded = expectation(description: "Vesper has loaded")
        let observer = cast.$presentation.dropFirst().sink { _ in loaded.fulfill() }
        await fulfillment(of: [loaded], timeout: 15)
        observer.cancel()

        guard case .ready = cast.presentation else { return XCTFail("Vesper fell back to the standard stage") }
        let bones = try bones(in: cast.node)
        XCTAssertEqual(Set(bones.compactMap(\.name)), [
            "body", "head", "brim", "eyeL", "eyeR", "jaw",
            "lidUpperL", "lidUpperR", "lidLowerL", "lidLowerR",
        ])
        XCTAssertTrue(cast.node.parent === cast.scene.rootNode)
        XCTAssertNotNil(cast.scene.lightingEnvironment.contents)
        XCTAssertNotNil(cast.camera.childNodes.first { $0.geometry is SCNPlane }?.geometry?.firstMaterial?.diffuse.contents)
        XCTAssertEqual(cast.camera.camera?.fieldOfView, 23)
        XCTAssertTrue(cast.scene.rootNode.childNodes.contains { $0.light?.castsShadow == true })
        let wide = cast.camera.simdPosition.z
        XCTAssertGreaterThan(wide, 0)
        cast.fit(CGSize(width: 160, height: 320))
        XCTAssertGreaterThan(cast.camera.simdPosition.z, wide)
        cast.fit(CGSize(width: 760, height: 214))
        XCTAssertEqual(cast.camera.simdPosition.z, wide, accuracy: 0.001)
    }

    /// Ears, horns and a frog's eyes stay inside the picture with room to nod, in the wide preview and on a phone.
    @MainActor
    func testEveryPartnerKeepsHeadroomInThePicture() throws {
        for size in [CGSize(width: 366, height: 214), phone] {
            for body in ["fox", "bear", "owl", "frog", "person", "dragon"] {
                var look = vesper
                look.body = body
                let cast = StudioCast(look: look, size: size, immediate: true)
                guard case .ready = cast.presentation else { return XCTFail("Missing \(body)") }
                let slope = tan(Float(try XCTUnwrap(cast.camera.camera).fieldOfView) * .pi / 360)
                let top = cast.camera.simdConvertPosition([0, cast.height, cast.front], from: nil)
                // 1 is the top edge of the picture and 0 its middle.
                let up = top.y / (-top.z * slope)
                XCTAssertLessThan(up, 0.84, "\(body) at \(size) touches the top edge")
                XCTAssertGreaterThan(up, 0.2, "\(body) at \(size) sits low in the picture")
            }
        }
    }

    @MainActor
    func testChangingPartnersReplacesTheWholeStageAndMovesOnlyTheCurrentRig() throws {
        let canvas = PracticeCanvas()
        defer { canvas.dismantle() }
        for (body, name) in [("fox", "Vesper"), ("bear", "Maple"), ("owl", "Quill"),
                             ("frog", "Basil"), ("person", "Iris"), ("dragon", "Ember")] {
            try autoreleasepool {
                var look = vesper
                look.body = body
                XCTAssertEqual(StudioPartner(look)?.rawValue, name)
                let cast = StudioCast(look: look, size: phone, immediate: true)
                guard case .ready(let puppet) = cast.presentation else { return XCTFail("Missing \(name)") }
                let previous = canvas.scene
                canvas.show(Rehearsal(cast: cast, motion: .rest))
                XCTAssertFalse(canvas.scene === previous)
                XCTAssertTrue(canvas.scene === cast.scene)
                XCTAssertTrue(canvas.pointOfView === cast.camera)
                let bones = try bones(in: cast.node)
                let jaw = try XCTUnwrap(bones.first { $0.name == "jaw" })
                let eye = try XCTUnwrap(bones.first { $0.name == "eyeR" })
                let lid = try XCTUnwrap(bones.first { $0.name == "lidUpperR" })
                let closed = jaw.simdPosition
                let straight = eye.simdTransform
                let open = lid.simdTransform
                puppet.apply(.init(mouth: 1, blink: 1))
                XCTAssertGreaterThan(closed.y - jaw.simdPosition.y, 0.009, name)
                XCTAssertGreaterThan(simd_distance(lid.simdTransform.columns.2, open.columns.2), 0.5, name)
                assertTransform(eye, straight)
                puppet.apply(.init(gazeX: 0.5))
                XCTAssertGreaterThan(simd_distance(eye.simdTransform.columns.2, straight.columns.2), 0.05, name)
                assertTransform(lid, open)
                XCTAssertEqual(jaw.simdPosition, closed, name)
            }
        }
        canvas.dismantle()
        XCTAssertNil(canvas.scene)
        XCTAssertNil(canvas.pointOfView)
        XCTAssertNil(canvas.playback)
    }

    @MainActor
    func testOnlyTheCurrentSceneCanDismissTheLoadingPortrait() async {
        let first = StudioCast(look: vesper, size: phone, immediate: true)
        var next = vesper
        next.body = "dragon"
        let second = StudioCast(look: next, size: phone, immediate: true)
        let canvas = PracticeCanvas()
        defer { canvas.dismantle() }
        canvas.show(Rehearsal(cast: first, motion: .rest))
        canvas.renderer(canvas, didRenderScene: first.scene, atTime: 0)
        canvas.show(Rehearsal(cast: second, motion: .rest))
        await Task.yield()
        XCTAssertFalse(first.hasFrame)
        XCTAssertFalse(second.hasFrame)
        XCTAssertTrue(canvas.delegate === canvas)

        let visible = expectation(description: "Ember replaced the loading portrait")
        let observer = second.$hasFrame.filter { $0 }.sink { _ in visible.fulfill() }
        canvas.renderer(canvas, didRenderScene: second.scene, atTime: 1)
        await fulfillment(of: [visible], timeout: 3)
        observer.cancel()
        XCTAssertTrue(second.hasFrame)
        XCTAssertNil(canvas.delegate)
    }

    @MainActor
    func testMissingOrUnusableArtReturnsToTheStandardStage() throws {
        let wrongModel = try XCTUnwrap(VisitAssets.url("coffee_mug.usdz"))
        let model = try XCTUnwrap(VisitAssets.url("Vesper.usdz"))
        let study = try XCTUnwrap(VisitAssets.url("PracticeStudy.png"))
        let missing = model.deletingLastPathComponent().appendingPathComponent("Missing.usdz")
        let invalid: [(URL?, URL?)] = [(nil, study), (wrongModel, study), (model, nil), (missing, study)]
        for (asset, background) in invalid {
            let cast = StudioCast(look: vesper, size: phone, immediate: true) { file in
                file == "Vesper.usdz" ? asset : background
            }
            guard case .fallback = cast.presentation else {
                return XCTFail("Missing or unusable art left a blank studio")
            }
        }
    }

    @MainActor
    func testAnIncompleteEyelidRigIsRejected() throws {
        let scene = try SCNScene(url: XCTUnwrap(VisitAssets.url("Vesper.usdz")), options: [.convertToYUp: true])
        let joints = try bones(in: scene.rootNode)
        for name in ["lidUpperL", "lidUpperR", "lidLowerL", "lidLowerR"] {
            let matching = joints.filter { $0.name == name }
            XCTAssertFalse(matching.isEmpty)
            for bone in matching { bone.name = nil }
            XCTAssertNil(StudioPuppet(scene: scene, partner: .vesper), name)
            for bone in matching { bone.name = name }
        }
        XCTAssertNotNil(StudioPuppet(scene: scene, partner: .vesper))
    }

    @MainActor
    func testEyelidsBlinkWithoutMovingTheEyesAndGazeOnlyRotatesThem() throws {
        let scene = try SCNScene(url: XCTUnwrap(VisitAssets.url("Vesper.usdz")), options: [.convertToYUp: true])
        let joints = try bones(in: scene.rootNode)
        let puppet = try XCTUnwrap(StudioPuppet(scene: scene, partner: .vesper))
        let eyes = joints.filter { $0.name == "eyeL" || $0.name == "eyeR" }
        let rest = joints.map(\.simdTransform)
        let straight = eyes.map(\.simdTransform)

        puppet.apply(.init(blink: 1))
        for (bone, start) in zip(joints, rest) {
            switch bone.name {
            case "lidUpperL", "lidUpperR": assertTransform(bone, start * pitch(0.755))
            case "lidLowerL", "lidLowerR": assertTransform(bone, start * pitch(-0.51))
            case "eyeL", "eyeR": assertTransform(bone, start)
            default: break
            }
        }
        let gaze = simd_quatf(angle: 0.135, axis: [0, 1, 0]) * simd_quatf(angle: -0.0675, axis: [1, 0, 0])
        for _ in 0..<3 {
            puppet.apply(.init(blink: 0.5, gazeX: 1.32, gazeY: 0.5))
            for (eye, start) in zip(eyes, straight) { assertTransform(eye, start * simd_float4x4(gaze)) }
        }
        puppet.apply(.neutral)
        for (joint, original) in zip(joints, rest) { assertTransform(joint, original) }
    }

    @MainActor
    func testSpeechNodsAndOpensTheJawThenPauseRestoresThePoseAndStopsAudio() throws {
        let cast = StudioCast(look: vesper, size: phone, immediate: true)
        let joints = try bones(in: cast.node)
        let head = try XCTUnwrap(joints.first { $0.name == "head" })
        let jaw = try XCTUnwrap(joints.first { $0.name == "jaw" })
        let start = joints.map(\.simdTransform)
        let upright = head.simdTransform
        let closed = jaw.simdTransform
        let playback = PracticePlayback(cast)
        playback.play { 1 }
        playback.advance(at: 0)
        playback.advance(at: 0.12)
        XCTAssertGreaterThan(simd_distance(head.simdTransform.columns.1, upright.columns.1), 0.03)
        let jawTip = SIMD4<Float>(0, 0, 0.05, 1)
        XCTAssertGreaterThan(simd_distance(jaw.simdTransform * jawTip, closed * jawTip), 0.001)
        playback.play {
            XCTFail("Paused practice sampled the voice")
            return 1
        }
        playback.pause()
        playback.advance(at: 1)
        for (joint, original) in zip(joints, start) { assertTransform(joint, original) }
        XCTAssertEqual(cast.node.simdPosition, .zero)
    }

    @MainActor
    func testReduceMotionResetsAnActiveBlinkAndRestartsThePerformance() throws {
        let cast = StudioCast(look: vesper, size: phone, immediate: true)
        let joints = try bones(in: cast.node)
        let lid = try XCTUnwrap(joints.first { $0.name == "lidUpperR" })
        let eye = try XCTUnwrap(joints.first { $0.name == "eyeR" })
        let open = lid.simdTransform
        let straight = eye.simdTransform
        for frame: Float in [1, 1, 0.34] { cast.step(frame, still: false, level: 0) }
        XCTAssertGreaterThan(simd_distance(lid.simdTransform.columns.1, open.columns.1), 0.5)
        assertTransform(eye, straight)
        cast.step(0, still: true, level: 1)
        assertTransform(lid, open)
        for frame: Float in [1, 1, 1, 1] { cast.step(frame, still: false, level: 0) }
        XCTAssertGreaterThan(simd_distance(eye.simdTransform.columns.2, straight.columns.2), 0.02)
        cast.step(0, still: true, level: 1)
        assertTransform(eye, straight)
    }

    func testOnlyAPhraseBreakInvitesATilt() {
        var actor = PracticePerformance()
        _ = actor.step(0.5, still: false, level: 0.9)
        let gap = actor.step(0.1, still: false, level: 0)
        XCTAssertLessThan(gap.mouth, 0.02)
        XCTAssertEqual(gap.tilt, 0)
        _ = actor.step(0.2, still: false, level: 0.5)
        let listening = actor.step(0.8, still: false, level: 0)
        XCTAssertEqual(listening.mouth, 0)
        XCTAssertGreaterThan(listening.tilt, 0.04)
        XCTAssertEqual(actor.step(1, still: false, level: 0).tilt, 0)
    }

    func testInvalidSamplesAndSuspensionDoNotPoisonTheNextLine() {
        var actor = PracticePerformance()
        for level: Float in [.nan, .infinity, -1, 0.001] {
            XCTAssertEqual(actor.step(1 / 30, still: false, level: level), .neutral)
        }
        XCTAssertEqual(actor.step(0.3, still: false, level: 2).mouth, 1)
        XCTAssertEqual(actor.step(.nan, still: false, level: 1), .neutral)
        XCTAssertGreaterThan(actor.step(1 / 60, still: false, level: 1).mouth, 0)
        XCTAssertEqual(actor.step(30, still: false, level: 1), .neutral)
    }

    func testTheSameLineAndGlancesAtThirtySixtyAndOneTwentyHertz() {
        var slow = PracticePerformance(), normal = PracticePerformance(), fast = PracticePerformance()
        var left: Float = 0, right: Float = 0
        for frame in 0..<(30 * 24) {
            let level: Float = frame % 90 < 18 ? 0.8 : 0
            let pose = slow.step(1 / 30, still: false, level: level)
            _ = normal.step(1 / 60, still: false, level: level)
            XCTAssertEqual(pose, normal.step(1 / 60, still: false, level: level))
            for _ in 0..<3 { _ = fast.step(1 / 120, still: false, level: level) }
            XCTAssertEqual(pose, fast.step(1 / 120, still: false, level: level))
            XCTAssertTrue((0...1).contains(pose.blink))
            XCTAssertTrue((0...1).contains(pose.mouth))
            left = min(left, pose.gazeX)
            right = max(right, pose.gazeX)
        }
        XCTAssertLessThan(left, -0.15)
        XCTAssertGreaterThan(right, 0.15)
    }

    @MainActor
    private func bones(in root: SCNNode) throws -> [SCNNode] {
        let skins = root.childNodes(passingTest: { node, _ in node.geometry != nil && !node.isHidden })
            .compactMap(\.skinner)
        let skin = try XCTUnwrap(skins.first)
        XCTAssertGreaterThan(skin.boneWeights.vectorCount, 0)
        return skins.flatMap(\.bones)
    }

    private func pitch(_ angle: Float) -> simd_float4x4 {
        simd_float4x4(simd_quatf(angle: angle, axis: [1, 0, 0]))
    }

    @MainActor
    private func assertTransform(_ bone: SCNNode, _ expected: simd_float4x4,
                                 file: StaticString = #filePath, line: UInt = #line) {
        for column in 0..<4 {
            XCTAssertLessThan(simd_distance(bone.simdTransform[column], expected[column]), 0.0001,
                              bone.name ?? "Unnamed joint", file: file, line: line)
        }
    }
}
#endif
