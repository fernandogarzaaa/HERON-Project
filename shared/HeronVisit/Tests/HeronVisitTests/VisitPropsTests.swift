#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronVisit
import RealityKit
import XCTest

final class VisitPropsTests: XCTestCase {
    @MainActor
    func testSteamKeepsItsSpacingAcrossSeveralWrapsAndAPauseWithoutAPlane() async {
        let root = Entity()
        let steam = Entity()
        steam.name = "mug-steam"
        root.addChild(steam)
        let heights: [Float] = [0.86, 0.882, 0.904]
        let wisps = heights.map { height in
            let wisp = Entity()
            wisp.name = "steam"
            wisp.position.y = height
            steam.addChild(wisp)
            return wisp
        }
        var props = VisitProps(in: root)
        for _ in 0..<389 { _ = props.advance(0.05, still: false) }
        _ = props.advance(10, still: false)

        XCTAssertEqual(wisps[0].position.y, 0.9125, accuracy: 0.00001)
        XCTAssertEqual(wisps[1].position.y, 0.9345, accuracy: 0.00001)
        XCTAssertEqual(wisps[2].position.y, 0.8665, accuracy: 0.00001)
    }
}
#endif
