import SceneKit
import XCTest
import simd
@testable import HeronAvatar

final class FeedingActTests: XCTestCase {
    private func act(_ treat: AvatarTreat, at time: Float, step: Float = 1 / 60) -> FeedingAct {
        var act = FeedingAct(treat)
        while act.time + step <= time + 0.0001 { _ = act.step(step) }
        return act
    }

    func testEachTreatIsEatenInThreeBitesAtTheMouth() throws {
        for treat in AvatarTreat.allCases {
            XCTAssertEqual(try XCTUnwrap(act(treat, at: 1.2).food()).stage, 0)
            XCTAssertEqual(try XCTUnwrap(act(treat, at: 2.1).food()).stage, 1)
            XCTAssertEqual(try XCTUnwrap(act(treat, at: 3.0).food()).stage, 2)
            XCTAssertNil(act(treat, at: 3.4).food())
            // The end that is bitten is at the lips each time, with the mouth open just before.
            for (k, bite) in FeedingAct.bites.enumerated() {
                let now = act(treat, at: bite - 0.11), food = try XCTUnwrap(now.food())
                let end = food.place + food.turn.act([treat.cuts[k], 0, 0]) * food.scale
                XCTAssertLessThan(simd_length(end), 0.03, "\(treat) bite \(k)")
                XCTAssertGreaterThan(now.open, 0.7)
            }
        }
    }

    func testTheFoodGlidesAndTheFrameRateChangesNothing() throws {
        var act = FeedingAct(.goldenFish), last = try XCTUnwrap(act.food())
        while act.time < 3.1 {
            _ = act.step(1 / 60)
            let food = try XCTUnwrap(act.food())
            XCTAssertLessThan(simd_distance(food.place, last.place), 0.06)
            last = food
        }
        let slow = self.act(.berryTart, at: 2, step: 0.05), fast = self.act(.berryTart, at: 2, step: 1 / 120)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(slow.food()).place, try XCTUnwrap(fast.food()).place), 0.002)
    }

    func testTheLastPieceGoesIntoTheMouthAndNotPastIt() throws {
        for treat in AvatarTreat.allCases {
            var act = self.act(treat, at: 3.0), seen = 0
            while let food = act.food() {
                let near = food.place + food.turn.act([treat.cuts[2], 0, 0]) * food.scale
                let far = food.place + food.turn.act([treat.length, 0, 0]) * food.scale
                XCTAssertGreaterThan(near.x, -0.03, "\(treat) at \(act.time)")
                if act.time > 3.25 {
                    XCTAssertLessThan(far.x, 0.05, "\(treat) at \(act.time)")
                    seen += 1
                }
                _ = act.step(1 / 120)
            }
            XCTAssertGreaterThan(seen, 0)
        }
    }

    func testItSwallowsOnceAndGivesTheBodyBack() {
        var act = FeedingAct(.berryTart), swallowed = 0
        for _ in 0..<400 where !act.isOver { if act.step(1 / 60) { swallowed += 1 } }
        XCTAssertEqual(swallowed, 1)
        XCTAssertTrue(act.isOver)
        XCTAssertEqual(act.time, FeedingAct.ends, accuracy: 0.02)
        var pose = CompanionPose()
        pose.mouth = 0.2
        pose.blink = 1
        act.lead(&pose, body: .fox)
        XCTAssertEqual(pose.mouth, 0.2, accuracy: 0.001)
        XCTAssertEqual(pose.blink, 1, accuracy: 0.001)
        XCTAssertLessThan(pose.head.angle, 0.001)
    }

    func testReduceMotionShowsTheSameBitesWithoutMoving() throws {
        var act = FeedingAct(.warmCroissant), places = Set<SIMD3<Float>>()
        while let food = act.food(still: true) {
            places.insert(food.place)
            XCTAssertEqual(food.scale, 1)
            _ = act.step(1 / 60)
        }
        XCTAssertEqual(places.count, 3)
    }

    func testEveryTreatHasItsModelWithThreeStages() throws {
        for treat in AvatarTreat.allCases {
            let scene = try SCNScene(url: XCTUnwrap(treat.url), options: [.convertToYUp: true])
            for stage in 0..<3 {
                let node = try XCTUnwrap(scene.rootNode.childNode(withName: "bite\(stage)", recursively: true))
                let box = node.boundingBox
                XCTAssertEqual(Float(box.max.x), treat.length, accuracy: 0.02)
                XCTAssertLessThan(abs(Float(box.min.x) - treat.cuts[stage]), 0.045)
            }
        }
    }

    /// The jaw and the head of everyone move, the food leaves with the last bite, and the pose is what it was before.
    @MainActor
    func testEveryCharacterEatsAndComesToRest() throws {
        for body in CompanionBody.allCases {
            var look = AgentLook()
            look.body = body.rawValue
            let actor = AvatarCharacter(look: look, now: true)
            func joint(_ name: String) throws -> simd_float4x4 {
                let skin = try XCTUnwrap(actor.node.childNodes { node, _ in node.skinner != nil }.first?.skinner)
                return try XCTUnwrap(skin.bones.first { $0.name == name }).simdTransform
            }
            actor.move(.stand, seated: false, time: 0, dt: 1, still: true)
            let jaw = try joint("jaw"), head = try joint("head")
            XCTAssertTrue(actor.feed(.goldenFish), body.rawValue)
            var wide: Float = 0, bowed: Float = 0, time: Float = 0
            while actor.isEating, time < 6 {
                time += 1 / 30
                actor.move(.stand, seated: false, time: time, dt: 1 / 30, still: false)
                wide = max(wide, simd_distance(try joint("jaw").columns.3, jaw.columns.3))
                bowed = max(bowed, simd_distance(try joint("head").columns.2, head.columns.2))
            }
            XCTAssertEqual(time, FeedingAct.ends, accuracy: 0.1)
            XCTAssertGreaterThan(wide, 0.008, body.rawValue)
            XCTAssertGreaterThan(bowed, 0.1, body.rawValue)
            XCTAssertNil(actor.node.childNode(withName: "treat:golden-fish", recursively: true))
            actor.move(.stand, seated: false, time: 20, dt: 1, still: true)
            XCTAssertLessThan(simd_distance(try joint("head").columns.2, head.columns.2), 0.001)
        }
    }
}
