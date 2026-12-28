import HeronPlaces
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
