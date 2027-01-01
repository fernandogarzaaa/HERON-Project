import HeronAvatar
import HeronPlaces
#if os(iOS)
import SceneKit
#endif
import XCTest
@testable import HeronPhone

final class LakeHomesTests: XCTestCase {
    #if os(iOS)
    private func triangles(in root: SCNNode) -> Int {
        var count = 0
        root.enumerateHierarchy { node, _ in
            for element in node.geometry?.elements ?? [] where element.primitiveType == .triangles { count += element.primitiveCount }
        }
        return count
    }

    @MainActor
    func testEveryHomeOfEverySceneIsBuiltLightAndCastsShadows() {
        for scene in PlaceBook.sceneOrder {
            for kind in LakeProps.Home.allCases {
                let home = LakeProps.home(kind, in: scene, night: false, outdoors: true)
                XCTAssertEqual(home.name, "home.built", "\(scene) \(kind)")
                let count = triangles(in: home)
                XCTAssertGreaterThan(count, 300, "\(scene) \(kind) is hardly there")
                XCTAssertLessThan(count, 6_000, "\(scene) \(kind) has \(count) triangles")
                XCTAssertTrue(home.childNodes.allSatisfy(\.castsShadow), "\(scene) \(kind)")
            }
        }
    }

    /// Characters stand on the homes at fixed heights, so a built home may not grow past the flat one's footprint.
    @MainActor
    func testABuiltHomeKeepsTheFlatOnesFootprint() {
        for scene in PlaceBook.sceneOrder {
            for kind in LakeProps.Home.allCases {
                guard let (flatLow, flatHigh) = OfficeModels.bounds(of: LakeProps.home(kind, in: scene, night: false)),
                      let (low, high) = OfficeModels.bounds(of: LakeProps.home(kind, in: scene, night: false, outdoors: true))
                else { XCTFail("\(scene) \(kind) is empty"); continue }
                XCTAssertEqual(low.x, flatLow.x, accuracy: 0.2, "\(scene) \(kind)")
                XCTAssertEqual(high.x, flatHigh.x, accuracy: 0.2, "\(scene) \(kind)")
                XCTAssertEqual(low.z, flatLow.z, accuracy: 0.2, "\(scene) \(kind)")
                XCTAssertEqual(high.z, flatHigh.z, accuracy: 0.2, "\(scene) \(kind)")
                XCTAssertEqual(high.y, flatHigh.y, accuracy: 0.12, "\(scene) \(kind)")
            }
        }
    }

    @MainActor
    func testThePaintedLakeKeepsItsFlatHomes() {
        for scene in PlaceBook.sceneOrder {
            for kind in LakeProps.Home.allCases {
                let home = LakeProps.home(kind, in: scene, night: false)
                XCTAssertNotEqual(home.name, "home.built")
                XCTAssertNotNil(home.geometry, "\(scene) \(kind): the flat home is one shape")
            }
        }
    }

    @MainActor
    func testBoatsAreFoldedPaperOnlyInAThreeDimensionalPlace() throws {
        let scene = SCNScene(), boats = LakeBoats(in: scene)
        let flat = try XCTUnwrap(scene.rootNode.childNode(withName: "boat.flat", recursively: true))
        let folded = try XCTUnwrap(scene.rootNode.childNode(withName: "boat.folded", recursively: true))
        XCTAssertFalse(flat.isHidden)
        XCTAssertTrue(folded.isHidden)
        boats.dress(outdoors: true)
        XCTAssertTrue(flat.isHidden)
        XCTAssertFalse(folded.isHidden)
    }
    #endif
}
