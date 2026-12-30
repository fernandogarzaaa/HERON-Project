import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class OffersTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private final class Poster: NotificationPosting {
        var suggestions: [Int?] = []
        func post(title: String, body: String, identifier: String, suggestion: Int?) { suggestions.append(suggestion) }
    }

    private func card(_ id: Int, _ title: String = "Finish the login form") -> Suggestion {
        Suggestion(id: id, timestamp: Date(), title: title, why: "You left it yesterday.", prompt: "", status: "new", cardClass: "run",
                   evidence: ["Branch feat/login in site"])
    }

    private func makeModel(_ cards: [Suggestion], settings: ProactivitySettings = ProactivitySettings(), poster: Poster? = nil) async -> (AppModel, PreviewCoreClient) {
        let client = PreviewCoreClient()
        await client.seedOffers(cards, settings: settings)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam", notifier: poster)
        await model.inbox.loadSuggestions()
        await model.offers.load()
        return (model, client)
    }

    func testForgetRefreshesTheInboxEvenAfterVisitsExpire() async {
        let (model, client) = await makeModel([card(7), card(8)])
        await model.watch.load()
        XCTAssertEqual(model.watch.settings?.held, 0)
        XCTAssertEqual(model.inbox.suggestions.map(\.id), [7, 8])

        // The core returns only unrelated offers once it has cleared the old activity.
        client.seedOffers([card(8)], settings: ProactivitySettings())
        await model.watch.forget()
        XCTAssertEqual(model.inbox.suggestions.map(\.id), [8])
    }

    func testOldActivitySourcesAreIgnoredWithoutLosingOtherChoices() async throws {
        let old = try CoreWire.proactivity(Data(#"{"proactive":"suggest","sources":["activity","mail","routine","code"]}"#.utf8))
        XCTAssertEqual(old.sources, [.mail, .code])
        let (model, client) = await makeModel([], settings: old)
        await model.offers.setOn(false)
        await model.offers.setOn(true)
        let saved = try await client.proactivity()
        XCTAssertEqual(saved.sources, [.mail, .code])
        let onlyOld = try CoreWire.proactivity(Data(#"{"proactive":"suggest","sources":["activity","routine"]}"#.utf8))
        XCTAssertFalse(onlyOld.isOn)
    }

    func testOffersAreOffUntilTurnedOnAndRememberTheirSources() async {
        let (model, _) = await makeModel([])
        XCTAssertFalse(model.offers.isOn)
        XCTAssertNil(model.offers.statusLine)
        await model.offers.setOn(true)
        XCTAssertEqual(model.offers.settings?.sources, [.mail, .calendar, .tasks, .code, .sessions])
        await model.offers.set(.mail, false)
        XCTAssertEqual(model.offers.settings?.sources, [.calendar, .tasks, .code, .sessions])
        await model.offers.setOn(false)
        XCTAssertFalse(model.offers.isOn)
        await model.offers.setOn(true)
        XCTAssertEqual(model.offers.settings?.sources, [.calendar, .tasks, .code, .sessions], "the owner's choice comes back")
    }

    func testRemovingTheLastSourceStopsWorkEvenAfterReload() async throws {
        let (model, client) = await makeModel([], settings: ProactivitySettings(level: "suggest", sources: [.calendar]))
        await model.offers.set(.calendar, false)
        let saved = try await client.proactivity()
        XCTAssertEqual(saved.level, "off")
        XCTAssertEqual(saved.sources, [])

        let reopened = OffersStore(client: client)
        await reopened.load()
        await reopened.setOn(true)
        let stillOff = try await client.proactivity()
        XCTAssertEqual(stillOff, saved)
        XCTAssertNotNil(reopened.error)
        await reopened.set(.tasks, true)
        let restarted = try await client.proactivity()
        XCTAssertEqual(restarted.level, "suggest")
        XCTAssertEqual(restarted.sources, [.tasks])
    }

    func testAnIndividualChoiceWhilePausedDoesNotRestoreOtherSources() async throws {
        let (model, client) = await makeModel([], settings: ProactivitySettings(level: "suggest", sources: [.code, .sessions]))
        await model.inherit.load()
        await model.offers.setOn(false)
        XCTAssertFalse(model.offersNeedSessions)
        let reopened = OffersStore(client: client)
        await reopened.load()
        await reopened.set(.calendar, true)
        let saved = try await client.proactivity()
        XCTAssertEqual(saved.level, "suggest")
        XCTAssertEqual(saved.sources, [.calendar])
    }
    func testUnfinishedSessionsPointToTheirSwitchUntilItIsOn() async {
        let (model, client) = await makeModel([], settings: ProactivitySettings(level: "suggest", sources: [.sessions]))
        XCTAssertFalse(model.offersNeedSessions, "not known yet")
        await model.inherit.load()
        XCTAssertTrue(model.offersNeedSessions)
        await model.offers.set(.sessions, false)
        XCTAssertFalse(model.offersNeedSessions, "not a source, so nothing is missing")
        await model.offers.set(.sessions, true)
        client.interceptInherit { _ in Data(#"{"enabled":true,"days":14,"on_limit":"auto","tools":[],"sessions":[]}"#.utf8) }
        await model.inherit.load()
        XCTAssertFalse(model.offersNeedSessions)
    }

    func testAHeldSubscriptionIsExplained() async {
        let (model, _) = await makeModel([], settings: ProactivitySettings(level: "suggest", sources: [.mail], lastStatus: "held_subscription"))
        XCTAssertTrue(model.offers.needsSubscriptionConsent)
        XCTAssertNotNil(model.offers.statusLine)
    }

    func testApprovingFromTodayStaysThereAndKeepsALinkToTheWork() async {
        let (model, _) = await makeModel([card(7)])
        model.selection = .today
        await model.approve(card(7), open: false)
        XCTAssertEqual(model.selection, .today)
        XCTAssertEqual(model.startedOffers, [StartedOffer(id: "s-suggestion-7", title: "Finish the login form")])
        XCTAssertTrue(model.inbox.suggestions.isEmpty)
    }

    func testAnAnswerThatFailsKeepsTheOffer() async {
        let (model, client) = await makeModel([card(7)])
        await client.failNextSuggestionAnswer(with: .riskNoticeNotAccepted)
        await model.approve(card(7), open: false)
        XCTAssertEqual(model.inbox.suggestions.map(\.id), [7])
        XCTAssertNotNil(model.inbox.answerError)
        XCTAssertTrue(model.startedOffers.isEmpty)
        await model.approve(card(7), open: false)
        XCTAssertNil(model.inbox.answerError)
        XCTAssertEqual(model.startedOffers.count, 1)
    }

    func testANotificationCarriesItsOfferAndItsAnswers() async {
        let poster = Poster()
        let (model, _) = await makeModel([card(7), card(8, "Tidy the notes"), card(9, "Renew the domain")], poster: poster)
        model.route(CoreEvent(seq: 1, sessionID: "", runID: "", kind: .notification(title: "Finish the login form", body: "", kind: "suggestion", suggestion: 7)))
        XCTAssertEqual(poster.suggestions, [7])
        await model.answerNotification(suggestion: 8, .notNow)
        XCTAssertEqual(model.inbox.suggestions.map(\.id), [7, 9])
        await model.answerNotification(suggestion: 9, .show)
        XCTAssertEqual(model.inbox.selection, .suggestion(9))
        await model.answerNotification(suggestion: 7, .approve)
        XCTAssertEqual(model.inbox.suggestions.map(\.id), [9])
        XCTAssertEqual(model.selection, .chat)
    }

    func testAnOfferAlreadyAnsweredElsewhereOpensTheInbox() async {
        let (model, _) = await makeModel([])
        await model.answerNotification(suggestion: 7, .approve)
        XCTAssertEqual(model.selection, .inbox)
        XCTAssertTrue(model.startedOffers.isEmpty)
    }
}
