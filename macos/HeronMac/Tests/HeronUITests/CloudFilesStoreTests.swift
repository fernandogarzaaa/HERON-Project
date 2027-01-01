import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class CloudFilesStoreTests: XCTestCase {
    private let authorization = URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize?scope=openid+email+Files.Read")!
    private let driveAuthorization = URL(string: "https://accounts.google.com/o/oauth2/v2/auth?scope=openid+email+https%3A%2F%2Fwww.googleapis.com%2Fauth%2Fdrive.metadata.readonly")!
    private let original = URL(string: "https://example-my.sharepoint.com/personal/demo/Documents/Q4.docx")!

    private func page() throws -> CloudFilesResponse {
        let json = #"{"status":"page","files":[{"id":"one","name":"Q4.docx","folder":false}],"cursor":"next","incomplete":false}"#
        return try JSONDecoder().decode(CloudFilesResponse.self, from: Data(json.utf8))
    }

    private func signedIn(_ opener: URLOpener, read: @escaping CloudFilesStore.Send) async -> CloudFilesStore {
        let store = CloudFilesStore { [authorization] request in
            switch request {
            case .begin: return .authorize(session: "session", url: authorization)
            case .status: return .ready(label: "Account", expiresIn: 900)
            case .disconnect: return .closed
            case .cancel: return .cancelled
            default: return try await read(request)
            }
        }
        store.consent = true
        store.connect(opener)
        await store.operation?.value
        XCTAssertEqual(store.phase, .ready("Account"))
        return store
    }

    func testConsentIsSeparateAndTypingNeverSearchesOrOpensTheOriginal() async throws {
        let browser = URLOpener()
        let opener = URLOpener { browser.open($0) }
        let page = try page()
        var requests: [CloudFilesRequest] = []
        let store = CloudFilesStore { [authorization, original] request in
            requests.append(request)
            switch request {
            case .begin: return .authorize(session: "session", url: authorization)
            case .status: return .ready(label: "Example", expiresIn: 60)
            case .search: return page
            case .more: return .page(files: [], cursor: nil, incomplete: true)
            case .open: return .original(original)
            case .cancel: return .cancelled
            case .disconnect: return .closed
            }
        }
        store.connect(opener)
        store.consent = true
        store.clientID = "different desktop client"
        store.connect(opener)
        XCTAssertTrue(requests.isEmpty)
        store.consent = true
        store.connect(opener)
        await store.operation?.value
        XCTAssertEqual(requests, [.begin(provider: .microsoft, clientID: "different desktop client", consent: true),
                                  .status(session: "session")])
        XCTAssertEqual(browser.recorded, [authorization])
        store.query = " "
        store.search()
        store.query = "Q4"
        XCTAssertEqual(requests.count, 2)
        store.search()
        await store.operation?.value
        XCTAssertEqual(store.files.map(\.name), ["Q4.docx"])
        XCTAssertEqual(store.cursor, "next")
        XCTAssertEqual(browser.recorded, [authorization])
        let file = try XCTUnwrap(store.files.first)
        store.more()
        await store.operation?.value
        XCTAssertTrue(store.incomplete)
        XCTAssertNil(store.cursor)
        XCTAssertEqual(store.files, [file])
        store.open(file, using: opener)
        await store.operation?.value
        XCTAssertEqual(browser.recorded, [authorization, original])
        XCTAssertTrue(opener.recorded.isEmpty)
        store.query = "changed"
        store.open(file, using: opener)
        XCTAssertTrue(store.files.isEmpty)
        XCTAssertEqual(browser.recorded.count, 2)
        store.choose(.google)
        await store.operation?.value
        XCTAssertEqual(requests.last, .disconnect(session: "session"))
        XCTAssertEqual(store.phase, .setup)
        XCTAssertEqual(store.clientID, "")
        XCTAssertEqual(store.query, "")
        XCTAssertFalse(store.consent)
        store.clientID = "google desktop client"
        store.clientSecret = "made-up"
        store.consent = true
        store.connect(opener)
        XCTAssertEqual(store.clientSecret, "", "sent once, then cleared")
        await store.operation?.value
        XCTAssertTrue(requests.contains(.begin(provider: .google, clientID: "google desktop client", clientSecret: "made-up", consent: true)))
    }

    func testExpiredPageNeedsAnExplicitRetryAndRevocationClearsAllResults() async throws {
        let opener = URLOpener { _ in true }
        let page = try page()
        var searches = 0
        let store = await signedIn(opener) { request in
            switch request {
            case .search:
                searches += 1
                return page
            case .more: throw CloudFilesIssue.restartSearch
            case .open: throw CloudFilesIssue.permission
            default: throw CloudFilesIssue.provider
            }
        }
        store.query = "Q4"
        store.search()
        await store.operation?.value
        store.more()
        await store.operation?.value
        XCTAssertNil(store.cursor)
        XCTAssertNotNil(store.message)
        XCTAssertEqual(searches, 1)
        store.open(try XCTUnwrap(store.files.first), using: opener)
        await store.operation?.value
        XCTAssertEqual(store.phase, .setup)
        XCTAssertTrue(store.files.isEmpty)
        XCTAssertEqual(store.query, "")
        XCTAssertFalse(store.consent)
        XCTAssertNotNil(store.message)
    }

    func testAnUntrustedAuthorizationURLNeverOpensAndTheAttemptIsCancelled() async {
        for bad in [
            "https://login.microsoftonline.com.example.test/common/oauth2/v2.0/authorize?scope=openid+email+Files.Read",
            "https://login.microsoftonline.com/common/oauth2/v2.0/authorize?scope=openid+email+Files.ReadWrite.All",
            "https://login.microsoftonline.com/common/oauth2/v2.0/authorize?scope=openid+email+Files.Read&scope=Mail.Read",
            "file:///example"
        ] {
            var requests: [CloudFilesRequest] = []
            let store = CloudFilesStore { request in
                requests.append(request)
                if case .begin = request { return .authorize(session: "bad", url: URL(string: bad)!) }
                return .closed
            }
            store.consent = true
            store.connect(URLOpener { _ in XCTFail("Opened an untrusted URL"); return false })
            await store.operation?.value
            await store.operation?.value
            XCTAssertEqual(store.phase, .setup)
            XCTAssertEqual(requests.last, .disconnect(session: "bad"))
            XCTAssertNotNil(store.message)
        }
    }

    func testProviderErrorsAndUserInfoURLsStayPrivate() async throws {
        let browser = URLOpener()
        let opener = URLOpener { browser.open($0) }
        let page = try page()
        let store = await signedIn(opener) { request in
            switch request {
            case .search: return page
            case .open: return .original(URL(string: "https://private@onedrive.live.com/?id=hidden")!)
            default: throw CoreError.failed("private provider message")
            }
        }
        store.query = "Q4"
        store.search()
        await store.operation?.value
        store.open(try XCTUnwrap(store.files.first), using: opener)
        await store.operation?.value
        XCTAssertNotNil(store.message)
        XCTAssertEqual(browser.recorded, [authorization])
        store.more()
        await store.operation?.value
        XCTAssertFalse(try XCTUnwrap(store.message).contains("private provider message"))
        XCTAssertEqual(store.phase, .ready("Account"))
        store.disconnect()
    }

    func testCancellationAndDisconnectIgnoreLateFilesAndBrowserReplies() async throws {
        let browser = URLOpener()
        let opener = URLOpener { browser.open($0) }
        let page = try page()
        var pending: CheckedContinuation<CloudFilesResponse, Never>?
        var delayed = true
        let store = await signedIn(opener) { request in
            if !delayed, case .search = request { return page }
            return await withCheckedContinuation { pending = $0 }
        }
        store.query = "Q4"
        store.search()
        let first = store.operation
        for _ in 0..<2000 where pending == nil { await Task.yield() }
        store.cancel()
        try XCTUnwrap(pending).resume(returning: page)
        await first?.value
        XCTAssertTrue(store.files.isEmpty)
        XCTAssertEqual(store.phase, .ready("Account"))
        delayed = false
        pending = nil
        store.search()
        await store.operation?.value
        store.open(try XCTUnwrap(store.files.first), using: opener)
        let opening = store.operation
        for _ in 0..<2000 where pending == nil { await Task.yield() }
        store.disconnect()
        try XCTUnwrap(pending).resume(returning: .original(original))
        await opening?.value
        XCTAssertTrue(store.files.isEmpty)
        XCTAssertEqual(store.phase, .setup)
        XCTAssertEqual(browser.recorded, [authorization])
    }

    func testInterruptedSignInExplainsTheRetryAndRequiresFreshConsent() async throws {
        let browser = URLOpener()
        let opener = URLOpener { browser.open($0) }
        var attempts = 0
        var disconnected: [String] = []
        let store = CloudFilesStore { [authorization] request in
            switch request {
            case .begin(.microsoft, _, _, true):
                attempts += 1
                return .authorize(session: "attempt-\(attempts)", url: authorization)
            case .status("attempt-1"): throw CloudFilesIssue.cancelled
            case .status("attempt-2"): return .ready(label: "Current account", expiresIn: 60)
            case .disconnect(let id):
                disconnected.append(id)
                return .closed
            default: throw CloudFilesIssue.provider
            }
        }
        store.consent = true
        store.connect(opener)
        await store.operation?.value
        await store.operation?.value
        XCTAssertEqual(store.phase, .setup)
        XCTAssertEqual(disconnected, ["attempt-1"])
        XCTAssertTrue(try XCTUnwrap(store.message).contains("Sign-in"))
        XCTAssertFalse(store.consent)
        store.connect(opener)
        XCTAssertEqual(store.phase, .setup)
        store.consent = true
        store.connect(opener)
        await store.operation?.value
        XCTAssertEqual(store.phase, .ready("Current account"))
        XCTAssertNil(store.message)
        XCTAssertEqual(browser.recorded, [authorization, authorization])
        store.disconnect()
        await store.operation?.value
        XCTAssertEqual(disconnected, ["attempt-1", "attempt-2"])
    }

    func testLateSignInStatusCannotReplaceTheSelectedProvider() async throws {
        let drive = driveAuthorization
        let browser = URLOpener()
        let opener = URLOpener { browser.open($0) }
        var pending: CheckedContinuation<CloudFilesResponse, Never>?
        var disconnected: [String] = []
        let store = CloudFilesStore { [authorization] request in
            switch request {
            case .begin(.microsoft, _, _, true): return .authorize(session: "old", url: authorization)
            case .status("old"): return await withCheckedContinuation { pending = $0 }
            case .begin(.google, _, _, true): return .authorize(session: "new", url: drive)
            case .status("new"): return .ready(label: "New account", expiresIn: 60)
            case .disconnect(let id):
                disconnected.append(id)
                return .closed
            default: throw CloudFilesIssue.provider
            }
        }
        store.consent = true
        store.connect(opener)
        let original = store.operation
        for _ in 0..<2000 where pending == nil { await Task.yield() }
        let late = try XCTUnwrap(pending)
        store.cancel()
        await store.operation?.value
        XCTAssertEqual(disconnected, ["old"])
        store.choose(.google)
        store.consent = true
        store.connect(opener)
        await store.operation?.value
        late.resume(returning: .ready(label: "Old account", expiresIn: 60))
        await original?.value
        XCTAssertEqual(store.phase, .ready("New account"))
        XCTAssertEqual(browser.recorded, [authorization, drive])
        XCTAssertNil(store.message)
        store.disconnect()
        await store.operation?.value
        XCTAssertEqual(disconnected, ["old", "new"])
    }

    func testCancellingBeforeDispatchSuppressesTheSignInAndQuery() async {
        let opener = URLOpener { _ in true }
        let setup = CloudFilesStore { _ in
            XCTFail("The cancelled sign-in should stay local")
            throw CloudFilesIssue.cancelled
        }
        setup.consent = true
        setup.connect(opener)
        let signIn = setup.operation
        setup.cancel()
        await signIn?.value
        XCTAssertEqual(setup.phase, .setup)
        let store = await signedIn(opener) { _ in
            XCTFail("The cancelled search should never reach the provider")
            throw CloudFilesIssue.cancelled
        }
        store.query = "Draft"
        store.search()
        let request = store.operation
        store.cancel()
        await request?.value
        XCTAssertEqual(store.phase, .ready("Account"))
        XCTAssertFalse(store.searched)
        store.disconnect()
    }

    func testGoogleDriveOpensOnlyCleanLinksAndExplainsWhenAKeyWasRemoved() async throws {
        let authorization = driveAuthorization
        let clean = URL(string: "https://drive.google.com/drive/folders/B2")!
        let browser = URLOpener()
        let opener = URLOpener { browser.open($0) }
        let page = try page()
        var reply = CloudFilesResponse.original(clean, keyRemoved: true)
        let store = CloudFilesStore { request in
            switch request {
            case .begin: return .authorize(session: "drive", url: authorization)
            case .status: return .ready(label: nil, expiresIn: 600)
            case .search: return .page(files: [], cursor: "next", incomplete: true)
            case .more: return page
            case .open: return reply
            case .disconnect: return .closed
            default: throw CloudFilesIssue.provider
            }
        }
        store.choose(.google)
        store.consent = true
        store.connect(opener)
        await store.operation?.value
        store.query = "Q4"
        store.search()
        await store.operation?.value
        XCTAssertTrue(store.incomplete)
        XCTAssertTrue(store.files.isEmpty)
        store.more()
        await store.operation?.value
        XCTAssertTrue(store.incomplete)
        let file = try XCTUnwrap(store.files.first)
        store.open(file, using: opener)
        await store.operation?.value
        XCTAssertTrue(store.openedWithoutKey)
        XCTAssertEqual(browser.recorded, [authorization, clean])
        reply = .original(try XCTUnwrap(URL(string: clean.absoluteString + "?resource%4Bey=private-fixture")))
        store.open(file, using: opener)
        await store.operation?.value
        XCTAssertFalse(store.openedWithoutKey)
        XCTAssertFalse(try XCTUnwrap(store.message).contains("private-fixture"))
        XCTAssertEqual(browser.recorded, [authorization, clean])
        XCTAssertTrue(opener.recorded.isEmpty)
        reply = .original(clean, keyRemoved: true)
        store.open(file, using: opener)
        await store.operation?.value
        XCTAssertTrue(store.openedWithoutKey)
        store.query = "Q5"
        XCTAssertFalse(store.openedWithoutKey)
        XCTAssertFalse(store.incomplete)
        store.disconnect()
    }

    func testGoogleDriveUsesTheDedicatedMetadataOnlySignIn() async {
        let url = driveAuthorization
        let browser = URLOpener()
        let store = CloudFilesStore { request in
            switch request {
            case .begin(.google, _, _, true): return .authorize(session: "drive", url: url)
            case .status: return .ready(label: nil, expiresIn: 600)
            case .disconnect: return .closed
            default: throw CloudFilesIssue.provider
            }
        }
        store.choose(.google)
        store.consent = true
        store.connect(URLOpener { browser.open($0) })
        await store.operation?.value
        XCTAssertEqual(store.phase, .ready("Google account"))
        XCTAssertEqual(browser.recorded, [url])
        XCTAssertFalse(store.searched)
        store.disconnect()
    }
}
