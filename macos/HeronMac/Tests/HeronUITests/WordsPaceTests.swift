import HeronCore
import XCTest
@testable import HeronUI

/// A growing reply is drawn a few times a second, not once for each piece a model sends, and nothing in it changes places.
@MainActor
final class WordsPaceTests: XCTestCase {
    private func model() async throws -> (AppModel, String) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        try await client.acceptRiskNotice(version: 3)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.startEvents()
        await model.chat.send("Tell me about herons")
        for _ in 0..<400 where model.chat.isRunning || model.chat.messages.last?.role != .assistant { try await Task.sleep(nanoseconds: 20_000_000) }
        let session = try XCTUnwrap(model.chat.currentSessionID)
        try await Task.sleep(for: AppModel.wordsPace * 2)
        model.route(CoreEvent(sessionID: session, runID: "pace", kind: .session(id: session, runID: "pace")))
        return (model, session)
    }

    private func text(_ model: AppModel) -> String { model.chat.messages.last { $0.role == .assistant }?.text ?? "" }

    func test_manyPiecesAtOnceAreShownTogether() async throws {
        let (model, session) = try await model()
        defer { model.stopEvents() }
        let before = text(model)
        for i in 0..<5 { model.route(CoreEvent(sessionID: session, runID: "pace", kind: .text("\(i)"))) }
        XCTAssertEqual(text(model), before + "0", "the first words show at once, the rest a moment later together")
        for _ in 0..<100 where text(model) == before + "0" { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(text(model), before + "01234")
    }

    func test_whatHappensNextWaitsForTheWordsBeforeIt() async throws {
        let (model, session) = try await model()
        defer { model.stopEvents() }
        let before = text(model)
        for word in ["I will ", "look ", "it up."] { model.route(CoreEvent(sessionID: session, runID: "pace", kind: .text(word))) }
        model.route(CoreEvent(sessionID: session, runID: "pace", kind: .toolStart(id: "pace-step", name: "web_search", summary: "Searching", risk: "low")))
        let message = try XCTUnwrap(model.chat.messages.last { $0.role == .assistant })
        XCTAssertEqual(message.text, before + "I will look it up.")
        XCTAssertEqual(message.settledCharacters, message.text.count, "the words belong before the step")
    }

    func test_wordsKeptBackAreNotLostWhenListeningStops() async throws {
        let (model, session) = try await model()
        let before = text(model)
        for word in ["a", "b", "c"] { model.route(CoreEvent(sessionID: session, runID: "pace", kind: .text(word))) }
        model.stopEvents()
        XCTAssertEqual(text(model), before + "abc")
    }
}
