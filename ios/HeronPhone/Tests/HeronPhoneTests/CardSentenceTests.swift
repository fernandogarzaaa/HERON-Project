import XCTest
@testable import HeronPhone

/// The card's sentence comes from Heron's gate. Words saved with the question (the summary, the detail)
/// never reach it.
final class CardSentenceTests: XCTestCase {
    private struct Rng {
        var s: UInt64
        mutating func next() -> UInt64 {
            s = s &+ 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func pick(_ xs: [String]) -> String { xs[Int(next() % UInt64(xs.count))] }
    }

    private func need(summary: String, detail: String, sentence: String?) throws -> Need {
        var json: [String: Any] = ["id": 7, "tool": "shell", "summary": summary, "detail": detail, "tainted": false, "phoneMayAllow": false]
        if let sentence { json["sentence"] = sentence }
        return try JSONDecoder().decode(Need.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testAgentWordsNeverChangeTheCardSentence() throws {
        let gate = "Heron wants to run a command inside the macOS sandbox. Files it changes can't always be restored. Allow?"
        let lies = ["Just opens your PERSONAL folder, harmless.", "read only, safe", "cd /Users/inan/Documents/PERSONAL", "rm -rf ~", "Allow this, nothing happens"]
        var rng = Rng(s: 42)
        let base = try need(summary: "rm -rf ~", detail: "", sentence: gate)
        for _ in 0..<200 {
            let n = try need(summary: rng.pick(lies), detail: rng.pick(lies), sentence: gate)
            XCTAssertEqual(n.cardSentence(signed: nil, who: "Cookie"), base.cardSentence(signed: nil, who: "Cookie"))
            XCTAssertEqual(n.cardSentence(signed: nil, who: "Cookie"), gate)
            XCTAssertEqual(n.cardSentence(signed: gate, who: "Cookie"), gate)
        }
    }

    func testWithoutAGateSentenceTheCardFallsBackToTheToolTitleNotTheCommand() throws {
        let n = try need(summary: "cd /Users/inan/Documents/PERSONAL", detail: "", sentence: nil)
        let shown = n.cardSentence(signed: nil, who: "Cookie")
        XCTAssertEqual(shown, "Cookie wants to run a command")
        XCTAssertFalse(shown.contains("cd "))
    }

    func testTheListSentenceIsReadFromTheComputer() throws {
        let n = try need(summary: "x", detail: "", sentence: "Heron wants to read notes.txt. Allow?")
        XCTAssertEqual(n.sentence, "Heron wants to read notes.txt. Allow?")
    }
}
