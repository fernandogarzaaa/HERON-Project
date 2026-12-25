@testable import HeronPhone
import XCTest

final class DemoVoicesTests: XCTestCase {
    func test_everyLineIsRecordedInEveryVoice() throws {
        for voice in DemoVoices.voices {
            for text in DemoVoices.lines.keys {
                let sound = try XCTUnwrap(DemoVoices.sound(text, voice: voice), "\(voice): \(text)")
                XCTAssertGreaterThan(sound.count, 24_000, "\(voice): \(text)")
            }
        }
        XCTAssertNil(DemoVoices.sound("Something else.", voice: "af_heart"))
    }

    /// A line changed in the demo without a new recording would fall back to the phone's own voice.
    func test_theDemoSpeaksItsOwnAnswers() async throws {
        let demo: any HeronLink = DemoLink()
        for worker in try await demo.workers() {
            for sentence in SentenceSplitter.split("Hi, it's \(worker.name). I'm listening.") {
                let sound = try await demo.speak(sentence, agent: worker.id)
                XCTAssertNotNil(sound, sentence)
            }
        }
        for words in ["a", "ab", "abc"] {
            for try await event in try await demo.say(Said(text: words, agent: "heron", session: nil, start: 0, end: 1, interrupted: false)) where event.type == "text" {
                for sentence in SentenceSplitter.split(event.text ?? "") {
                    let sound = try await demo.speak(sentence, agent: "heron")
                    XCTAssertNotNil(sound, sentence)
                }
            }
        }
    }
}
