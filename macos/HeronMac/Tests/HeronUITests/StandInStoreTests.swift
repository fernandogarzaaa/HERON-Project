import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class StandInStoreTests: XCTestCase {
    private func makeClient() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
    }

    private nonisolated static func report(on: Bool = true, left: Int, note: String = "null") -> Data {
        let guess = { (id: String, answer: Bool) in #"{"id":"\#(id)","kind":"Commands","title":"Run a command: git push","asked":10,"outside":true,"answer":\#(answer),"guess":true,"sure":80,"why":"You often push.","before":\#(answer)}"# }
        return Data(#"{"on":\#(on),"daily":100,"left_today":60,"answered":42,"to_guess":\#(left),"calls":\#((left + 9) / 10),"dollars":0.041,"has_guesses":true,"waiting":2,"before":1,"score":{"total":40,"right":33,"yes":30,"yes_right":29,"no":10,"no_right":4,"verdict":"no_better"},"kinds":[{"kind":"Commands","last":20,"right":17,"no":4,"no_right":1}],"guesses":[\#(guess("step-2", true)),\#(guess("step-1", false))],"note":\#(note)}"#.utf8)
    }

    /// What the store asked for, and how many questions are left, across the client's threads.
    private final class Core: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [StandInRequest] = []
        private var left: Int
        init(left: Int) { self.left = left }
        var requests: [StandInRequest] { lock.withLock { asked } }
        func answer(_ request: StandInRequest, step: Int = 10) -> Int {
            lock.withLock {
                asked.append(request)
                if request == .guess { left = max(0, left - step) }
                return left
            }
        }
    }

    func test_eachRequestNamesItsRouteAndBody() {
        XCTAssertEqual(StandInRequest.show.wire.path, "/stand-in")
        XCTAssertNil(StandInRequest.show.wire.body)
        XCTAssertEqual(StandInRequest.guess.wire.path, "/stand-in/guess")
        XCTAssertEqual(StandInRequest.settings(on: nil, daily: 50).wire.body, .object(["daily": .number(50)]), "only what changed is sent")
        XCTAssertEqual(StandInRequest.forget.wire.body, .object(["forget": .bool(true)]))
    }

    func test_startTurnsItOnAndGoesOnUntilNothingIsLeft() async {
        let client = makeClient(), core = Core(left: 25)
        client.interceptStandIn { Self.report(left: core.answer($0)) }
        let store = StandInStore(client: client)
        await store.start()
        XCTAssertEqual(core.requests, [.settings(on: true, daily: nil), .guess, .guess, .guess])
        XCTAssertNil(store.error)
        XCTAssertFalse(store.isGuessing)
        XCTAssertEqual(store.report.toGuess, 0)
        XCTAssertEqual(store.shown.map(\.id), ["step-1"], "the wrong ones first")
        store.showsAll = true
        XCTAssertEqual(store.shown.map(\.id), ["step-2", "step-1"])
    }

    func test_guessingStopsWhenHeronSaysWhyOrNothingMoves() async {
        for (note, step) in [(#""Today's limit is used up.""#, 10), ("null", 0)] {
            let client = makeClient(), core = Core(left: 50)
            client.interceptStandIn { Self.report(left: core.answer($0, step: step), note: note) }
            let store = StandInStore(client: client)
            await store.load()
            await store.guess()
            XCTAssertEqual(core.requests, [.show, .guess])
        }
    }

    func test_turnedOffItNeverAsksTheModel() async {
        let client = makeClient(), core = Core(left: 50)
        client.interceptStandIn { Self.report(on: false, left: core.answer($0)) }
        let store = StandInStore(client: client)
        await store.load()
        await store.guess()
        XCTAssertEqual(core.requests, [.show])
    }

    func test_theWordsSayWhatTheNumbersMean() async throws {
        let client = makeClient()
        client.interceptStandIn { _ in Self.report(left: 25) }
        let report = try await client.standInReport()
        XCTAssertEqual(StandInWords.work(report), "25 questions to guess. That takes 3 requests to your AI model, about $0.04.")
        XCTAssertEqual(StandInWords.verdict(report.score), "Always guessing yes would have got 30 right. So Heron doesn't know you better than that yet.")
        XCTAssertEqual(StandInWords.result(report.guesses[0]), "You said yes, as Heron guessed.")
        XCTAssertEqual(StandInWords.result(report.guesses[1]), "You said no. Heron guessed yes, 80% sure.")
        let empty = try await makeClient().standInReport()
        XCTAssertEqual(StandInWords.work(empty), "Heron hasn't asked you anything yet. It guesses as soon as it does.")
        XCTAssertTrue(StandInWords.verdict(empty.score).hasPrefix("Too early"))
    }
}
