#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import Metal
import RealityKit
import simd
import XCTest
@testable import HeronVisit

final class OfficePropHitTests: XCTestCase {
    @MainActor
    func testVisitCameraPicksEachPropAndMissesTheGapUnderTheDesk() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("RealityKit requires Metal") }
        #if os(iOS)
        let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        #else
        let view = ARView(frame: .zero)
        #endif
        let visit = VisitPlace(kind: .office, id: "lakeside")
        let room = RealityOffice.interactiveRoom(style: visit.id, night: false)
        let anchor = AnchorEntity(world: .zero)
        anchor.addChild(room)
        let eye = VisitLighting.camera(visit: visit, typing: false, sheet: false, closeUp: false).eye
        let desk = try XCTUnwrap(room.findEntity(named: "hero-desk"))

        @MainActor func ray(to point: SIMD3<Float>, on entity: Entity) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
            (eye, simd_normalize(entity.convert(position: point, to: anchor) - eye))
        }

        let mugRay = ray(to: [0.10, 0.76, 0.14], on: desk)
        let decoration = Entity()
        decoration.name = "lamp"
        decoration.position = eye + mugRay.direction
        decoration.components.set(CollisionComponent(shapes: [.generateBox(size: SIMD3(repeating: 0.1))]))
        anchor.addChild(decoration)
        let scene = view.scene
        scene.addAnchor(anchor)
        XCTAssertEqual(RealityOffice.propAction(in: scene, along: ray(to: [-0.14, 0.66, 0.22], on: desk)), .newChat)
        XCTAssertEqual(RealityOffice.propAction(in: scene, along: ray(to: [-0.34, 0.78, -0.08], on: desk)), .newChat)
        XCTAssertEqual(RealityOffice.propAction(in: scene, along: mugRay), .takeBreak)
        let glow = try XCTUnwrap(desk.findEntity(named: "lamp-glow"))
        for lit in [true, false] {
            XCTAssertEqual(RealityOffice.propAction(in: scene, along: ray(to: [0.30, 0.96, -0.12], on: desk)), .lamp)
            XCTAssertEqual(glow.isEnabled, lit)
        }
        let paper = try XCTUnwrap(desk.findEntity(named: "newspaper"))
        XCTAssertEqual(RealityOffice.propAction(in: scene, along: ray(to: [0, 0.01, 0], on: paper)), .morningBriefing)
        let letter = try XCTUnwrap(desk.findEntity(named: "folded-paper"))
        let center = letter.visualBounds(relativeTo: letter).center
        XCTAssertEqual(RealityOffice.propAction(in: scene, along: ray(to: center, on: letter)), .inbox)
        XCTAssertNil(RealityOffice.propAction(in: scene, along: ray(to: [0, 0.28, 0.24], on: desk)))

        let dressing = try XCTUnwrap(room.findEntity(named: "dressing"))
        let cards = dressing.children.filter { $0.name == "task-card" }
        XCTAssertEqual(cards.count, 3)
        for card in cards {
            XCTAssertEqual(RealityOffice.propAction(in: scene, along: ray(to: .zero, on: card)), .schedules)
        }
    }
}
#endif
