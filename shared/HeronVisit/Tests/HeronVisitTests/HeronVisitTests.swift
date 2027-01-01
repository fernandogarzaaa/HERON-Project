import HeronPlaces
#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
#endif
import simd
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
        XCTAssertLessThan(typing.aim.y, open.aim.y)
        XCTAssertGreaterThanOrEqual(open.fov, 32)
        XCTAssertLessThanOrEqual(open.fov, 42)
        XCTAssertGreaterThan(open.eye.z, 5)
        let floor = SceneLighting.camera(visit: outdoor, typing: false, sheet: false, closeUp: false)
        XCTAssertLessThan(floor.fov, open.fov)
        XCTAssertEqual(SceneLighting.portrait.fov, 32)
        XCTAssertGreaterThan(SceneLighting.portrait.aim.y, 1)
        XCTAssertGreaterThan(SceneLighting.portrait.eye.y, SceneLighting.portrait.aim.y)
    }

    /// How far down a tall screen a point of the stage lands: 0 is the top edge, 1 the bottom.
    private func down(_ point: SIMD3<Float>, in shot: CameraPreset) -> Float {
        let forward = simd_normalize(shot.aim - shot.eye)
        let right = simd_normalize(simd_cross(forward, SIMD3<Float>(0, 1, 0)))
        let up = simd_cross(right, forward)
        let to = point - shot.eye
        return 0.5 - simd_dot(to, up) / simd_dot(to, forward) / (2 * tan(shot.fov * .pi / 360))
    }

    func testFiveAgentsAreSeenSideBySideBelowTheNotice() throws {
        // An iPhone 17: the notice of unrestricted mode ends a quarter down, the cards begin at three quarters.
        let aspect: Float = 393 / 852
        func across(_ point: SIMD3<Float>, in shot: CameraPreset) -> Float {
            let forward = simd_normalize(shot.aim - shot.eye), to = point - shot.eye
            let right = simd_normalize(simd_cross(forward, SIMD3<Float>(0, 1, 0)))
            return 0.5 + simd_dot(to, right) / simd_dot(to, forward) / (2 * tan(shot.fov * .pi / 360) * aspect)
        }
        // In the office everyone has a desk instead.
        XCTAssertTrue(VisitCrowd.spots(.office).isEmpty)
        for (visit, stand) in [(VisitPlace(kind: .outdoor, id: "deck"), SIMD3<Float>(0, 0, 0.35))] {
            let all = [stand] + VisitCrowd.spots(visit.kind).map(\.at)
            XCTAssertEqual(all.count, VisitCrowd.most + 1)
            let shot = SceneLighting.camera(visit: visit, typing: false, sheet: false, closeUp: false, crowd: .everyone)
            let heads = all.map { SIMD2(across($0 + SIMD3(0, 1.05, 0), in: shot), down($0 + SIMD3(0, 1.05, 0), in: shot)) }
            for (i, at) in all.enumerated() {
                XCTAssertGreaterThan(down(at + SIMD3(0, 1.3, 0), in: shot), 0.28, visit.id)
                XCTAssertLessThan(down(at, in: shot), 0.72, visit.id)
                XCTAssertGreaterThan(across(at - SIMD3(0.4, -0.6, 0), in: shot), 0, visit.id)
                XCTAssertLessThan(across(at + SIMD3(0.4, 0.6, 0), in: shot), 1, visit.id)
                for j in 0..<i {
                    let apart = (heads[i] - heads[j]) * SIMD2(393, 852)
                    XCTAssertGreaterThan(simd_length(apart), 52, "\(visit.id) \(i) \(j)")
                }
            }
            // Above a sheet everyone is in the upper half, and so is the one the sheet is about.
            let sheet = SceneLighting.camera(visit: visit, typing: false, sheet: true, closeUp: false, crowd: .everyone)
            for at in all { XCTAssertLessThan(down(at + SIMD3(0, 0.7, 0), in: sheet), 0.45, visit.id) }
            for spot in VisitCrowd.spots(visit.kind) {
                let one = SceneLighting.camera(visit: visit, typing: false, sheet: true, closeUp: false, crowd: .guest(spot))
                XCTAssertEqual(across(spot.at + SIMD3(0, 1, 0), in: one), 0.5, accuracy: 0.1, visit.id)
                XCTAssertGreaterThan(down(spot.at + SIMD3(0, 1.3, 0), in: one), 0.1, visit.id)
                XCTAssertLessThan(down(spot.at + SIMD3(0, 0.9, 0), in: one), 0.45, visit.id)
            }
            // A call is about the one who talks.
            XCTAssertEqual(SceneLighting.camera(visit: visit, typing: false, sheet: false, closeUp: false, call: true, crowd: .everyone),
                           SceneLighting.camera(visit: visit, typing: false, sheet: false, closeUp: false, call: true))
        }
    }

    func testWhoeverStandsOnAFloorKeepsTheSpot() {
        let first = VisitCrowd.seats(["a", "b", "c"], kept: [:])
        XCTAssertEqual(first, ["a": 0, "b": 1, "c": 2])
        let next = VisitCrowd.seats(["d", "c", "b"], kept: first)
        XCTAssertEqual(next, ["d": 0, "b": 1, "c": 2])
        XCTAssertEqual(VisitCrowd.seats(["a", "b", "c", "d", "e"], kept: [:]).count, VisitCrowd.most)
        XCTAssertTrue(VisitCrowd.seats([], kept: next).isEmpty)
    }

    func testTheFaceStaysAboveTheKeyboardAndTheCallCard() {
        // Where the figure stands, and how high its eyes and the tip of its crest are there.
        let stages: [(VisitPlace, SIMD3<Float>, Float, Float)] = [
            (VisitPlace(kind: .office, id: "lakeside"), SIMD3(0.02, 0, 1.28), 1.0, 1.37),
            (VisitPlace(kind: .outdoor, id: "deck"), SIMD3(0, 0, 0.35), 0.92, 1.28),
        ]
        for (visit, stand, eyes, crest) in stages {
            let open = SceneLighting.camera(visit: visit, typing: false, sheet: false, closeUp: false)
            // The keyboard and the field cover the lower half of a small phone. The feet stay above them outdoors.
            let typing = SceneLighting.camera(visit: visit, typing: true, sheet: false, closeUp: false)
            XCTAssertLessThan(down(stand + SIMD3(0, eyes, 0), in: typing), 0.3, visit.id)
            XCTAssertGreaterThan(down(stand + SIMD3(0, crest, 0), in: typing), 0.08, visit.id)
            XCTAssertLessThan(down(stand, in: typing), 0.58, visit.id)
            // On a call the name ends a tenth down the screen, and a card begins a third down.
            let call = SceneLighting.camera(visit: visit, typing: false, sheet: false, closeUp: false, call: true)
            XCTAssertLessThan(down(stand + SIMD3(0, eyes, 0), in: call), 0.3, visit.id)
            XCTAssertGreaterThan(down(stand + SIMD3(0, crest, 0), in: call), 0.09, visit.id)
            XCTAssertLessThan(simd_distance(call.eye, stand), simd_distance(open.eye, stand), visit.id)
            // A call wins over the keyboard and a sheet: its screen covers both.
            XCTAssertEqual(SceneLighting.camera(visit: visit, typing: true, sheet: true, closeUp: true, call: true), call, visit.id)
        }
    }
}
