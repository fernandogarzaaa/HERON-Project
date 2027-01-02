import AppIntents
import Foundation
import HeronPlaces
import XCTest
@testable import HeronCore
@testable import HeronUI

private final class OfflineOffice: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

@MainActor
final class LivingWorldMacTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private func office(_ client: any CoreClientProtocol = PreviewCoreClient()) -> AppModel {
        let rig = LinkRig(preview: client as? PreviewCoreClient ?? PreviewCoreClient(), now: .now)
        return AppModel(client: client, preferences: DisplayPreferences(defaults: rig.defaults),
                        userFirstName: "Sam", audio: rig.audio, capture: FakeTalkCapture(), link: rig.store)
    }

    func testQuickAskHotKeyConfigAndSafeRegistration() {
        XCTAssertTrue(QuickAskHotKeyConfig().wantsRegistration)
        XCTAssertFalse(QuickAskHotKeyConfig(isEnabled: false).wantsRegistration)
        XCTAssertFalse(QuickAskHotKeyConfig(shortcut: .off).wantsRegistration)
        XCTAssertNil(QuickAskHotKey.apply(QuickAskHotKeyConfig(isEnabled: false), register: { _ in false }))
        XCTAssertEqual(QuickAskHotKey.apply(QuickAskHotKeyConfig(), register: nil), "Quick Ask keys are not registered in this environment.")
        XCTAssertEqual(QuickAskHotKey.apply(QuickAskHotKeyConfig(), register: { _ in false }), "Another app is using ⌃⌥H. Choose other keys.")
        XCTAssertNil(QuickAskHotKey.apply(QuickAskHotKeyConfig(), register: { _ in true }))
    }

    func testFocusStoreAndOfficePropRouting() async throws {
        let client = PreviewCoreClient()
        let model = office(client)
        defer { model.focus.reset() }
        let other = try await client.addAgent(name: "Mango")
        model.firstRun.botName = "Pip"
        let saved = await model.keepBotName()
        XCTAssertTrue(saved)
        model.chat.select(other)
        model.runOfficeProp(.newChat)
        XCTAssertEqual(model.selection, .chat)
        XCTAssertEqual(model.chat.selectedAgentID, "heron")
        XCTAssertEqual(model.chat.selectedAgentName, "Pip")
        XCTAssertEqual(model.quick.chat.selectedAgentName, "Pip")
        model.runOfficeProp(.inbox)
        XCTAssertEqual(model.selection, .inbox)
        model.runOfficeProp(.schedules)
        XCTAssertEqual(model.selection, .schedules)
        model.runOfficeProp(.focusTimer)
        XCTAssertEqual(model.selection, .office)
        XCTAssertEqual(model.focus.phase, .focusing)
        model.runOfficeProp(.focusTimer)
        XCTAssertEqual(model.focus.phase, .paused, "the timer button pauses a running session")
        model.runOfficeProp(.focusTimer)
        XCTAssertEqual(model.focus.phase, .focusing, "the timer button resumes a paused session")
        model.focus.pause()
        XCTAssertEqual(model.focus.phase, .paused)
        model.focus.resume()
        XCTAssertEqual(model.focus.phase, .focusing)
        model.focus.reset()
        XCTAssertEqual(model.focus.phase, .idle)
        model.runOfficeProp(.takeBreak)
        XCTAssertEqual(model.focus.phase, .breakTime)
        var remote = FocusSession()
        remote.start()
        model.focus.hear(remote.wire)
        XCTAssertEqual(model.focus.phase, .focusing)
        XCTAssertEqual(model.focus.cue.posture, "book")
    }

    func testTheTimerPausesAndResumesABreakThenStartsFreshAfterReset() {
        let model = office()
        let focus = model.focus
        defer { focus.reset() }
        focus.start(duration: .custom(minutes: 7, breakMinutes: 2))
        model.runOfficeProp(.takeBreak)
        XCTAssertEqual(focus.phase, .breakTime)
        model.runOfficeProp(.focusTimer)
        XCTAssertEqual(focus.phase, .paused)
        XCTAssertEqual(focus.clock, "2:00")
        model.runOfficeProp(.focusTimer)
        XCTAssertEqual(focus.phase, .breakTime)
        XCTAssertEqual(focus.cue.posture, "lounge")
        focus.reset()
        model.runOfficeProp(.focusTimer)
        XCTAssertEqual(focus.phase, .focusing)
        XCTAssertEqual(focus.clock, "25:00")
    }

    func testStartFocusShortcutStartsFreshEvenDuringWorkOrAPausedBreak() async throws {
        let model = office()
        let focus = model.focus
        LivingWorldBridge.model = model
        defer {
            LivingWorldBridge.model = nil
            focus.reset()
        }
        focus.start(duration: .short)
        XCTAssertEqual(focus.clock, "15:00")
        _ = try await StartFocusIntent().perform()
        XCTAssertEqual(focus.phase, .focusing)
        XCTAssertEqual(focus.clock, "25:00")
        XCTAssertEqual(model.selection, .office)
        focus.takeBreak()
        XCTAssertEqual(focus.phase, .breakTime)
        focus.pause()
        XCTAssertEqual(focus.phase, .paused)
        _ = try await StartFocusIntent().perform()
        XCTAssertEqual(focus.phase, .focusing)
        XCTAssertEqual(focus.clock, "25:00")
    }

    func testShortcutsRefreshWaitingItemsAndShowTheBriefingEvenWithNoCoreVoice() async throws {
        let client = PreviewCoreClient()
        client.setSpeech(.unavailable("No voice installed."))
        let model = office(client)
        LivingWorldBridge.model = model
        defer { LivingWorldBridge.model = nil }
        await model.today.load()
        XCTAssertEqual(model.today.summary?.waiting, 1)
        let first = await LivingWorldBridge.inbox()
        XCTAssertEqual(first, "One thing needs your answer.")
        XCTAssertEqual(model.selection, .inbox)
        let parked = try XCTUnwrap(model.approvals.parked.first)
        try await client.answerParked(id: parked.id, card: parked.card, action: .dismiss)
        let second = await LivingWorldBridge.inbox()
        XCTAssertEqual(second, "Nothing needs your answer.")
        let words = await LivingWorldBridge.briefing()
        XCTAssertEqual(model.today.summary?.waiting, 0)
        XCTAssertEqual(model.selection, .office)
        XCTAssertEqual(model.briefingNote, words)
        XCTAssertTrue(words.contains("Sam"))
        XCTAssertTrue(words.contains("4 recent mail previews"))
        XCTAssertFalse(words.contains("needs your answer"))
        XCTAssertFalse(client.speakRequests.isEmpty)
    }

    func testLiveAndParkedRequestsCountOnceWithoutMovingTheChatApproval() async throws {
        let client = PreviewCoreClient()
        try await client.acceptRiskNotice(version: 3)
        let model = office(client)
        LivingWorldBridge.model = model
        defer { LivingWorldBridge.model = nil }
        let events = client.events(since: nil)
        model.selection = .chat
        await model.chat.send("Draft a reply")
        guard model.chat.isRunning else { return XCTFail("The preview chat did not start.") }
        for await event in events {
            model.chat.handle(event)
            if case .approval = event.kind { break }
            if case .runEnd = event.kind { return XCTFail("The draft did not ask for approval.") }
        }
        let request = try XCTUnwrap(model.chat.liveApproval)
        let inbox = await LivingWorldBridge.inbox()
        XCTAssertEqual(inbox, "2 things need your answer.")
        let words = await LivingWorldBridge.briefing()
        XCTAssertTrue(words.contains("2 things need your answer."))
        XCTAssertEqual(model.chat.liveApproval?.id, request.id)
        XCTAssertTrue(model.approvals.live.isEmpty)
        XCTAssertEqual(model.waitingCount, 2)
        await model.chat.answer(.deny)
    }

    func testShortcutsLeaveAnActiveConversationAlone() async {
        let model = office()
        LivingWorldBridge.model = model
        defer { LivingWorldBridge.model = nil }
        model.selection = .chat
        model.incoming.isTalking = { true }
        XCTAssertTrue(LivingWorldBridge.startFocus().contains("Finish"))
        let briefing = await LivingWorldBridge.briefing()
        let inbox = await LivingWorldBridge.inbox()
        XCTAssertTrue(briefing.contains("Finish"))
        XCTAssertTrue(inbox.contains("Finish"))
        XCTAssertEqual(model.selection, .chat)
        XCTAssertEqual(model.focus.phase, .idle)
    }

    func testFailedReadsDoNotReportAnEmptyDayOrInbox() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineOffice.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = CoreClient(endpoint: CoreEndpoint(port: 1, token: "test", backgroundOwner: true, version: "test"), session: session)
        let model = office(client)
        LivingWorldBridge.model = model
        defer { LivingWorldBridge.model = nil }
        let words = await LivingWorldBridge.briefing()
        XCTAssertEqual(words, model.briefingNote)
        XCTAssertTrue(words.contains("Try again"))
        XCTAssertFalse(words.contains("quiet"))
        let inbox = await LivingWorldBridge.inbox()
        XCTAssertEqual(inbox, model.actionError)
        XCTAssertTrue(inbox.contains("Try again"))
        XCTAssertFalse(inbox.contains("Nothing"))
    }
}
