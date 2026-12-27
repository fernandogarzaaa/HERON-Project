import XCTest
@testable import HeronVisit

final class HeronVisitTests: XCTestCase {
    func testVisitCatalogKeepsTheSevenRoomsAndSixFloors() {
        XCTAssertEqual(VisitCatalog.offices.count, 7)
        XCTAssertEqual(VisitCatalog.outdoors.count, 6)
        XCTAssertEqual(VisitCatalog.clean(VisitPlace(kind: .office, id: "attic")), .lake)
    }

    func testFeedingAndFinishStayOnTheSharedRecord() {
        var record = VisitRecord()
        record.finish = .ceramic
        record.care = record.care.fed(.goldenFish, at: 3)
        XCTAssertEqual(record.finish, .ceramic)
        XCTAssertEqual(record.fedCount, 1)
        XCTAssertEqual(PBRFinish.allCases.count, 6)
        XCTAssertGreaterThan(PBRFinish.glass.rim, PBRFinish.matte.rim)
    }
}
