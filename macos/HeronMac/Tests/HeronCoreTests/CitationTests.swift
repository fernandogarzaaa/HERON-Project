import HeronInspector
import XCTest
@testable import HeronCore

final class CitationTests: XCTestCase {
    func testOnlyVerifiedTextIsVisibleAndTheMovedLocationComesFromTheCheck() throws {
        let wire = FilesRequest.citation(session: "terms", mark: 4).wire
        XCTAssertEqual(wire.path, "/files/citation")
        XCTAssertEqual(wire.method, "POST")
        XCTAssertEqual(wire.body?["mark"] as? Int, 4)
        XCTAssertEqual(wire.body?["session_id"] as? String, "terms")
        XCTAssertEqual(wire.body?.count, 2)
        let data = Data(#"{"status":"moved","quote":"Renew in March","place":"line 4"}"#.utf8)
        let read = try JSONDecoder().decode(CheckedCitation.self, from: data)
        XCTAssertEqual(read, .moved(place: "line 4", quote: "Renew in March"))
        XCTAssertEqual(read.quote, "Renew in March")
        for state in ["changed", "missing", "unavailable"] {
            let raw = Data(#"{"status":"\#(state)","quote":"Do not show this."}"#.utf8)
            XCTAssertNil(try JSONDecoder().decode(CheckedCitation.self, from: raw).quote)
        }
    }
}
