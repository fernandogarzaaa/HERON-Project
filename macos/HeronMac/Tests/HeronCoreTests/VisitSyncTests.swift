import XCTest
import HeronVisit
@testable import HeronCore

final class VisitSyncTests: XCTestCase {
    func test_visitHasRoutesOfItsOwn() {
        XCTAssertEqual(OfficeRequest.visit.wire.path, "/visit")
        XCTAssertEqual(OfficeRequest.visit.wire.method, "GET")
        XCTAssertEqual(OfficeRequest.feed(treat: "golden-fish", at: 4).wire.path, "/visit/feed")
        XCTAssertEqual(OfficeRequest.feed(treat: "berry-tart", at: 9).wire.method, "POST")
        let data = try! JSONEncoder().encode(VisitRecord(visit: VisitPlace(kind: .office, id: "loft"), finish: .ceramic))
        XCTAssertEqual(OfficeRequest.keepVisit(data).wire.path, "/visit")
        XCTAssertEqual(OfficeRequest.keepVisit(data).wire.method, "POST")
        for change: VisitChange in [.travel, .finish] {
            let request = OfficeRequest.keepVisit(data, change: change).wire
            guard case .object(let body) = request.body else { return XCTFail("Missing visit") }
            XCTAssertEqual(body["change"], .string(change.rawValue))
            XCTAssertNotNil(body["visit"])
        }
    }

    func test_visitChangedIsReadFromTheEventStream() throws {
        let events = try CoreWire.events(jsonLines: #"{"seq":4,"type":"visit_changed"}"#)
        XCTAssertEqual(events.map(\.kind), [.visitChanged])
    }
}
