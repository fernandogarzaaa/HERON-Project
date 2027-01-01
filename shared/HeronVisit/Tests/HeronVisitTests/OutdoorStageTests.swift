#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronVisit
import RealityKit
import simd
import XCTest

final class OutdoorStageTests: XCTestCase {
    @MainActor
    func testTravelUsesDryGroundAwayFromTheWaterfront() throws {
        for floor in VisitCatalog.outdoors {
            let scene = RealityOutdoors.floor(floor, night: false)
            let ground = try XCTUnwrap(scene.children.first { $0.position.y == -0.04 }, floor.id)
            let bounds = ground.visualBounds(relativeTo: scene)
            XCTAssertEqual(bounds.max.y, 0, accuracy: 0.001, floor.id)
            let surface = try XCTUnwrap(ground.components[ModelComponent.self]?.materials.first as? PhysicallyBasedMaterial)
            let water = scene.findEntity(named: "lake")
            if floor.id == "terrace" || floor.id == "deck" {
                let water = try XCTUnwrap(water, floor.id)
                let lake = water.visualBounds(relativeTo: scene)
                let material = try XCTUnwrap(water.components[ModelComponent.self]?.materials.first as? PhysicallyBasedMaterial)
                XCTAssertNotNil(material.baseColor.texture, floor.id)
                let shore = try XCTUnwrap(scene.findEntity(named: "ridge-0")).visualBounds(relativeTo: scene)
                XCTAssertLessThan(lake.min.z, shore.min.z, floor.id)
                XCTAssertLessThan(shore.min.y, lake.min.y, floor.id)
                XCTAssertGreaterThan(shore.max.y, lake.max.y, floor.id)
                XCTAssertLessThan(lake.max.y, 0)
                XCTAssertLessThan(lake.min.z, bounds.min.z)
                XCTAssertGreaterThanOrEqual(lake.max.z, bounds.min.z)
                XCTAssertNotNil(surface.normal.texture, floor.id)
            } else {
                XCTAssertNil(water, floor.id)
                XCTAssertEqual(surface.roughness.scale, floor.finish.roughness, accuracy: 0.001, floor.id)
                XCTAssertEqual(surface.clearcoat.scale, floor.finish.clearcoat, accuracy: 0.001, floor.id)
            }
            XCTAssertNotNil(surface.baseColor.texture, floor.id)
        }
    }

    @MainActor
    func testWaterfrontGroveStaysNearTheLakeAndFramesTheActor() throws {
        for floor in VisitCatalog.outdoors where floor.id == "terrace" || floor.id == "deck" {
            let scene = RealityOutdoors.floor(floor, night: false)
            let lake = try XCTUnwrap(scene.findEntity(named: "lake")).visualBounds(relativeTo: scene)
            let grove = try XCTUnwrap(scene.findEntity(named: "shore-grove"))
            let bounds = grove.visualBounds(relativeTo: scene)
            XCTAssertLessThan(bounds.max.y - lake.max.y, 0.85, floor.id)
            let visit = VisitPlace(kind: .outdoor, id: floor.id)
            let camera = SceneLighting.camera(visit: visit, typing: false, sheet: false, closeUp: false)
            let mesh = try XCTUnwrap(grove.components[ModelComponent.self]?.mesh)
            var offsets: [Float] = []
            for model in mesh.contents.models {
                for part in model.parts {
                    for vertex in part.positions {
                        let p = grove.convert(position: vertex, to: scene)
                        let fraction = (camera.aim.z - camera.eye.z) / (p.z - camera.eye.z)
                        offsets.append(camera.eye.x + fraction * (p.x - camera.eye.x) - camera.aim.x)
                    }
                }
            }
            XCTAssertLessThan(try XCTUnwrap(offsets.min()), -0.38, floor.id)
            XCTAssertGreaterThan(try XCTUnwrap(offsets.max()), 0.38, floor.id)
            XCTAssertGreaterThan(try XCTUnwrap(offsets.map { abs($0) }.min()), 0.38, floor.id)
        }
    }

    @MainActor
    func testGroundTexturesRepeatAtWalkingScaleUnderTheActor() throws {
        for floor in VisitCatalog.outdoors {
            let scene = RealityOutdoors.floor(floor, night: false)
            let ground = try XCTUnwrap(scene.children.first { $0.position.y == -0.04 }, floor.id)
            let mesh = try XCTUnwrap(ground.components[ModelComponent.self]?.mesh)
            var area: Float = 0
            var textureArea: Float = 0
            for model in mesh.contents.models {
                for part in model.parts {
                    let p = Array(part.positions)
                    let uv = Array(try XCTUnwrap(part.textureCoordinates))
                    let indices = part.triangleIndices?.map { Int($0) } ?? Array(p.indices)
                    guard uv.count == p.count, indices.count.isMultiple(of: 3),
                          indices.allSatisfy({ p.indices.contains($0) }) else {
                        return XCTFail("Invalid floor mesh in \(floor.id)")
                    }
                    for i in stride(from: 0, to: indices.count, by: 3) {
                        let a = indices[i], b = indices[i + 1], c = indices[i + 2]
                        let up = simd_cross(p[b] - p[a], p[c] - p[a]).y
                        guard up > 0 else { continue }
                        let u = uv[b] - uv[a], v = uv[c] - uv[a]
                        area += up / 2
                        textureArea += abs(u.x * v.y - u.y * v.x) / 2
                    }
                }
            }
            XCTAssertGreaterThan(area, 4, floor.id)
            XCTAssertGreaterThan(textureArea, area / 16, "A single map spans over four metres in \(floor.id)")
        }
    }

    @MainActor
    func testSkyFacesEveryCameraAboveTheHillsAndChangesAfterDark() throws {
        for floor in VisitCatalog.outdoors {
            let visit = VisitPlace(kind: .outdoor, id: floor.id)
            var day: VisitTint?
            for night in [false, true] {
                let scene = RealityOutdoors.floor(floor, night: night)
                let sky = try XCTUnwrap(scene.children.first {
                    $0.visualBounds(relativeTo: scene).max.y > 8 &&
                    $0.components[ModelComponent.self]?.materials.first is UnlitMaterial
                }, floor.id)
                let model = try XCTUnwrap(sky.components[ModelComponent.self])
                XCTAssertGreaterThan(simd_determinant(sky.transformMatrix(relativeTo: scene)), 0, floor.id)
                let skyMaterial = try XCTUnwrap(model.materials.first as? UnlitMaterial)
                XCTAssertNotNil(skyMaterial.color.texture, floor.id)
                if night {
                    XCTAssertNotEqual(try XCTUnwrap(day), skyMaterial.color.tint, floor.id)
                } else {
                    day = skyMaterial.color.tint
                }
                for (typing, sheet, close) in [(false, false, false), (true, false, false),
                                               (false, true, false), (false, false, true)] {
                    let camera = SceneLighting.camera(visit: visit, typing: typing, sheet: sheet, closeUp: close)
                    let forward = simd_normalize(camera.aim - camera.eye)
                    let right = simd_normalize(simd_cross(forward, SIMD3<Float>(0, 1, 0)))
                    let up = simd_cross(right, forward)
                    let half = tan(camera.fov * .pi / 360)
                    for edge: Float in [-2, 0, 2] {
                        let ray = forward + (up + right * edge) * half
                        XCTAssertTrue(hitsSky(sky, root: scene, eye: camera.eye, ray: ray), floor.id)
                    }
                }
            }
        }
    }

    @MainActor
    private func hitsSky(_ sky: Entity, root: Entity, eye: SIMD3<Float>, ray: SIMD3<Float>) -> Bool {
        guard let mesh = sky.components[ModelComponent.self]?.mesh else { return false }
        for model in mesh.contents.models {
            for part in model.parts {
                let points = Array(part.positions).map { sky.convert(position: $0, to: root) }
                let ix = part.triangleIndices?.map { Int($0) } ?? Array(points.indices)
                guard ix.count.isMultiple(of: 3), ix.allSatisfy({ points.indices.contains($0) }) else { return false }
                for i in stride(from: 0, to: ix.count, by: 3) {
                    let a = points[ix[i]], b = points[ix[i + 1]], c = points[ix[i + 2]]
                    let ab = b - a, ac = c - a
                    let p = simd_cross(ray, ac)
                    let facing = simd_dot(ab, p)
                    guard facing > 0 else { continue }
                    let q = simd_cross(eye - a, ab)
                    let u = simd_dot(eye - a, p) / facing
                    let v = simd_dot(ray, q) / facing
                    let depth = simd_dot(ac, q) / facing
                    if u >= -0.0001 && v >= -0.0001 && u + v <= 1.0001 && depth > 0 && depth < 24 {
                        return true
                    }
                }
            }
        }
        return false
    }
}
#endif
