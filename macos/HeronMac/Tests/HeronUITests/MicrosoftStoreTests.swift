import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class MicrosoftStoreTests: XCTestCase {
    private func makeClient() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
    }

    private nonisolated static let list = Data(#"""
    {"client_ready":true,"max_accounts":5,
     "parts":[{"id":"chats","title":"Teams chats","about":"Read.","work_only":true,"approval":"usually","permissions":["Chat.Read"]},
              {"id":"shared_files","title":"SharePoint and shared files","about":"Find.","work_only":true,"approval":"usually","permissions":["Files.Read.All"]},
              {"id":"files","title":"OneDrive","about":"Find.","work_only":false,"approval":"rarely","permissions":["Files.Read"]}],
     "accounts":[{"id":"a","label":"chris@example.com","personal":false,"parts":["chats","shared_files"],"look":false,"notice":false,"signed_out":false},
                 {"id":"b","label":"chris@example.com","personal":true,"parts":["files"],"look":true,"notice":false,"signed_out":true}]}
    """#.utf8)

    func test_eachRequestNamesItsRouteAndBody() {
        XCTAssertEqual(MicrosoftRequest.disconnect("a/b").wire.path, "/microsoft/accounts/a%2Fb")
        XCTAssertEqual(MicrosoftRequest.signIn(parts: ["chats"], account: nil).wire.body, .object(["parts": .array([.string("chats")])]))
        XCTAssertEqual(MicrosoftRequest.switches(account: "a", look: true, notice: nil).wire.body, .object(["look": .bool(true)]), "only what changed is sent")
    }

    func test_workAndPersonalAccountsAreToldApart() async {
        let client = makeClient()
        client.interceptMicrosoft { _ in Self.list }
        let store = MicrosoftStore(client: client)
        await store.load()
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.list.accounts.map(\.kind), ["Work or school", "Personal"])
        XCTAssertEqual(store.titles(store.list.accounts[0]), "Teams chats, SharePoint and shared files")
        XCTAssertEqual(store.parts(personal: true).map(\.id), ["files"])
        XCTAssertEqual(store.parts(personal: false).count, 3)
    }

    func test_aSignInWaitsForTheBrowserAndSaysWhatWasLeftOut() async {
        let client = makeClient()
        client.interceptMicrosoft { request in
            switch request {
            case .signIn: return Data(#"{"attempt":"x","authorization_url":"https://login.example/a","expires_in_seconds":600}"#.utf8)
            case .attempt: return Data(#"{"status":"done","account":"a","message":"Microsoft did not allow: Teams chats."}"#.utf8)
            default: return Self.list
            }
        }
        let store = MicrosoftStore(client: client)
        store.pollInterval = .milliseconds(1)
        var opened: [URL] = []
        await store.signIn(parts: ["chats"]) { opened.append($0); return true }.value
        XCTAssertEqual(opened.map(\.absoluteString), ["https://login.example/a"])
        XCTAssertEqual(store.note, "Microsoft did not allow: Teams chats.")
        XCTAssertNil(store.problem)
        XCTAssertFalse(store.waiting)
        XCTAssertEqual(store.list.accounts.count, 2)
    }

    func test_theMessageForAnAdministratorStaysOnlyWhenOneMayBeNeeded() async {
        for (needs, personal) in [(true, false), (false, false), (true, true)] {
            let client = makeClient()
            let text = personal ? "null" : "\"Hello\""
            client.interceptMicrosoft { request in
                switch request {
                case let .signIn(_, _, sent):
                    XCTAssertEqual(sent, personal)
                    return Data(#"{"attempt":"x","authorization_url":"https://login.example/a","admin_message":\#(text)}"#.utf8)
                case .attempt: return Data(#"{"status":"failed","message":"No.","needs_admin":\#(needs)}"#.utf8)
                default: return Self.list
                }
            }
            let store = MicrosoftStore(client: client)
            store.pollInterval = .milliseconds(1)
            await store.signIn(parts: ["files"], personal: personal) { _ in true }.value
            XCTAssertEqual(store.problem, "No.")
            XCTAssertEqual(store.adminMessage, needs && !personal ? "Hello" : nil)
            store.cancel()
            XCTAssertNil(store.adminMessage)
        }
    }

    func test_onlyASecurePageIsOpened() async {
        let client = makeClient()
        client.interceptMicrosoft { _ in Data(#"{"attempt":"x","authorization_url":"file:///etc/passwd"}"#.utf8) }
        let store = MicrosoftStore(client: client)
        await store.signIn(parts: ["files"]) { _ in XCTFail("opened"); return true }.value
        XCTAssertNotNil(store.problem)
    }
}
