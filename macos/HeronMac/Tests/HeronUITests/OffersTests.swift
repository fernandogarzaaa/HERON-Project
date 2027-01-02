import XCTest
import HeronCore
@testable import HeronUI

private final class RefusedOfferChange: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let loading = request.httpMethod == "GET"
        let body = loading ? #"{"proactive":"suggest","sources":["calendar"]}"# : #"{"message":"Could not save sources."}"#
        let response = HTTPURLResponse(url: request.url!, statusCode: loading ? 200 : 400, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class OffersTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private final class Poster: NotificationPosting {
        var suggestions: [Int?] = []
        func post(_ note: OwnerNote) { suggestions.append(note.suggestion) }
        func withdraw(_ identifier: String) {}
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

    func testChangingSourcesRefreshesTheOpenAwarenessControls() async throws {
        var preferences = ProactivitySettings(level: "off")
        preferences.settingsRevision = "original"
        let (model, client) = await makeModel([], settings: preferences)
        await model.settings.refreshAwareness()
        let before = try XCTUnwrap(model.settings.awarenessStatus)
        XCTAssertEqual(before.settingsRevision, "original")
        await model.offers.set(.calendar, true)
        let changed = try XCTUnwrap(model.offers.settings?.settingsRevision)
        XCTAssertNotEqual(changed, "original")
        XCTAssertEqual(model.settings.awarenessStatus?.settingsRevision, changed)
        await model.settings.setAwareness(!before.enabled)
        XCTAssertNil(model.settings.awarenessIssue)
        XCTAssertEqual(model.settings.awarenessStatus?.enabled, !before.enabled)
        let saved = try await client.proactivity()
        XCTAssertEqual(saved.sources, [.calendar])
        XCTAssertTrue(saved.isOn)
    }

    func testAwarenessRefreshReflectsOffersTurnedOffInAnotherWindow() async throws {
        let initial = try CoreWire.proactivity(Data(#"""
        {"proactive":"suggest","sources":["calendar","sessions"],"sessions_enabled":true,"settings_revision":"old",
         "cards_last_pass":{"ts":92,"status":"held_subscription","settings_revision":"old"},
         "sessions_last_pass":{"ts":81,"status":"suggestions_created","settings_revision":"old"}}
        """#.utf8))
        let (model, client) = await makeModel([], settings: initial)
        await model.settings.refreshAwareness()
        XCTAssertTrue(model.offers.needsSubscriptionConsent)
        XCTAssertTrue(try XCTUnwrap(model.offerSourceSummary).contains("Local session check"))

        let second = OffersStore(client: client)
        await second.load()
        await second.setOn(false)
        XCTAssertFalse(second.isOn)
        await model.settings.refreshAwareness()

        XCTAssertFalse(model.offers.isOn)
        XCTAssertEqual(model.offers.settings?.sources, [.calendar, .sessions])
        XCTAssertEqual(model.offers.settings?.selectedSources, [])
        XCTAssertFalse(model.offers.needsSubscriptionConsent)
        XCTAssertNil(model.offers.statusLine)
        XCTAssertNil(model.offers.settings?.lastSessionCheck)
        XCTAssertTrue(try XCTUnwrap(model.offerSourceSummary).contains("Suggestions are off"))
    }

    func testAwarenessRefreshUsesTheNewSourcesAndTheirOwnCheck() async throws {
        let old = try CoreWire.proactivity(Data(#"{"proactive":"suggest","sources":["mail"],"settings_revision":"old"}"#.utf8))
        let (model, client) = await makeModel([], settings: old)
        await model.settings.refreshAwareness()
        let replacement = try CoreWire.proactivity(Data(#"""
        {"proactive":"suggest","sources":["tasks"],"settings_revision":"new",
         "cards_last_pass":{"ts":120,"status":"suggestions_created","settings_revision":"new"}}
        """#.utf8))
        client.seedOffers([], settings: replacement)
        await model.settings.refreshAwareness()
        XCTAssertEqual(model.offers.settings?.selectedSources, [.tasks])
        XCTAssertTrue(try XCTUnwrap(model.offerSourceSummary).contains("Open tasks"))
        XCTAssertEqual(model.offers.settings?.lastCheck, Date(timeIntervalSince1970: 120))
        XCTAssertNil(model.offers.error)
    }

    func testAStaleWindowCannotRestoreTheFinalSourceAfterRemoval() async throws {
        let initial = try CoreWire.proactivity(Data(#"{"proactive":"suggest","sources":["calendar"],"settings_revision":"first"}"#.utf8))
        let (model, client) = await makeModel([], settings: initial)
        let second = OffersStore(client: client)
        await second.load()
        await model.offers.set(.calendar, false)
        await second.set(.tasks, true)
        XCTAssertTrue(second.needsReload)
        XCTAssertNotNil(second.error)
        let saved = try await client.proactivity()
        XCTAssertTrue(saved.sources.isEmpty)
        XCTAssertEqual(saved.level, "off")
        await second.load()
        XCTAssertFalse(second.needsReload)
        XCTAssertEqual(second.settings, saved)
        await second.set(.tasks, true)
        XCTAssertEqual(second.settings?.sources, [.tasks])
        XCTAssertTrue(second.isOn)
    }

    func testOffersAreOffUntilTurnedOnAndRememberTheirSources() async {
        let (model, _) = await makeModel([])
        XCTAssertFalse(model.offers.isOn)
        XCTAssertNil(model.offers.statusLine)
        await model.offers.setOn(true)
        XCTAssertFalse(model.offers.isOn, "the first source is the owner's choice")
        XCTAssertNotNil(model.offers.error)
        await model.offers.set(.calendar, true)
        XCTAssertTrue(model.offers.isOn)
        XCTAssertNil(model.offers.error)
        XCTAssertEqual(model.offers.settings?.sources, [.calendar])
        await model.offers.set(.mail, true)
        XCTAssertEqual(model.offers.settings?.sources, [.mail, .calendar])
        await model.offers.set(.mail, false)
        XCTAssertEqual(model.offers.settings?.sources, [.calendar])
        await model.offers.setOn(false)
        XCTAssertFalse(model.offers.isOn)
        await model.offers.setOn(true)
        XCTAssertEqual(model.offers.settings?.sources, [.calendar], "the owner's choice comes back")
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

    func testLegacyWorkCanBeStoppedAndNeverExpandsIntoAllSources() async throws {
        let work = try CoreWire.proactivity(Data(#"{"enabled":true,"proactive":"prepare","sources":[],"proactive_status":"held_subscription"}"#.utf8))
        let (model, client) = await makeModel([], settings: work)
        XCTAssertTrue(model.offers.isOn)
        XCTAssertTrue(model.offers.needsSubscriptionConsent)
        await model.offers.setOn(false)
        let saved = try await client.proactivity()
        XCTAssertEqual(saved.level, "off")
        await model.offers.setOn(true)
        XCTAssertFalse(model.offers.isOn)
        XCTAssertEqual(model.offers.settings?.sources, [])
    }

    func testRefusedChangeLeavesTheLastConfirmedChoiceAndShowsTheFailure() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RefusedOfferChange.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "test")
        let offers = OffersStore(client: CoreClient(endpoint: endpoint, session: session))
        await offers.load()
        XCTAssertEqual(offers.settings?.sources, [.calendar])
        await offers.set(.calendar, false)
        XCTAssertTrue(offers.isOn)
        XCTAssertEqual(offers.settings?.sources, [.calendar])
        XCTAssertTrue(offers.error?.contains("Could not save sources.") == true)
        XCTAssertNil(offers.summary(agentName: "Mochi", awareness: nil, sessionsEnabled: nil))
        XCTAssertNil(offers.statusLine)
        await offers.load()
        XCTAssertNil(offers.error)
        XCTAssertNotNil(offers.summary(agentName: "Mochi", awareness: nil, sessionsEnabled: nil))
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

extension OffersTests {
    func testFailedSessionRefreshDoesNotAdvertisePreviousAccess() async throws {
        let choice = try CoreWire.proactivity(Data(#"{"proactive":"suggest","sources":["sessions"],"sessions_enabled":true}"#.utf8))
        let (model, client) = await makeModel([], settings: choice)
        client.interceptInherit { _ in Data(#"{"enabled":true,"days":14,"on_limit":"ask","tools":[],"sessions":[]}"#.utf8) }
        await model.inherit.load()
        XCTAssertEqual(model.offerSessionAccess, true)
        client.interceptInherit { _ in throw CoreError.notFound }
        await model.inherit.load()
        XCTAssertNil(model.offerSessionAccess)
        let status = try XCTUnwrap(model.offerSourceSummary)
        XCTAssertTrue(status.contains("unconfirmed"))
        XCTAssertFalse(status.contains("can suggest work"))
    }

    func testCurrentAwarenessOverridesEarlierLegacyWorkStatus() async throws {
        let legacy = try CoreWire.proactivity(Data(#"{"enabled":true,"proactive":"prepare","legacy_work":true,"sources":[],"proactive_status":"held_subscription"}"#.utf8))
        let (model, client) = await makeModel([], settings: legacy)
        XCTAssertTrue(model.offerSourceSummary?.contains("Awareness is on") == true)
        try await client.setAwareness(false)
        await model.settings.refreshAwareness()
        XCTAssertTrue(model.offerSourceSummary?.contains("Awareness is off") == true)
        XCTAssertFalse(model.offerSourceSummary?.contains("Awareness is on") == true)
    }

    func testSourceSummaryUsesTheBotNameAndSeparatesSessionAccess() async throws {
        let choice = try CoreWire.proactivity(Data(#"{"proactive":"suggest","enabled":false,"sources":["calendar","sessions"],"sessions_enabled":false}"#.utf8))
        let (model, client) = await makeModel([], settings: choice)
        _ = try await client.setPersona(name: "Mochi", text: nil)
        await model.persona.load()
        let blocked = try XCTUnwrap(model.offerSourceSummary)
        XCTAssertTrue(blocked.contains("Mochi") && blocked.contains("Calendar") && blocked.contains("access is off"))
        XCTAssertFalse(blocked.contains("Heron"))
        XCTAssertTrue(model.offersNeedSessions)

        client.interceptInherit { _ in Data(#"{"enabled":true,"days":14,"on_limit":"ask","tools":[],"sessions":[]}"#.utf8) }
        await model.inherit.load()
        let active = try XCTUnwrap(model.offerSourceSummary)
        XCTAssertTrue(active.contains("Unfinished AI sessions"))
        XCTAssertFalse(active.contains("access is off"))
        await model.offers.setOn(false)
        XCTAssertEqual(model.offers.settings?.selectedSources, [])
        XCTAssertFalse(model.offersNeedSessions)
    }

    func testLegacyWorkShowsTheLevelAndAwarenessGateUntilAnExplicitChoice() async throws {
        let legacy = try CoreWire.proactivity(Data(#"{"enabled":false,"proactive":"takeover","legacy_work":true,"sources":[],"cards_last_pass":{"ts":90,"status":"held_subscription"}}"#.utf8))
        let (model, client) = await makeModel([], settings: legacy)
        let summary = try XCTUnwrap(model.offerSourceSummary)
        XCTAssertTrue(summary.contains("automatically") && summary.contains("Awareness is off"))
        XCTAssertNil(model.offers.statusLine)
        XCTAssertFalse(model.offers.needsSubscriptionConsent)
        await model.offers.set(.calendar, true)
        let saved = try await client.proactivity()
        XCTAssertEqual(saved.level, "suggest")
        XCTAssertEqual(saved.selectedSources, [.calendar])
        XCTAssertFalse(saved.usesLegacyWork)
    }

    func testUnavailableSessionAccessIsNotReportedAsOnOrOff() async throws {
        let (model, _) = await makeModel([], settings: ProactivitySettings(level: "suggest", sources: [.sessions], lastStatus: "held_subscription"))
        XCTAssertTrue(model.offerSourceSummary?.contains("unconfirmed") == true)
        XCTAssertFalse(model.offers.needsSubscriptionConsent)
        XCTAssertNil(model.offers.statusLine)
    }

    func testSuggestionReceiptsShowLocalSuccessBesideTheModelHold() async throws {
        let settings = try CoreWire.proactivity(Data(#"""
        {"proactive":"suggest","sources":["sessions","calendar"],"sessions_enabled":true,"settings_revision":"v1",
         "cards_last_pass":{"ts":92,"status":"held_subscription","settings_revision":"v1"},
         "sessions_last_pass":{"ts":81,"status":"suggestions_created","settings_revision":"v1"}}
        """#.utf8))
        let (model, _) = await makeModel([], settings: settings)
        XCTAssertTrue(model.offers.needsSubscriptionConsent)
        XCTAssertTrue(model.offers.statusLine?.contains("subscription") == true)
        let summary = try XCTUnwrap(model.offerSourceSummary)
        XCTAssertTrue(summary.contains("Local session check"))
        XCTAssertTrue(summary.localizedCaseInsensitiveContains("suggestion created"))
        let revoked = model.offers.summary(agentName: "Wren", awareness: false, sessionsEnabled: false)
        XCTAssertFalse(try XCTUnwrap(revoked).contains("Local session check"))
    }

    func testSuggestionReceiptsIgnoreOutcomesFromAnotherSelection() async throws {
        let settings = try CoreWire.proactivity(Data(#"""
        {"proactive":"suggest","sources":["sessions","calendar"],"sessions_enabled":true,"settings_revision":"v2",
         "cards_last_pass":{"ts":92,"status":"held_subscription","settings_revision":"v1"},
         "sessions_last_pass":{"ts":81,"status":"suggestions_created","settings_revision":"v1"}}
        """#.utf8))
        let (model, _) = await makeModel([], settings: settings)
        XCTAssertNil(settings.lastCheck)
        XCTAssertNil(settings.lastStatus)
        XCTAssertFalse(model.offers.needsSubscriptionConsent)
        XCTAssertFalse(try XCTUnwrap(model.offerSourceSummary).localizedCaseInsensitiveContains("suggestion created"))
    }

    func testSuggestionReceiptsShowDiscoveryErrorsWithoutClaimingAModelCheck() async throws {
        let settings = try CoreWire.proactivity(Data(#"""
        {"proactive":"suggest","sources":["sessions"],"sessions_enabled":true,"settings_revision":"v1",
         "cards_last_pass":{"ts":92,"status":"held_subscription","settings_revision":"v1"},
         "sessions_last_pass":{"ts":81,"status":"session_error","settings_revision":"v1"}}
        """#.utf8))
        let (model, _) = await makeModel([], settings: settings)
        XCTAssertNil(settings.lastStatus)
        XCTAssertNil(model.offers.statusLine)
        XCTAssertFalse(model.offers.needsSubscriptionConsent)
        let summary = try XCTUnwrap(model.offerSourceSummary)
        XCTAssertTrue(summary.contains("Local session check"))
        XCTAssertTrue(summary.localizedCaseInsensitiveContains("failed"))
    }

    func testSuggestionReceiptsClearWhenSavedSettingsChange() async throws {
        let settings = try CoreWire.proactivity(Data(#"""
        {"proactive":"suggest","sources":["calendar","sessions"],"sessions_enabled":true,"settings_revision":"v1",
         "cards_last_pass":{"ts":92,"status":"held_subscription","settings_revision":"v1"},
         "sessions_last_pass":{"ts":81,"status":"suggestions_created","settings_revision":"v1"}}
        """#.utf8))
        let (model, _) = await makeModel([], settings: settings)
        XCTAssertTrue(model.offers.needsSubscriptionConsent)
        await model.offers.set(.tasks, true)
        XCTAssertTrue(model.offers.settings?.selectedSources.contains(.tasks) == true)
        XCTAssertNil(model.offers.settings?.lastCheck)
        XCTAssertFalse(model.offers.needsSubscriptionConsent)
        XCTAssertFalse(try XCTUnwrap(model.offerSourceSummary).localizedCaseInsensitiveContains("suggestion created"))
    }
}
