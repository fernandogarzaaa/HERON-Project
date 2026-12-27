import HeronPlaces
import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class LivingWorldMacTests: XCTestCase {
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
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.runOfficeProp(.newChat)
        XCTAssertEqual(model.selection, .chat)
        model.runOfficeProp(.inbox)
        XCTAssertEqual(model.selection, .inbox)
        model.runOfficeProp(.schedules)
        XCTAssertEqual(model.selection, .schedules)
        model.runOfficeProp(.focusTimer)
        XCTAssertEqual(model.selection, .office)
        XCTAssertEqual(model.focus.phase, .focusing)
        model.runOfficeProp(.focusTimer)
        XCTAssertEqual(model.focus.phase, .paused, "the mug pauses a running session")
        model.runOfficeProp(.focusTimer)
        XCTAssertEqual(model.focus.phase, .focusing, "the mug resumes a paused session")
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
        XCTAssertEqual(model.focus.cue.posture, "desk")
    }

    func testMorningBriefingFallsBackToShownWords() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.speakMorningBriefing()
        XCTAssertNotNil(model.briefingNote)
        XCTAssertFalse(model.briefingNote?.isEmpty ?? true)
        XCTAssertEqual(model.selection, .office)
    }

    func testAppIntentBridgeStartsFocusAndReadsInbox() async {
        var started = false
        LivingWorldBridge.startFocusHandler = { started = true }
        LivingWorldBridge.inboxHandler = { "Nothing needs your answer." }
        LivingWorldBridge.briefingHandler = { "Good morning." }
        LivingWorldBridge.startFocus()
        XCTAssertTrue(started)
        XCTAssertEqual(LivingWorldBridge.inbox(), "Nothing needs your answer.")
        let words = await LivingWorldBridge.briefing()
        XCTAssertEqual(words, "Good morning.")
    }
}
