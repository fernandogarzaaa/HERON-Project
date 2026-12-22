import XCTest
import HeronCore
@testable import HeronUI

/// The office page in the Mac app: what it may load, how it gets its token, and what it may ask the app to do.
@MainActor
final class OfficeTests: XCTestCase {
    private func endpoint(port: Int = 4242, token: String = "secret") -> CoreEndpoint {
        CoreEndpoint(port: port, token: token, backgroundOwner: true, version: "test")
    }

    func test_theTokenIsNeverInTheAddressAndOnlyReachesTheCoresPage() throws {
        let page = try XCTUnwrap(OfficePage(endpoint(token: "a\"b")))
        XCTAssertEqual(page.url.absoluteString, "http://127.0.0.1:4242/?view=office")
        XCTAssertTrue(page.tokenScript.contains(#""a\"b""#), "the token is quoted")
        XCTAssertTrue(page.tokenScript.contains("location.origin === 'http://127.0.0.1:4242'"))
        XCTAssertNil(OfficePage(endpoint(port: 0)), "there is no page before the core has answered")
    }

    func test_theViewStaysOnTheCoresPage() throws {
        let page = try XCTUnwrap(OfficePage(endpoint()))
        XCTAssertTrue(page.allows(page.url))
        for other in ["https://example.com/", "http://127.0.0.1:4243/", "http://localhost:4242/", "file:///etc/hosts"] {
            XCTAssertFalse(page.allows(URL(string: other)), other)
        }
        XCTAssertFalse(page.allows(nil))
    }

    func test_onlyTheTwoKnownRequestsAreUnderstood() {
        XCTAssertEqual(OfficeRequest(["open": "s1", "team": true] as [String: Any]), .open(session: "s1", isTeam: true))
        XCTAssertEqual(OfficeRequest(["open": "s1"]), .open(session: "s1", isTeam: false))
        XCTAssertEqual(OfficeRequest(["talk": "a1"]), .talk(agent: "a1"))
        XCTAssertNil(OfficeRequest(["open": ""]))
        XCTAssertNil(OfficeRequest(["open": 3]))
        XCTAssertNil(OfficeRequest("open"))
    }

    func test_goingAnywhereElseClosesTheOffice() async {
        let model = AppModel(client: PreviewCoreClient(), preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.showsOffice = true
        model.go(.agents)
        XCTAssertFalse(model.showsOffice)
        model.showsOffice = true
        await model.answerOffice(.talk(agent: NamedAgent.defaultID))
        XCTAssertFalse(model.showsOffice)
        XCTAssertEqual(model.selection, .chat)
        XCTAssertEqual(model.chat.selectedAgentID, NamedAgent.defaultID)
    }
}
