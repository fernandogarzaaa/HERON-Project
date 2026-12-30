import XCTest
import HeronCore

final class FeatureTourEvidenceTests: XCTestCase {
    func testAggregateMailAndCalendarAccessCannotIdentifyIndividualConnections() throws {
        let base = Data(#"{"workspace":"/w","mode":"ask","rule_notices":[],"allow_unattended_subscription":false}"#.utf8)
        let sources = Data(#"{"email":{"connected":true},"calendar":{"connected":true,"ics_connected":false}}"#.utf8)
        let settings = try CoreWire.settings(base, sources: sources)
        XCTAssertEqual(settings.connections.first { $0.id == "email" }?.connectionReported, false)
        XCTAssertEqual(settings.connections.first { $0.id == "calendar" }?.connectionReported, true)
        XCTAssertEqual(settings.connections.first { $0.id == "calendar" }?.connected, false)
    }

    func testMissingOrMalformedFlagsAreDistinctFromReportedOff() throws {
        let base = #""workspace":"/w","mode":"ask","rule_notices":[],"allow_unattended_subscription":false"#
        let legacy = Data(("{" + base + "}").utf8)
        var missing = try CoreWire.settings(legacy, sources: Data(#"{"documents":{},"computer":{"connected":false}}"#.utf8))
        XCTAssertEqual(missing.unreported, [.awareness, .readRepliesAloud, .agentLink, .keepWorking, .unrestricted])
        XCTAssertEqual(missing.connections.first { $0.id == "documents" }?.connectionReported, false)
        XCTAssertEqual(missing.connections.first { $0.id == "computer" }?.connectionReported, true)
        XCTAssertFalse(missing.awareness)
        missing.awareness = true
        missing.unrestricted = false
        XCTAssertFalse(missing.unreported.contains(.awareness))
        XCTAssertFalse(missing.unreported.contains(.unrestricted))
        let malformed = try CoreWire.settings(legacy, awareness: Data(#"{"enabled":"no"}"#.utf8))
        XCTAssertTrue(malformed.unreported.contains(.awareness))
        let explicit = Data(("{" + base + #","read_replies_aloud":false,"agent_link":false,"keep_working":false,"unrestricted":false}"#).utf8)
        let off = try CoreWire.settings(explicit, awareness: Data(#"{"enabled":false}"#.utf8))
        XCTAssertTrue(off.unreported.isEmpty)
        XCTAssertFalse(off.awareness)
        XCTAssertFalse(off.agentLink)
        XCTAssertFalse(off.readRepliesAloud)
        XCTAssertFalse(off.keepWorking)
        XCTAssertFalse(off.unrestricted)
    }
}
