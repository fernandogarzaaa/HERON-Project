import HeronAvatar
import XCTest
@testable import HeronPhone

/// What a call on the iPhone leaves out instead of sending it to the agent.
final class PhoneCallWordsTests: XCTestCase {
    private let said = ["You have two meetings today.", "The first one is at nine."]

    private func isEcho(_ words: String, beganMs: Int64, echoCancelled: Bool = false, voiceEndedMs: Int64? = 10_000) -> Bool {
        CallWords.isEcho(words, of: said, beganMs: beganMs, voiceEndedMs: voiceEndedMs, echoCancelled: echoCancelled)
    }

    func testTheAgentsOwnWordsRightAfterPlaybackAreEcho() {
        XCTAssertTrue(isEcho("the first one is at nine", beganMs: 10_400))
        XCTAssertTrue(isEcho("two meanings today", beganMs: 10_400), "heard slightly wrong")
        XCTAssertTrue(isEcho("at nine", beganMs: 9_600, echoCancelled: true), "it began while the voice could be heard")
    }

    func testTheOwnersWordsAreNotEcho() {
        XCTAssertFalse(isEcho("move the first one to Friday", beganMs: 9_600), "a real cut-in")
        XCTAssertFalse(isEcho("the first one", beganMs: 10_000 + CallWords.echoAfterMs + 1), "said later")
        XCTAssertFalse(isEcho("the first one", beganMs: 10_400, echoCancelled: true), "an answer that repeats the question")
        XCTAssertFalse(isEcho("the first one", beganMs: 10_400, voiceEndedMs: nil), "nothing was said yet")
        XCTAssertFalse(isEcho("", beganMs: 10_400))
    }

    func testNodsAndThanksAskForNothing() {
        for words in ["Okay", "Yeah", "Mhm", "Thanks!", "Okay, thank you", "yes"] { XCTAssertTrue(CallWords.isNodOrThanks(words), words) }
        for words in ["Okay, send it to Ada", "Thanks, and check tomorrow too", "No", "Stop", ""] { XCTAssertFalse(CallWords.isNodOrThanks(words), words) }
    }

    func testAYesIsStillToldAsAYes() {
        XCTAssertTrue(CallWords.isAssent("yes"))
        XCTAssertTrue(CallWords.isAssent("Sure, go ahead"))
    }

    func testARealCutInStillInterrupts() {
        XCTAssertTrue(CallWords.interrupt("move the first one to Friday", over: said, echoCancelled: true))
        XCTAssertTrue(CallWords.interrupt("can you move that to Friday", over: said, echoCancelled: false))
    }
}

#if os(iOS)
/// The mouth shown for a Personal Voice, which has no sound to follow.
@MainActor
final class PhoneCallTalkingMouthTests: XCTestCase {
    func testAVoiceWithoutSoundStillMovesTheMouth() {
        let opened = (0..<120).map { PhoneCall.talking(at: Double($0) / 60).open }
        XCTAssertGreaterThan(opened.max() ?? 0, 0.5)
        XCTAssertLessThan(opened.min() ?? 1, 0.1)
        XCTAssertTrue(opened.allSatisfy { $0 >= 0 && $0 <= 1 })
    }
}
#endif
