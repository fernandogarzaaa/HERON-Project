import HeronAvatar
import HeronPlaces
#if os(iOS)
import SceneKit
#endif
import XCTest
@testable import HeronPhone

final class LakeSceneryTests: XCTestCase {
    #if os(iOS)
    private static let hours = ["dawn", "day", "dusk", "night"]

    private func triangles(in root: SCNNode) -> Int {
        var count = 0
        root.enumerateHierarchy { node, _ in
            for element in node.geometry?.elements ?? [] where element.primitiveType == .triangles { count += element.primitiveCount }
        }
        return count
    }

    private func place(_ scene: String) -> HeronPlace {
        var place = HeronPlace()
        place.scene = scene
        return place
    }

    @MainActor
    func testEveryPlaceStandsInThreeDimensionsAtEveryHour() throws {
        for scene in PlaceBook.sceneOrder {
            XCTAssertTrue(PlaceScenery.has(scene), "\(scene) has no 3D surroundings")
            for hour in Self.hours {
                let built = try XCTUnwrap(LakeScenery.build(place(scene), hour: hour), "\(scene) at \(hour)")
                XCTAssertFalse(built.node.childNodes.isEmpty, "\(scene) at \(hour) is empty")
                XCTAssertGreaterThan(built.sky.width, 0, "\(scene) at \(hour) has no sky")
                XCTAssertGreaterThan(built.airTo, built.airFrom, "\(scene) at \(hour): the air must thicken with distance")
            }
        }
    }

    /// The surroundings are drawn every frame behind the characters, and twice where water mirrors them.
    @MainActor
    func testAPlaceStaysLightEnoughForAnOlderPhone() throws {
        for scene in PlaceBook.sceneOrder {
            let built = try XCTUnwrap(LakeScenery.build(place(scene), hour: "day"))
            let count = triangles(in: built.node)
            XCTAssertGreaterThan(count, 500, "\(scene) is hardly there")
            XCTAssertLessThan(count, 75_000, "\(scene) has \(count) triangles")
        }
    }

    /// A tap must pass through the scenery to the characters. Things near them throw shadows, as the characters do;
    /// the far ones must not, or the one shadow picture is spent on hills nobody sees a shadow on.
    @MainActor
    func testSceneryIsNotACharacterAndOnlyNearThingsThrowShadows() throws {
        for scene in PlaceBook.sceneOrder {
            let built = try XCTUnwrap(LakeScenery.build(place(scene), hour: "night"))
            built.node.enumerateHierarchy { node, _ in
                if node.castsShadow, node.geometry != nil {
                    let (low, high) = node.boundingBox
                    let middle = node.simdConvertPosition((SIMD3<Float>(low) + SIMD3<Float>(high)) / 2, to: built.node)
                    XCTAssertLessThan(simd_length(SIMD2(middle.x, middle.z)), 60, "\(scene): \(node.name ?? "a node") far away casts a shadow")
                }
                XCTAssertEqual(node.categoryBitMask, 1, "\(scene): \(node.name ?? "a node")")
            }
        }
    }

    @MainActor
    func testAPlaceWithTheOwnersColoursOrThingsKeepsItsPaintedBackdrop() {
        var place = HeronPlace()
        XCTAssertTrue(LakeScenery.fits(place))
        place.water = "#e58fb0"
        XCTAssertFalse(LakeScenery.fits(place))
        place = HeronPlace()
        place.land = "#cc7650"
        XCTAssertFalse(LakeScenery.fits(place))
        place = HeronPlace()
        place.things = [PlaceBook.thingOrder[0]]
        XCTAssertFalse(LakeScenery.fits(place))
    }

    @MainActor
    func testAnUnknownPlaceKeepsItsPaintedBackdrop() {
        XCTAssertFalse(PlaceScenery.has("nowhere"))
        XCTAssertNil(LakeScenery.build(place("nowhere"), hour: "day"))
    }

    /// The characters stand in the shared scenery's water at the height the phone puts them.
    @MainActor
    func testTheSceneryWaterIsWhereTheCharactersStand() {
        XCTAssertEqual(LakeWorld.water, PlaceScenery.waterLevel)
    }
    #endif
}
