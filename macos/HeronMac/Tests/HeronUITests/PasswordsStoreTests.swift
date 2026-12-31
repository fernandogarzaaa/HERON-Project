import XCTest
@testable import HeronCore
@testable import HeronUI

/// The Passwords page. The logins here are made up.
@MainActor
final class PasswordsStoreTests: XCTestCase {
    private actor Sent {
        var requests: [PasswordRequest] = []
        func add(_ r: PasswordRequest) { requests.append(r) }
    }

    private nonisolated static let list = #"{"logins":[{"id":"shop-example","label":"shop.example","site":{"origin":"https://shop.example"},"vault":{"kind":"heron","named":false,"username":"ada.work@example.com","opens":true}},{"id":"shop-example-2","label":"Home","site":{"origin":"https://shop.example"},"vault":{"kind":"heron","named":true,"username":"ada.home@example.com","opens":true}},{"id":"bank-example","label":"Bank","site":{"origin":"https://bank.example"},"vault":{"kind":"heron","named":true,"username":"ada.work@example.com","opens":false}},{"id":"work-github","label":"Work","site":{"origin":"https://github.com"},"vault":{"kind":"keychain","service":"github.com"}}],"vault":{"available":true,"problem":null},"saved":{"added":1,"updated":1}}"#
    private nonisolated static let offer = #"{"id":"i1","source":"Bitwarden","rows":[{"row":0,"title":"Shop","site":"shop.example","username":"ada","state":"new"},{"row":1,"title":"Bank","site":"bank.example","username":"ada","state":"changed"},{"row":2,"title":"Old","site":"old.example","username":"ada","state":"saved"},{"row":3,"title":"App","site":"","username":"ada","state":"skipped","note":"It is for an app, not a website."}],"others":2}"#

    private func makeStore(_ sent: Sent = Sent()) -> PasswordsStore {
        let client = PreviewCoreClient()
        client.interceptPasswords { request in
            await sent.add(request)
            switch request {
            case .readExport: return Data(Self.offer.utf8)
            case .change: throw CoreError.failed("Type the password again for a new website.")
            default: return Data(Self.list.utf8)
            }
        }
        return PasswordsStore(client: client)
    }

    private func makeExport(_ text: String = "made up") throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("export.csv")
        try Data(text.utf8).write(to: file)
        return file
    }

    private func signIn(_ login: String) -> ApprovalRequest {
        ApprovalRequest(id: "a", tool: "browser_sign_in", summary: "sign in to shop.example with saved login \(login)", risk: "sensitive-write", detail: "d",
                        alwaysRule: nil, canAlways: false, canSession: false, tainted: false, outsideSource: nil, reason: nil, sessionID: nil)
    }

    func test_eachRequestNamesItsRouteAndPrintsNoPassword() throws {
        let add = PasswordRequest.add(PasswordDraft(site: "shop.example", username: "ada", password: "pw-7731"))
        XCTAssertEqual(add.wire.method, "POST")
        XCTAssertEqual(add.wire.path, "/passwords")
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: XCTUnwrap(add.wire.body)),
                       ["site": "shop.example", "username": "ada", "password": "pw-7731"], "a part left out is not sent")
        XCTAssertEqual(PasswordRequest.remove("a/b").wire.path, "/logins/a%2Fb")
        XCTAssertEqual(PasswordRequest.saveImport("i1", rows: [0, 2]).wire.body, Data(#"{"rows":[0,2]}"#.utf8))
        let export = PasswordRequest.readExport(Data("pw-7731".utf8))
        XCTAssertEqual(export.wire.body, Data("pw-7731".utf8))
        var dumped = ""
        dump(add, to: &dumped)
        dump(export, to: &dumped)
        XCTAssertFalse("\(add) \(String(reflecting: add)) \(dumped)".contains("7731"))
    }

    func test_theListShowsOnlyTheVaultAndCountsTheLinkedOnes() async {
        let store = makeStore()
        await store.load()
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.shown.map(\.id), ["bank-example", "shop-example-2", "shop-example"], "by site, then username")
        XCTAssertFalse(store.shown[0].opens)
        XCTAssertEqual(store.linkedCount, 1)
        store.search = "HOME"
        XCTAssertEqual(store.shown.map(\.id), ["shop-example-2"])
    }

    func test_aLoginIsAddedAndWhatWasTypedIsForgotten() async {
        let sent = Sent()
        let store = makeStore(sent)
        store.startAdding()
        store.site = " shop.example "
        XCTAssertFalse(store.canSave, "a password is needed")
        store.username = "ada"
        store.password = " pw 7731 "
        await store.save()
        XCTAssertFalse(store.isEditing)
        XCTAssertEqual(store.password, "")
        let requests = await sent.requests
        XCTAssertEqual(requests, [.add(PasswordDraft(label: "", site: "shop.example", username: "ada", password: " pw 7731 "))], "spaces in a password are kept")
    }

    func test_aChangeSendsOnlyWhatChangedAndARefusalStaysOnTheForm() async {
        let sent = Sent()
        let store = makeStore(sent)
        await store.load()
        store.startChanging(store.ours[0])
        store.site = "other.example"
        await store.save()
        let last = await sent.requests.last
        XCTAssertEqual(last, .change("shop-example", PasswordDraft(site: "other.example")))
        XCTAssertEqual(store.formError, "Type the password again for a new website.")
        XCTAssertTrue(store.isEditing)
        store.endEditing()
        XCTAssertNil(store.formError)
    }

    func test_anExportIsPreviewedSavedAndThenDeleted() async throws {
        let sent = Sent()
        let store = makeStore(sent)
        let file = try makeExport()
        await store.take([file])
        let offer = try XCTUnwrap(store.offer)
        XCTAssertEqual(store.ticked, [0], "a saved password is replaced only when the owner ticks it")
        XCTAssertEqual(PasswordsCopy.found(offer), "From Bitwarden: 1 new, 1 with another password than the saved one, 1 already saved, 1 Heron can't use. Heron left alone 2 other items, such as notes and cards.")
        store.setTicked(offer.rows[3], true)
        store.setAll("changed", true)
        XCTAssertEqual(store.ticked, [0, 1])
        XCTAssertNil(store.leftover, "the file is offered for deletion only once the import is over")
        await store.saveImport()
        let requests = await sent.requests
        XCTAssertEqual(requests, [.readExport(Data("made up".utf8)), .saveImport("i1", rows: [0, 1])])
        XCTAssertEqual(store.importNote, "Saved 1 login and updated 1.")
        XCTAssertEqual(store.leftover?.name, "export.csv")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "nothing is deleted without a press")
        await store.deleteExport()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(store.leftover)
    }

    func test_aFileThatChangedIsNotDeletedAndCancellingStillOffers() async throws {
        let sent = Sent()
        let store = makeStore(sent)
        let file = try makeExport()
        await store.take([file])
        await store.cancelImport()
        let last = await sent.requests.last
        XCTAssertEqual(last, .cancelImport("i1"))
        try Data("something else".utf8).write(to: file)
        await store.deleteExport()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNotNil(store.importError)
        store.keepExport()
        XCTAssertNil(store.leftover)
    }

    func test_aLinkIsFollowedAndAFolderOrTwoFilesAreRefused() async throws {
        let store = makeStore()
        let file = try makeExport()
        let folder = file.deletingLastPathComponent()
        await store.take([folder])
        XCTAssertNotNil(store.importError)
        await store.take([file, file])
        XCTAssertEqual(store.importError, "Drop one file at a time.")
        XCTAssertNil(store.offer)
        let link = folder.appendingPathComponent("link.csv")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        await store.take([link])
        await store.saveImport()
        await store.deleteExport()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "the passwords go, not only the link to them")
    }

    func test_theApprovalNamesTheSiteAndTellsAccountsApart() async {
        let store = makeStore()
        let request = signIn("shop-example")
        XCTAssertNil(store.accountLine(for: request), "nothing is known before the list is loaded")
        await store.load()
        XCTAssertEqual(ApprovalCopy.title(request), "Sign in to shop.example?")
        XCTAssertEqual(ApprovalCopy.primaryTitle(request), "Sign in")
        XCTAssertEqual(store.account(for: request), "ada.work@example.com", "two accounts there start alike, so it is shown in full")
        XCTAssertEqual(store.account(for: signIn("bank-example")), "ada…@example.com")
        XCTAssertEqual(store.accountLine(for: signIn("bank-example")), "As ada…@example.com")
        XCTAssertEqual(store.accountLine(for: signIn("gone")), "Heron can't tell which account this login is for.")
    }

    func test_passwordsIsAPageWithoutAShortcut() {
        XCTAssertEqual(Destination.passwords.title, "Passwords")
        XCTAssertNil(Destination.passwords.shortcutDigit)
    }

    func test_aSearchCanAlwaysBeCleared() async {
        let store = makeStore()
        await store.load()
        XCTAssertFalse(store.showsSearch, "a short list needs no search")
        store.search = "bank"
        XCTAssertTrue(store.showsSearch)
    }
}
