import HeronPlaces
#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
import simd
#endif
import XCTest
@testable import HeronVisit

final class HeronVisitTests: XCTestCase {
    func testVisitCatalogKeepsTheSevenRoomsAndSixFloors() {
        XCTAssertEqual(VisitCatalog.offices.count, 7)
        XCTAssertEqual(VisitCatalog.outdoors.count, 6)
        XCTAssertEqual(VisitCatalog.clean(VisitPlace(kind: .office, id: "attic")), .lake)
        XCTAssertEqual(VisitCatalog.outdoor("deck")?.finish, .wood)
    }

    func testOutdoorDeckStaysMatteSatinTimber() {
        XCTAssertGreaterThanOrEqual(VisitCatalog.deckRoughness, 0.78)
        XCTAssertLessThanOrEqual(VisitCatalog.deckRoughness, 0.85)
    }

    func testLiveFeedingRequiresANewerTreatInTheSameRoom() {
        let first = VisitRecord(care: VisitCare(lastFedAt: 4, favoriteTreat: "golden-fish", fedCount: 2))
        var next = first
        next.care = next.care.fed(.berryTart, at: 2)
        XCTAssertEqual(VisitSync.newTreat(since: first, in: next), .berryTart)
        XCTAssertNil(VisitSync.newTreat(since: next, in: next))
        XCTAssertNil(VisitSync.newTreat(since: next, in: first))
        next.visit = VisitPlace(kind: .office, id: "loft")
        XCTAssertNil(VisitSync.newTreat(since: first, in: next))
    }

    func testFeedCountsMatchTheServerAtBothLimits() throws {
        let limit = Int(UInt32.max)
        let last = VisitCare(fedCount: limit - 1).fed(.goldenFish, at: 2)
        XCTAssertEqual(last.fedCount, limit)
        let next = last.fed(.berryTart, at: 3)
        XCTAssertEqual(next.fedCount, limit)
        XCTAssertEqual(next.favoriteTreat, "berry-tart")
        XCTAssertEqual(next.lastFedAt, 3)
        XCTAssertEqual(VisitCare(fedCount: -4).fed(.espressoBean, at: 4).fedCount, 1)
        let data = Data(#"{"fedCount":9223372036854775807}"#.utf8)
        let record = try JSONDecoder().decode(VisitRecord.self, from: data)
        XCTAssertEqual(record.fedCount, limit)
        guard record.fedCount == limit else { return }
        XCTAssertEqual(record.care.fed(.goldenFish, at: 5).fedCount, limit)
        XCTAssertEqual(VisitCare(fedCount: Int.max).fed(.goldenFish, at: 5).fedCount, limit)
    }

    func testFeedingAndFinishStayOnTheSharedRecord() {
        var record = VisitRecord()
        record.finish = .ceramic
        record.care = record.care.fed(.goldenFish, at: 3)
        XCTAssertEqual(record.finish, .ceramic)
        XCTAssertEqual(record.fedCount, 1)
        XCTAssertEqual(PBRFinish.allCases.count, 6)
        XCTAssertGreaterThan(PBRFinish.glass.rim, PBRFinish.matte.rim)
        XCTAssertGreaterThanOrEqual(PBRFinish.satin.plumageRoughness, 0.62)
        XCTAssertEqual(PBRFinish.ceramic.plumageRoughness, PBRFinish.ceramic.roughness)
    }

    func testSceneLightingKeepsWarmKeyCoolFillAndGoldenRim() {
        let golden = PlaceAtmosphere.make(hour: .golden, weather: .clear)
        XCTAssertGreaterThan(golden.key.r, golden.key.b)
        XCTAssertGreaterThan(golden.rim.r, golden.rim.b)
        XCTAssertGreaterThan(golden.fill.b, golden.key.b)
        XCTAssertGreaterThan(golden.iblIntensity, 0.8)
        XCTAssertLessThan(PlaceAtmosphere.make(hour: .night, weather: .clear).iblIntensity, golden.iblIntensity)
        XCTAssertGreaterThan(SceneLighting.lampIntensity(golden), 900)
        XCTAssertEqual(SceneLighting.hdri, "kloofendal_48d_partly_cloudy_puresky_1k.hdr")
    }

    #if (os(iOS) || os(macOS)) && canImport(RealityKit)
    @MainActor
    private func directionalLux(_ rig: Entity, normal: SIMD3<Float>, inShade: Bool) -> Float {
        var total: Float = 0
        for entity in rig.children {
            guard let light = entity.components[DirectionalLightComponent.self] else { continue }
            if inShade, entity.components[DirectionalLightComponent.Shadow.self] != nil { continue }
            let towardLight = entity.orientation.act(SIMD3<Float>(0, 0, 1))
            total += light.intensity * max(0, simd_dot(towardLight, normal))
        }
        return total
    }

    @MainActor
    func testFillReachesBothCheeksUnderTheBrim() {
        for hour in PlaceHour.allCases {
            for weather in PlaceWeather.allCases {
                let air = PlaceAtmosphere.make(hour: hour, weather: weather)
                let rig = VisitLighting.rig(air)
                let directional = rig.children.filter { $0.components[DirectionalLightComponent.self] != nil }
                XCTAssertEqual(directional.count, 3)
                XCTAssertEqual(directional.filter { $0.components[DirectionalLightComponent.Shadow.self] != nil }.count, 1)
                for side: Float in [-1, 1] {
                    let cheek = simd_normalize(SIMD3(side * 0.35, -0.18, 0.92))
                    let light = directionalLux(rig, normal: cheek, inShade: true)
                    XCTAssertGreaterThan(light, Float(air.fillIntensity) * 0.6, "\(hour), \(weather), \(side)")
                }
            }
        }
    }

    @MainActor
    func testHighSunKeepsTheCrownWithinHalfAStopOfTheFace() {
        let air = PlaceAtmosphere.make(hour: .morning, weather: .clear)
        let rig = VisitLighting.rig(air)
        let crown = directionalLux(rig, normal: [0, 1, 0], inShade: false)
        let face = directionalLux(rig, normal: [0, 0, 1], inShade: false)
        XCTAssertGreaterThan(crown, face / sqrt(2))
        XCTAssertLessThan(crown, face * sqrt(2))
        XCTAssertLessThan(crown, Float(air.keyIntensity))
    }
    #endif

    func testCameraPresetsKeepHeadroomAndClearTheDressUpSheet() {
        let office = VisitPlace(kind: .office, id: "lakeside")
        let outdoor = VisitPlace(kind: .outdoor, id: "deck")
        let open = SceneLighting.camera(visit: office, typing: false, sheet: false, closeUp: false)
        let sheet = SceneLighting.camera(visit: office, typing: false, sheet: true, closeUp: false)
        let close = SceneLighting.camera(visit: office, typing: false, sheet: false, closeUp: true)
        let typing = SceneLighting.camera(visit: office, typing: true, sheet: false, closeUp: false)
        XCTAssertLessThan(sheet.aim.y, open.aim.y)
        XCTAssertGreaterThan(sheet.eye.z, close.eye.z)
        XCTAssertLessThan(close.fov, open.fov)
        XCTAssertGreaterThan(typing.aim.y, open.aim.y)
        XCTAssertGreaterThanOrEqual(open.fov, 32)
        XCTAssertLessThanOrEqual(open.fov, 42)
        XCTAssertGreaterThan(open.eye.z, 5)
        let floor = SceneLighting.camera(visit: outdoor, typing: false, sheet: false, closeUp: false)
        XCTAssertLessThan(floor.fov, open.fov)
        XCTAssertEqual(SceneLighting.portrait.fov, 32)
        XCTAssertGreaterThan(SceneLighting.portrait.aim.y, 1)
        XCTAssertGreaterThan(SceneLighting.portrait.eye.y, SceneLighting.portrait.aim.y)
    }
}
