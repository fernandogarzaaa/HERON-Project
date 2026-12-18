import XCTest
import HeronCore
@testable import HeronUI

/// Properties for the plan sheet's poll (audit B4, #222 review). The ledger is
/// orchestrate/heron-fixall/bug-properties.md.
@MainActor final class BugPropertiesUITests: XCTestCase {
    private struct Seeded {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
        mutating func chance(_ oneIn: Int) -> Bool { below(oneIn) == 0 }
        mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
    }

    private actor Script {
        var next: (Bool, String) = (true, "running")
        func set(_ works: Bool, _ phase: String) { next = (works, phase) }
        func take() -> (Bool, String) { next }
    }

    nonisolated private static func detail(_ phase: String) -> Data {
        Data("""
        {"execution":{"id":"e1","task_id":1,"project_id":null,"schedule_id":null,"session_id":"s","phase":"\(phase)",
        "workflow":null,"inputs":null,"criteria":[],"definition_hash":"h","created_at":1,"updated_at":1},"steps":[],"checks":[]}
        """.utf8)
    }

    /// For every run of working and failing polls: the warning shows exactly when the last
    /// `pollFailureLimit` polls all failed, a working poll clears it, a poll never takes the busy flag
    /// and never wipes the message the owner is reading, and the data shown is the last that worked.
    func test_aPollWarnsOnlyAfterRepeatedFailuresAndNeverTouchesTheOwnersError() async throws {
        var warned = 0
        for seed in 0..<150 as Range<UInt64> {
            var r = Seeded(seed: seed)
            let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
            let script = Script()
            let phases = ["running", "verifying", "waiting_approval"]
            client.interceptIntelligence { request in
                guard case .execution = request else { return nil }
                let (works, phase) = await script.take()
                if works { return Self.detail(phase) }
                throw CoreError.failed("down")
            }
            let store = IntelligenceStore(client: client)
            await store.openExecution(id: "e1")
            await store.saveProject(name: "", summary: "")
            let message = store.error
            XCTAssertNotNil(message, "seed \(seed)")
            var failuresInARow = 0
            var lastGood = "running"
            for _ in 0..<(1 + r.below(12)) {
                let works = !r.chance(2)
                let phase = r.pick(phases)
                await script.set(works, phase)
                await store.refreshExecution(id: "e1")
                if works { failuresInARow = 0; lastGood = phase } else { failuresInARow += 1 }
                let ctx = "seed \(seed) failures in a row \(failuresInARow)"
                XCTAssertEqual(store.pollWarning != nil, failuresInARow >= IntelligenceStore.pollFailureLimit, ctx)
                XCTAssertEqual(store.error, message, "\(ctx): a poll changed the error the owner is reading")
                XCTAssertFalse(store.busy, ctx)
                XCTAssertEqual(store.detail?.execution.phase.rawValue, lastGood, "\(ctx): the data is not the last that worked")
                if store.pollWarning != nil { warned += 1 }
            }
        }
        XCTAssertGreaterThan(warned, 20)
    }

    /// A memory's earlier wordings show as the words themselves, never as quoted or escaped JSON,
    /// whether the core sends a plain string or an object holding the wording.
    func test_anEarlierWordingIsShownAsItsOwnText() {
        let pieces = ["Lisbon", " ", "\"", "\\", "\n", "é", "{", "}", "[x]", "Dr Lee", "日本", "'"]
        for seed in 0..<400 as Range<UInt64> {
            var r = Seeded(seed: seed)
            let text = (0..<(1 + r.below(8))).map { _ in r.pick(pieces) }.joined()
            XCTAssertEqual(MemoryExplanationView.historyText(.string(text)), text, "seed \(seed)")
            XCTAssertEqual(MemoryExplanationView.historyText(.object(["content": .string(text)])), text, "seed \(seed)")
        }
    }

    /// The trigger sheet's Create button needs a name and a prompt, and nothing about the pattern:
    /// an empty pattern is valid. Every combination of the four conditions.
    func test_createNeedsOnlyANameAndAPromptAndNothingRunning() {
        for name in ["", "Mail"] {
            for prompt in ["", "Summarise"] {
                for busy in [true, false] {
                    for created in [true, false] {
                        let expected = !name.isEmpty && !prompt.isEmpty && !busy && !created
                        XCTAssertEqual(IntelligenceTriggerView.canCreate(name: name, prompt: prompt, busy: busy, created: created), expected, "name \(name.debugDescription) prompt \(prompt.debugDescription) busy \(busy) created \(created)")
                    }
                }
            }
        }
    }
}
