import XCTest
@testable import HeronCore

final class MailResumeTests: XCTestCase {
    func testRefreshRequestsOnlyTheSelectedAccountAndReadsRedactedProgress() async throws {
        StubProtocol.reset { req in
            switch req.path {
            case "/api/oauth/google/accounts/one/sync":
                .init(200, json: #"{"mail_current":false,"emails":null,"events":2}"#)
            case "/api/oauth":
                .init(200, json: #"{"providers":[{"provider":"google","client_configured":true,"read_only":true,"connected":true,"max_accounts":5,"upgrade_pending":false,"accounts":[{"id":"one","connected":true,"needs_sign_in":false,"mail_progress":"2 pages checked, at least 1 more page remains."},{"id":"two","connected":true,"needs_sign_in":false}]}]}"#)
            case "/api/today":
                .init(200, json: #"{"events":[],"due_tasks":[],"open_tasks":0,"heron_tasks":0,"waiting":0,"unconfirmed":0,"new_mail":0,"unread":0,"paused":false,"mail_progress":["2 pages checked, at least 1 more page remains."]}"#)
            default:
                .init(404)
            }
        }
        let endpoint = CoreEndpoint(port: 4242, token: "fixture", backgroundOwner: true, version: "test")
        let client = CoreClient(endpoint: endpoint, session: StubProtocol.session())
        try await client.refreshOAuth(provider: .google, accountID: "one")
        let providers = try await client.oauthProviders()
        let today = try await client.today()
        let accounts = try XCTUnwrap(providers.first?.accounts)
        XCTAssertEqual(accounts.first?.mailProgress, today.mailProgress.first)
        XCTAssertNil(accounts.last?.mailProgress)
        XCTAssertEqual(today.mailProgress, ["2 pages checked, at least 1 more page remains."])
        XCTAssertEqual(StubProtocol.seen.map(\.method), ["POST", "GET", "GET"])
        XCTAssertTrue(StubProtocol.seen.allSatisfy { $0.token == endpoint.token && $0.query == nil })
    }

    func testTheInitialReadMayPauseBetweenPages() throws {
        let signIn = try CoreWire.signInStatus(Data(#"{"status":"added","provider":"google","account_id":"one","first_sync":"pending"}"#.utf8))
        XCTAssertEqual(signIn.firstSync, .pending)
    }
}
