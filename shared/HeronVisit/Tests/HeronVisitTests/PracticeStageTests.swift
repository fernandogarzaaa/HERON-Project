#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
import simd
import XCTest
@testable import HeronVisit

final class PracticeStageTests: XCTestCase {
    @MainActor
    func testChangingSpeakersKeepsOneRehearsalAndNoOfficeShortcuts() throws {
        var look = StageWardrobe()
        look.look.body = "bear"
        let stage = PracticeStage(wardrobe: look, still: false, voice: { 0 })
        let show = stage.makeCoordinator()
        show.show(stage)
        let room = try XCTUnwrap(show.root.findEntity(named: "practice"))
        let first = try XCTUnwrap(show.root.findEntity(named: "head"))
        let lens = try XCTUnwrap(show.root.children.compactMap { $0 as? PerspectiveCamera }.first)
        XCTAssertLessThan(lens.camera.fieldOfViewInDegrees, 85)
        XCTAssertGreaterThan(lens.position.z, first.position(relativeTo: show.root).z)
        show.show(PracticeStage(wardrobe: look, still: true, voice: { 0.8 }))
        XCTAssertTrue(show.root.findEntity(named: "head") === first)
        look.look.body = "owl"
        show.show(PracticeStage(wardrobe: look, still: false, voice: { 0.5 }))
        let second = try XCTUnwrap(show.root.findEntity(named: "head"))
        XCTAssertFalse(first === second)
        XCTAssertTrue(show.root.findEntity(named: "practice") === room)
        XCTAssertEqual(show.root.children.count, 4)
        XCTAssertNil(show.root.findEntity(named: "coffee_mug"))
        XCTAssertNil(show.root.findEntity(named: "paper_airplane"))
    }

    @MainActor
    func testEachSpeakerOpensAVisibleMouthAndReturnsToItsOwnPose() async throws {
        let speakers = [
            ("bear", "scarf", "none"), ("person", "none", "none"), ("owl", "bowtie", "round"),
            ("frog", "tie", "none"), ("fox", "tie", "none"), ("dragon", "bowtie", "monocle"),
        ]
        let acting = VisitActing()
        for (body, wear, glasses) in speakers {
            var wardrobe = StageWardrobe()
            wardrobe.look.body = body
            wardrobe.look.wear = wear
            wardrobe.look.glasses = glasses
            wardrobe.look.hair = "bun"
            let figure = RealityFigure.make(wardrobe)
            figure.position = SIMD3(0.02, 0.10, 1.28)
            let head = try XCTUnwrap(figure.findEntity(named: "head"), body)
            let rest = head.position
            var level: Float = 0
            acting.practiceVoice = { level }
            acting.bind(figure)
            let shot = try XCTUnwrap(acting.practiceCamera, body)
            let mouth = try XCTUnwrap(head.findEntity(named: "mouth"), body)
            let face = try XCTUnwrap(head.findEntity(named: "snout") ?? head.findEntity(named: "headMesh"), body)
            acting.tick(dt: 1 / 60)
            let closed = mouth.visualBounds(relativeTo: head)
            XCTAssertGreaterThan(closed.max.z, face.visualBounds(relativeTo: head).max.z, body)
            XCTAssertGreaterThan(closed.extents.y, 0, body)
            XCTAssertEqual(head.position, rest, body)
            if wear == "tie" {
                let knot = try XCTUnwrap(figure.findEntity(named: "tieKnot"), body)
                XCTAssertLessThan(knot.visualBounds(relativeTo: head).max.y, closed.min.y, body)
            }
            let mouthY = mouth.position(relativeTo: figure).y + figure.position.y
            XCTAssertEqual(shot.aim.y, mouthY, accuracy: 0.15, body)
            XCTAssertGreaterThan(figure.position.z, 2.6, "The office desk must be behind \(body)")
            XCTAssertGreaterThan(shot.eye.z, figure.position.z, body)

            level = 0.5
            acting.tick(dt: 1 / 60)
            let talking = mouth.visualBounds(relativeTo: head)
            XCTAssertGreaterThan(talking.extents.y, closed.extents.y * 2, body)
            level = 1
            acting.tick(dt: 1 / 60)
            let loud = mouth.visualBounds(relativeTo: head)
            XCTAssertGreaterThan(loud.extents.y, talking.extents.y, body)
            XCTAssertEqual(loud.max.y, closed.max.y, accuracy: 0.002, body)
            XCTAssertEqual(head.position.y, rest.y, accuracy: 0.011, body)

            level = 0
            acting.tick(dt: 1 / 60)
            XCTAssertEqual(head.position, rest, body)
            XCTAssertEqual(mouth.visualBounds(relativeTo: head).extents.y, closed.extents.y, accuracy: 0.001, body)
        }
    }

    @MainActor
    func testPortraitKeepsTheFaceClearAndClothesInFrontOfTheChest() throws {
        let speakers = [
            ("person", "none", "none"), ("bear", "scarf", "none"), ("frog", "tie", "none"),
            ("fox", "tie", "none"), ("dragon", "bowtie", "monocle"), ("owl", "bowtie", "round"),
        ]
        for (body, wear, glasses) in speakers {
            var wardrobe = StageWardrobe()
            wardrobe.look.body = body
            wardrobe.look.wear = wear
            wardrobe.look.glasses = glasses
            let figure = RealityFigure.make(wardrobe)
            let acting = VisitActing()
            acting.practiceVoice = { 1 }
            acting.bind(figure)
            let head = try XCTUnwrap(figure.findEntity(named: "head"), body)
            let chest = try XCTUnwrap(figure.findEntity(named: "body"), body).visualBounds(relativeTo: figure)
            let skull = try XCTUnwrap(head.findEntity(named: "headMesh"), body)
            for _ in 0..<10 { acting.tick(dt: 1.0 / 60) }
            XCTAssertGreaterThan(chest.max.y, skull.visualBounds(relativeTo: figure).min.y, body)
            let jaw = try XCTUnwrap(head.findEntity(named: "mouth"), body).visualBounds(relativeTo: figure)
            for name in ["bowKnot", "tieKnot", "tieBlade", "scarfCollar"] {
                guard let part = figure.findEntity(named: name) else { continue }
                let bounds = part.visualBounds(relativeTo: figure)
                XCTAssertGreaterThan(bounds.max.z, chest.max.z, body + " " + name)
                XCTAssertLessThan(bounds.max.y, jaw.min.y, body + " " + name)
            }
            if glasses == "monocle" {
                let rim = try XCTUnwrap(head.findEntity(named: "monocleRim"))
                let pupil = try XCTUnwrap(head.findEntity(named: "pupilR"))
                XCTAssertGreaterThan(pupil.visualBounds(relativeTo: head).max.z, rim.visualBounds(relativeTo: head).max.z)
            }
        }
    }

    @MainActor
    func testSpeakingLeavesHeadroomForEarsHornsAndHair() throws {
        for body in ["fox", "bear", "frog", "owl", "dragon", "person"] {
            var wardrobe = StageWardrobe()
            wardrobe.look.body = body
            wardrobe.look.hair = "bun"
            let figure = RealityFigure.make(wardrobe)
            let acting = VisitActing()
            acting.practiceVoice = { 1 }
            acting.bind(figure)
            let head = try XCTUnwrap(figure.findEntity(named: "head"))
            let crown = head.visualBounds(relativeTo: head).max.y
            let shot = try XCTUnwrap(acting.practiceCamera)
            let forward = simd_normalize(shot.aim - shot.eye)
            let side = simd_normalize(simd_cross(forward, [0, 1, 0]))
            let up = simd_cross(side, forward)
            var highest: Float = 0
            for _ in 0..<180 {
                acting.tick(dt: 1.0 / 60)
                let position = head.convert(position: [0, crown, 0], to: nil) - shot.eye
                let halfHeight = simd_dot(position, forward) * tan(shot.fov * .pi / 360)
                highest = max(highest, simd_dot(position, up) / halfHeight)
            }
            XCTAssertLessThan(highest, 0.90, body)
            XCTAssertGreaterThan(highest, 0.58, body)
        }
    }

    @MainActor
    func testSimultaneousStagesFollowOnlyTheirOwnAudioAndAllowReplacingIt() async throws {
        let original = VisitVoice.amplitude
        defer { VisitVoice.setVoiceAmplitude(original) }
        VisitVoice.setVoiceAmplitude(0.7)
        var wardrobe = StageWardrobe()
        wardrobe.look.body = "frog"
        let first = RealityFigure.make(wardrobe)
        let second = RealityFigure.make(wardrobe)
        let a = VisitActing()
        let b = VisitActing()
        a.practiceVoice = { 1 }
        b.practiceVoice = { 0 }
        a.bind(first)
        b.bind(second)
        let left = try XCTUnwrap(first.findEntity(named: "mouth"))
        let right = try XCTUnwrap(second.findEntity(named: "mouth"))
        let rest = right.scale.y
        a.tick(dt: 1 / 60)
        b.tick(dt: 1 / 60)
        XCTAssertGreaterThan(left.scale.y, rest)
        XCTAssertEqual(right.scale.y, rest)
        a.practiceVoice = { 0 }
        b.practiceVoice = { 1 }
        a.tick(dt: 1 / 60)
        b.tick(dt: 1 / 60)
        XCTAssertEqual(left.scale.y, rest)
        XCTAssertGreaterThan(right.scale.y, rest)
        XCTAssertEqual(VisitVoice.amplitude, 0.7)
    }

    @MainActor
    func testReduceMotionClosesTheMouthAndStopsSamplingSpeech() async throws {
        var wardrobe = StageWardrobe()
        wardrobe.look.body = "owl"
        let figure = RealityFigure.make(wardrobe)
        let acting = VisitActing()
        acting.practiceVoice = { 1 }
        acting.bind(figure)
        let mouth = try XCTUnwrap(figure.findEntity(named: "mouth"))
        let beak = try XCTUnwrap(figure.findEntity(named: "beakLower"))
        let rest = mouth.scale.y
        let beakY = beak.position.y
        acting.tick(dt: 1 / 60)
        XCTAssertGreaterThan(mouth.scale.y, rest)
        XCTAssertLessThan(beak.position.y, beakY)
        acting.still = true
        acting.practiceVoice = {
            XCTFail("Reduce Motion should not poll audio")
            return 1
        }
        acting.tick(dt: 1 / 60)
        XCTAssertEqual(mouth.scale.y, rest)
        XCTAssertEqual(beak.position.y, beakY)
    }

    @MainActor
    func testPausingMidBlinkLeavesTheSpeakerAwake() throws {
        var wardrobe = StageWardrobe()
        wardrobe.look.body = "bear"
        let figure = RealityFigure.make(wardrobe)
        let acting = VisitActing()
        acting.practiceVoice = { 0 }
        acting.bind(figure)
        let eye = try XCTUnwrap(figure.findEntity(named: "eyeWhiteL"))
        for _ in 0..<180 {
            acting.tick(dt: 1.0 / 60)
            if eye.scale.y < 0.2 { break }
        }
        XCTAssertLessThan(eye.scale.y, 0.2)
        acting.still = true
        XCTAssertEqual(eye.scale.y, 1, accuracy: 0.01)
    }

    @MainActor
    func testAVisitKeepsTheShapeOfTheEyesAndReduceMotionOpensThem() throws {
        for body in ["owl", "cat", "robot"] {
            var wardrobe = StageWardrobe()
            wardrobe.look.body = body
            let figure = RealityFigure.make(wardrobe)
            let eyes = ["eyeL", "eyeR", "eyeWhiteL", "eyeWhiteR", "pupilL", "pupilR"].compactMap { figure.findEntity(named: $0) }
            XCTAssertFalse(eyes.isEmpty, body)
            let shapes = eyes.map(\.scale)
            let acting = VisitActing()
            acting.bind(figure)
            acting.tick(dt: 1.0 / 60)
            XCTAssertEqual(eyes.map(\.scale), shapes, "\(body) awake")
            for _ in 0..<180 {
                acting.tick(dt: 1.0 / 60)
                if eyes[0].scale.y < shapes[0].y * 0.2 { break }
            }
            XCTAssertLessThan(eyes[0].scale.y, shapes[0].y * 0.2, body)
            acting.reduceMotion(true)
            XCTAssertEqual(eyes.map(\.scale), shapes, "\(body) with Reduce Motion")
            acting.reduceMotion(false)
            for _ in 0..<600 {
                acting.tick(dt: 1.0 / 60)
                if eyes[0].scale.y < shapes[0].y * 0.2 { break }
            }
            acting.bind(figure)
            acting.tick(dt: 1.0 / 60)
            XCTAssertEqual(eyes.map(\.scale), shapes, "\(body) shown again")
        }
    }

    @MainActor
    func testClothesKeepTheirColourWhenTheBodyHasAnother() throws {
        func colours(_ wear: String, body: String) throws -> [String] {
            var wardrobe = StageWardrobe()
            (wardrobe.look.body, wardrobe.look.wear, wardrobe.look.outfit, wardrobe.look.color) = ("bear", wear, "reed", body)
            let clothes = try XCTUnwrap(RealityFigure.make(wardrobe).findEntity(named: "wear:" + wear), wear)
            return clothes.children.compactMap { part in
                (part.components[ModelComponent.self]?.materials.first as? PhysicallyBasedMaterial).map { "\(part.name) \($0.baseColor.tint)" }
            }
        }
        for wear in ["scarf", "tie", "bowtie", "cape", "backpack"] {
            let plain = try colours(wear, body: "slate")
            XCTAssertFalse(plain.isEmpty, wear)
            XCTAssertEqual(try colours(wear, body: "rose"), plain, wear)
        }
    }

    @MainActor
    func testRebindingTheSameSpeakerPreservesTheOriginalProportions() throws {
        var wardrobe = StageWardrobe()
        wardrobe.look.body = "owl"
        let figure = RealityFigure.make(wardrobe)
        let acting = VisitActing()
        acting.practiceVoice = { 1 }
        acting.bind(figure)
        let body = try XCTUnwrap(figure.findEntity(named: "body"))
        let width = body.visualBounds(relativeTo: figure).extents.x
        let head = try XCTUnwrap(figure.findEntity(named: "head"))
        acting.bind(figure)
        XCTAssertEqual(head.children.filter { $0.name == "mouth" }.count, 1)
        XCTAssertEqual(body.visualBounds(relativeTo: figure).extents.x, width, accuracy: 0.001)
    }

    @MainActor
    func testRegularVisitsKeepCallAudioAndRestoreTheOriginalHeadHeight() async throws {
        let original = VisitVoice.amplitude
        defer { VisitVoice.setVoiceAmplitude(original) }
        let figure = Entity()
        let head = Entity()
        head.name = "head"
        head.position.y = 0.52
        let beak = Entity()
        beak.name = "beakLower"
        head.addChild(beak)
        figure.addChild(head)
        let acting = VisitActing()
        acting.bind(figure)
        XCTAssertNil(acting.practiceCamera)
        VisitVoice.setVoiceAmplitude(1)
        acting.tick(dt: 0.05)
        XCTAssertEqual(beak.orientation.angle, 0.18, accuracy: 0.001)
        XCTAssertEqual(head.position.y, 0.52, accuracy: 0.011)
        VisitVoice.setVoiceAmplitude(0)
        acting.tick(dt: 0.05)
        XCTAssertEqual(beak.orientation.angle, 0, accuracy: 0.001)
        XCTAssertEqual(head.position.y, 0.52)
    }
}
#endif
