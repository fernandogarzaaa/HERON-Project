import XCTest
import HeronCore
@testable import HeronUI

/// "Heron needs you in the browser" and Settings › Saved logins: the card follows the core's `browser_waiting`
/// events, "Hand back to Heron" goes to `/api/browser/release`, and saved logins are added and removed through the
/// core with the secret never in the app.
@MainActor
final class BrowserHandoffTests: XCTestCase {
    private let waiting = BrowserWaiting(sessionID: "s1", reason: .twoFactor, site: "github.com", since: 1_800_000_000)

    func test_theCardFollowsTheCoreAndHandingBackClearsIt() async {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        XCTAssertNil(model.browserHandoff.waiting)
        model.route(CoreEvent(kind: .browserWaiting(waiting)))
        XCTAssertEqual(model.browserHandoff.waiting, waiting)
        XCTAssertEqual(BrowserHandoffCopy.body(waiting), "github.com needs a two-factor code. Finish it in the browser window, then hand it back. Heron doesn't solve or type these, and handing back approves nothing.")
        client.setBrowserWaiting(waiting)
        await model.browserHandoff.handBack()
        XCTAssertNil(model.browserHandoff.waiting)
        let after = try? await client.browserWaiting()
        XCTAssertNil(after ?? nil, "the hand-back reached the core")
        // The core says the wait ended (the page moved on): the card goes.
        model.route(CoreEvent(kind: .browserWaiting(waiting)))
        model.route(CoreEvent(kind: .browserWaiting(nil)))
        XCTAssertNil(model.browserHandoff.waiting)
    }

    func test_aWaitThatBeganBeforeTheWindowIsShownOnRefresh() async {
        let client = PreviewCoreClient()
        client.setBrowserWaiting(waiting)
        let store = BrowserHandoffStore(client: client)
        await store.refresh()
        XCTAssertEqual(store.waiting, waiting)
    }

    func test_savedLoginsAreAddedCheckedAndRemoved() async {
        let client = PreviewCoreClient()
        let store = SavedLoginsStore(client: client)
        await store.load()
        XCTAssertTrue(store.logins.isEmpty)

        store.draftLabel = "Work GitHub"
        store.draftID = "Work GitHub"
        await store.add()
        XCTAssertEqual(store.error, SavedLoginDraftError.id.message)
        store.draftID = "work-github"
        store.draftSite = "http://github.com"
        await store.add()
        XCTAssertEqual(store.error, SavedLoginDraftError.site.message, "an http:// site is refused before the core is asked")
        store.draftSite = "https://GitHub.com/login"
        await store.add()
        XCTAssertEqual(store.error, SavedLoginDraftError.item.message)
        store.draftItem = "github.com"
        await store.add()
        XCTAssertNil(store.error)
        XCTAssertEqual(store.logins, [SavedLogin(id: "work-github", label: "Work GitHub", site: "https://github.com", vault: .keychain(service: "github.com", account: nil))])
        XCTAssertEqual(store.draftID, "", "the form clears once saved")
        XCTAssertEqual(SavedLoginCopy.row(store.logins[0]), "github.com · Keychain: github.com")

        store.askToRemove(store.logins[0])
        XCTAssertEqual(store.logins.count, 1, "nothing is removed before the confirmation")
        await store.confirmRemoval()
        XCTAssertTrue(store.logins.isEmpty)
    }

    func test_forgetSiteNeedsAnAddress() async {
        let store = SavedLoginsStore(client: PreviewCoreClient())
        store.forgetSite = "github"
        await store.forget()
        XCTAssertEqual(store.forgetNote, "Type the site's address, such as https://github.com.")
        store.forgetSite = "https://github.com"
        await store.forget()
        XCTAssertEqual(store.forgetNote, "Forgot github.com in Heron's browser (0 cookies).")
    }
}
