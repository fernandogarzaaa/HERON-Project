import XCTest
@testable import HeronVisit

final class HeronVisitTests: XCTestCase {
    func testVisitCatalogKeepsTheSevenRoomsAndSixFloors() {
        XCTAssertEqual(VisitCatalog.offices.count, 7)
        XCTAssertEqual(VisitCatalog.outdoors.count, 6)
        XCTAssertEqual(VisitCatalog.clean(VisitPlace(kind: .office, id: "attic")), .lake)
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
    }
}
