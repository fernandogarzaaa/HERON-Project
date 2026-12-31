import SceneKit
import XCTest
import simd
@testable import HeronAvatar

@MainActor
final class CompanionContactTests: XCTestCase {
    func testBothActorsWalkOnTheirImportedLegsAndReturnToRest() async throws {
        for body in CompanionBody.allCases {
            let scene = try SCNScene(url: XCTUnwrap(body.url), options: [.convertToYUp: true])
            let meshes = scene.rootNode.childNodes { node, _ in node.skinner != nil }
            let original = try XCTUnwrap(meshes.first?.skinner)
            XCTAssertEqual(original.bones.compactMap(\.name).sorted(), body.binding.pivots.keys.sorted(), body.rawValue)
            var look = AgentLook()
            look.body = body.rawValue
            look.hair = "bun"
            let actor = AvatarCharacter(look: look, now: true)
            let imported = actor.node.childNodes { node, _ in node.skinner != nil }
            let skin = try XCTUnwrap(imported.first?.skinner)
            let feet = try ["legL", "legR"].map { name in
                try XCTUnwrap(skin.bones.first { $0.name == name })
            }
            actor.move(.stand, seated: false, time: 0, dt: 1, still: true)
            let start = feet.map(\.simdTransform)
            var excursion = [Float](repeating: 0, count: feet.count)
            for frame in 1...30 {
                actor.move(.walk, seated: false, time: Float(frame) / 30, dt: 1.0 / 30, still: false)
                for i in feet.indices {
                    let current = feet[i].simdTransform
                    let point = SIMD4<Float>(0, -0.13, 0, 1)
                    excursion[i] = max(excursion[i], simd_distance(current * point, start[i] * point))
                }
            }
            actor.move(.stand, seated: false, time: 2, dt: 1, still: true)
            for i in feet.indices {
                XCTAssertGreaterThan(excursion[i], 0.005, body.rawValue)
                for column in 0..<4 {
                    XCTAssertLessThan(simd_distance(feet[i].simdTransform[column], start[i][column]), 0.000001)
                }
            }
        }
    }

    func testFledgeKeepsSupportFlatAndPitchesOnlyTheSwingFoot() async throws {
        var pose = CompanionPose()
        pose.left.stride = 1
        pose.right.stride = -1
        pose.right.lift = 0.008
        let support = pose.delta(for: "legL", body: .heron)
        let swing = pose.delta(for: "legR", body: .heron)
        XCTAssertEqual(support.columns.3, SIMD4<Float>(0, 0, 0.022, 1))
        XCTAssertEqual(support.columns.1, SIMD4<Float>(0, 1, 0, 0))
        XCTAssertEqual(swing.columns.3, SIMD4<Float>(0, 0.008, -0.022, 1))
        XCTAssertEqual(swing.columns.1.z, sin(Float(0.0425)), accuracy: 0.000001)
        pose.right.stride = 2
        pose.right.lift = 0.050
        let high = pose.delta(for: "legR", body: .heron)
        XCTAssertEqual(high.columns.3, SIMD4<Float>(0, 0.016, 0.022, 1))
        XCTAssertEqual(high.columns.1.z, sin(Float(-0.085)), accuracy: 0.000001)
    }

    func testFreeLegsKeepTheirLowestPointOnTheFloor() {
        for body in CompanionBody.allCases where body.freeLimbs {
            let hulls = body.traits?.hulls ?? []
            for stride in [Float(-1), -0.4, 0, 0.4, 1] {
                var pose = CompanionPose()
                pose.left.stride = stride
                pose.right.stride = -stride
                for (name, hull) in zip(["legL", "legR"], hulls) {
                    let move = pose.delta(for: name, body: body)
                    let rest = hull.map(\.x).min() ?? 0
                    let low = hull.map { (move * SIMD4<Float>(0, $0.x, $0.y, 1)).y }.min() ?? 0
                    XCTAssertEqual(low, rest, accuracy: 0.0005, "\(body) \(name) \(stride)")
                }
            }
        }
    }

    func testCocoaKeepsTheMeasuredSignedFootOffsetsAtBothStrideExtremes() async throws {
        var pose = CompanionPose()
        pose.left.stride = -1
        pose.right.stride = 1
        XCTAssertEqual(pose.delta(for: "legL", body: .bear).columns.3.y, 0, accuracy: 0.000001)
        XCTAssertEqual(pose.delta(for: "legR", body: .bear).columns.3.y, 0.007880007, accuracy: 0.000001)
        pose.left.stride = 1
        pose.right.stride = -1
        XCTAssertEqual(pose.delta(for: "legL", body: .bear).columns.3.y, -0.004271134, accuracy: 0.000001)
        XCTAssertEqual(pose.delta(for: "legR", body: .bear).columns.3.y, 0, accuracy: 0.000001)
    }
}
