#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
import XCTest
@testable import HeronVisit

@MainActor
func sameTexture(_ lhs: TextureResource, _ rhs: TextureResource) -> Bool {
    if #available(macOS 15, iOS 18, *) { return lhs == rhs }
    return lhs === rhs
}

final class VisitResourceTests: XCTestCase {
    @MainActor
    func testVisitsShareTheSculptedMeshButKeepIndependentPosesAndFinishes() throws {
        var dressed = StageWardrobe(finish: .anodized)
        dressed.look.glasses = "round"
        let first = RealityFigure.make(dressed)
        let head = try XCTUnwrap(first.findEntity(named: "head"))
        let rest = head.position
        head.position.y += 0.1

        let second = RealityFigure.make(StageWardrobe(finish: .matte))
        let nextHead = try XCTUnwrap(second.findEntity(named: "head"))
        XCTAssertNotNil(second.findEntity(named: "toeL0"))
        XCTAssertFalse(head === nextHead)
        XCTAssertEqual(nextHead.position, rest)
        XCTAssertNotNil(head.findEntity(named: "glasses:round"))
        XCTAssertNil(nextHead.findEntity(named: "glasses:round"))

        let a = try XCTUnwrap(first.findEntity(named: "body")?.components[ModelComponent.self])
        let b = try XCTUnwrap(second.findEntity(named: "body")?.components[ModelComponent.self])
        XCTAssertTrue(a.mesh === b.mesh)
        let metal = try XCTUnwrap(a.materials.first as? PhysicallyBasedMaterial)
        let matte = try XCTUnwrap(b.materials.first as? PhysicallyBasedMaterial)
        XCTAssertEqual(metal.metallic.scale, PBRFinish.anodized.metallic, accuracy: 0.01)
        XCTAssertEqual(matte.metallic.scale, PBRFinish.matte.metallic, accuracy: 0.01)
    }

    @MainActor
    func testSatinFeathersAndContactShadowSurviveCachedLoads() throws {
        for _ in 0..<2 {
            let figure = RealityFigure.make(StageWardrobe(finish: .satin))
            let body = try XCTUnwrap(figure.findEntity(named: "body")?.components[ModelComponent.self])
            let material = try XCTUnwrap(body.materials.first as? PhysicallyBasedMaterial)
            XCTAssertEqual(material.roughness.scale, 0.62, accuracy: 0.001)
            XCTAssertEqual(material.clearcoat.scale, 0.18, accuracy: 0.001)
            let shadow = try XCTUnwrap(figure.findEntity(named: "contact-shadow") as? ModelEntity)
            let shade = try XCTUnwrap(shadow.model?.materials.first as? UnlitMaterial)
            XCTAssertNotNil(shade.color.texture)
            let size = shadow.visualBounds(relativeTo: figure).extents
            XCTAssertEqual(size.x, 0.78, accuracy: 0.001)
            XCTAssertEqual(size.z, 0.50, accuracy: 0.001)
        }
    }

    @MainActor
    func testOakDeckKeepsTheMatteTimberFinishWithItsTexture() throws {
        let floor = try XCTUnwrap(VisitCatalog.outdoor("deck"))
        let outdoor = RealityOutdoors.floor(floor, night: false)
        let ground = try XCTUnwrap(outdoor.children.first { $0.position.y == -0.04 } as? ModelEntity)
        let wood = try XCTUnwrap(ground.model?.materials.first as? PhysicallyBasedMaterial)
        XCTAssertNotNil(wood.baseColor.texture)
        XCTAssertEqual(wood.roughness.scale, 0.82, accuracy: 0.001)
        XCTAssertEqual(wood.metallic.scale, 0, accuracy: 0.001)
        XCTAssertEqual(wood.specular.scale, 0.22, accuracy: 0.001)
        XCTAssertEqual(wood.clearcoat.scale, 0, accuracy: 0.001)
    }

    @MainActor
    func testDeskPiecesReuseEachMapWithoutSharingTheirMaterial() throws {
        func walnut(_ metallic: Float) -> PhysicallyBasedMaterial {
            RealityOffice.textured(
                albedo: "desk_walnut_albedo.jpg", normal: "desk_walnut_normal.jpg",
                roughness: "desk_walnut_roughness.jpg", metallic: metallic
            )
        }
        let top = walnut(0.02)
        let leg = walnut(0.08)
        func checkMap(_ name: String, _ first: TextureResource?, _ second: TextureResource?) throws {
            let cached = try XCTUnwrap(VisitAssets.texture(name))
            XCTAssertTrue(cached === VisitAssets.texture(name), name)
            XCTAssertTrue(sameTexture(cached, try XCTUnwrap(first)), name)
            XCTAssertTrue(sameTexture(cached, try XCTUnwrap(second)), name)
        }
        try checkMap("desk_walnut_albedo.jpg", top.baseColor.texture?.resource, leg.baseColor.texture?.resource)
        try checkMap("desk_walnut_normal.jpg", top.normal.texture?.resource, leg.normal.texture?.resource)
        try checkMap("desk_walnut_roughness.jpg", top.roughness.texture?.resource, leg.roughness.texture?.resource)
        let color = try XCTUnwrap(top.baseColor.texture?.resource)
        let normal = try XCTUnwrap(top.normal.texture?.resource)
        let roughness = try XCTUnwrap(top.roughness.texture?.resource)
        XCTAssertFalse(sameTexture(color, normal))
        XCTAssertFalse(sameTexture(roughness, normal))
        XCTAssertFalse(sameTexture(color, roughness))
        XCTAssertEqual(top.metallic.scale, 0.02, accuracy: 0.001)
        XCTAssertEqual(leg.metallic.scale, 0.08, accuracy: 0.001)
    }
}
#endif
