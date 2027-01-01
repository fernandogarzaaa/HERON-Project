import HeronInspector
import XCTest
@testable import HeronPhone

final class PhoneCitationTests: XCTestCase {
    func testOnlyRepliesOfferTheirOwnSourceMarks() throws {
        let row = #"{"number":1,"mark":9,"name":"Travel/Train.txt","quote":"Old fare","path":"Hidden details"}"#
        let payload = #"{"id":"trip","title":"Train","busy":false,"team":false,"messages":[{"role":"user","content":"Fare?","sources":[\#(row)]},{"role":"assistant","content":"See [1].","sources":[\#(row)]},{"role":"assistant","content":"No sources"}]}"#
        let transcript = try JSONDecoder().decode(Transcript.self, from: Data(payload.utf8))
        let lines = transcript.lines
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines.map { $0.sources.map(\.mark) }, [[], [9], []])
        let source = try XCTUnwrap(lines[1].sources.first)
        XCTAssertEqual(source.fileName, "Train.txt")
        XCTAssertEqual(source.number, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: source.request(in: "trip")) as? [String: Any])
        XCTAssertEqual(body["session_id"] as? String, "trip")
        XCTAssertEqual(body["mark"] as? Int, 9)
        XCTAssertEqual(body.count, 2)
    }

    func testUncheckedOrUnknownResponsesCannotShowAnExcerpt() throws {
        for state in ["changed", "missing", "unavailable", "ok", "new-server-status"] {
            let data = Data(#"{"status":"\#(state)","quote":"stale answer","place":"line 7"}"#.utf8)
            let checked = try JSONDecoder().decode(CheckedCitation.self, from: data)
            XCTAssertNil(checked.quote)
        }
    }

    @MainActor
    private func phone(_ link: CitationComputer) async throws -> PhoneModel {
        let mac = Computer(id: "one", name: "One", hosts: [], port: 7879, fingerprint: "A", key: "paired")
        let settings = try XCTUnwrap(UserDefaults(suiteName: "citation-\(UUID())"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let reach = PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: settings)
        let model = PhoneModel(vault: MemoryVault([mac]), pushKeys: OfficeKeys(), signer: OpenSigner(),
                               settings: settings, outbox: Outbox(folder: folder), reach: reach, connect: { _ in link })
        model.resume()
        let awake = await model.wakes(within: 5)
        XCTAssertTrue(awake)
        await model.open("trip")
        return model
    }

    @MainActor
    func testOlderReadCannotRestoreASourceRemovedByTheNextReadOfTheSameConversation() async throws {
        let link = CitationComputer()
        let model = try await phone(link)
        defer { model.pause() }
        let source = try XCTUnwrap(model.transcript?.lines.first?.sources.first)
        let selection = model.linkSelection
        let data = try await model.citation(source, in: "trip", selection: selection)
        XCTAssertEqual(try JSONDecoder().decode(CheckedCitation.self, from: data).quote, "Fare 9")
        link.duringRead = {
            link.showsSource = false
            await model.open("trip")
        }
        await model.refresh()
        XCTAssertEqual(model.transcript?.lines.first?.text, "Updated reply")
        XCTAssertEqual(model.transcript?.lines.first?.sources, [])
        let stale = try? await model.citation(source, in: "trip", selection: selection)
        XCTAssertNil(stale)
        XCTAssertEqual(link.requests, 1)
    }

    @MainActor
    func testConversationRejectsSourcesFromADifferentThread() async throws {
        let link = CitationComputer()
        let model = try await phone(link)
        defer { model.pause() }
        let source = try XCTUnwrap(model.transcript?.lines.first?.sources.first)
        let selection = model.linkSelection
        await model.open("different")
        XCTAssertNil(model.transcript)
        XCTAssertNotNil(model.problem)
        let stale = try? await model.citation(source, in: "trip", selection: selection)
        XCTAssertNil(stale)
        XCTAssertEqual(link.requests, 0)
    }

    @MainActor
    func testLosingThePairingDuringARefreshRemovesTheOpenSource() async throws {
        let link = CitationComputer()
        let model = try await phone(link)
        defer { model.pause() }
        let source = try XCTUnwrap(model.transcript?.lines.first?.sources.first)
        let selection = model.linkSelection
        link.revoked = true
        await model.refresh()
        XCTAssertEqual(model.status, .notPaired("Pair again."))
        XCTAssertNil(model.transcript)
        let stale = try? await model.citation(source, in: "trip", selection: selection)
        XCTAssertNil(stale)
        XCTAssertEqual(link.requests, 0)
    }
}

@MainActor
private final class CitationComputer: HeronLink {
    var showsSource = true
    var revoked = false
    var duringRead: (() async -> Void)?
    var requests = 0

    func transcript(_ id: String) async throws -> Transcript {
        if revoked { throw LinkError.notPaired("Pair again.") }
        let reply = showsSource
            ? #"{"role":"assistant","content":"See [1].","sources":[{"number":1,"mark":9,"name":"Train.txt"}]}"#
            : #"{"role":"assistant","content":"Updated reply"}"#
        let payload = #"{"id":"trip","title":"Train","busy":false,"team":false,"messages":[\#(reply)]}"#
        let read = duringRead
        duringRead = nil
        await read?()
        return try JSONDecoder().decode(Transcript.self, from: Data(payload.utf8))
    }

    func citation(_ source: FileCitation, in session: String) async throws -> Data {
        requests += 1
        return Data(#"{"status":"current","quote":"Fare 9","place":"Line 1"}"#.utf8)
    }

    func hello() -> Hello { Hello(computer: "One", hosts: [], ready: true) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) {}
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { _ in } }
}
