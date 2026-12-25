import Foundation
@testable import HeronPush
import XCTest
@testable import HeronPhone

/// Keeps keys in memory, and what a computer was told.
private final class Kept: PushKeys, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: Data] = [:]
    private var said: [PushAddress?] = []
    var told: [PushAddress?] { lock.withLock { said } }
    func hear(_ address: PushAddress?) { lock.withLock { said.append(address) } }
    func key(for computer: String) -> Data { lock.withLock { keys[computer, default: Data(repeating: UInt8(keys.count + 1), count: 32)] } }
    func forget(_ computer: String) { lock.withLock { keys[computer] = nil } }
}

/// The demo, but it sends notifications.
private actor NotifyingLink: HeronLink {
    let demo = DemoLink(), kept: Kept
    init(_ kept: Kept) { self.kept = kept }
    func hello() -> Hello { Hello(computer: "Mac", hosts: [], ready: true, pushRelay: URL(string: "https://push.example.com")) }
    func today() async -> Today { await demo.today() }
    func workers() async -> [Worker] { await demo.workers() }
    func conversations() async -> [Conversation] { await demo.conversations() }
    func transcript(_ id: String) async throws -> Transcript { try await demo.transcript(id) }
    func needs() async -> [Need] { await demo.needs() }
    func answer(_ need: Need, allow: Bool) async { await demo.answer(need, allow: allow) }
    func send(_ text: String, session: String?, agent: String?) async -> String { await demo.send(text, session: session, agent: agent) }
    func stop(_ session: String) async { await demo.stop(session) }
    func notify(at address: PushAddress?) { kept.hear(address) }
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { demo.events(since: since) }
}

@MainActor
final class PushTests: XCTestCase {
    /// Sealed as the computer does it (src/server/phone_push.rs): nonce, ciphertext and tag.
    private let box = "AAECAwQFBgcICQoLY6OCGXNt+3NXkIv5hzwf2M0clPpxFhtUNPRDmNm+AWmxGGaM8qpVjtScrMMu19Rdh0c5C/b5xLQTIND1gvo77SM/bpzzPWvkSVnLnELnSvDacOf+ZE5CkNOwF3h2DzJjxME2My4KcjSuTj8lXi9D8/JjArKsizqXEzI22+UU2DxhuWS3S8p5YY6PyPNZ2GUUvq+quG9BMR2bNH8d5T+xBanUABa9qElFl8KjZxg="
    private let key = Data(repeating: 7, count: 32)

    func testAnOldNotificationIsNoNews() {
        var note = PushNote(kind: .needs, title: "", body: "", level: "active", computer: "one")
        XCTAssertTrue(note.isFresh(), "an older computer doesn't say when")
        note.at = Date.now.timeIntervalSince1970 - 60
        XCTAssertTrue(note.isFresh())
        note.at = Date.now.timeIntervalSince1970 - 90_000
        XCTAssertFalse(note.isFresh())
    }

    func testACallThatComesTooLateIsAMissedOne() throws {
        let sent = Date(timeIntervalSince1970: 1_000)
        let note = try JSONDecoder().decode(PushNote.self, from: Data(#"{"kind":"call","title":"Heron is calling","body":"Your morning call","session":"","level":"time-sensitive","computer":"one","at":1000,"ring":"a1"}"#.utf8))
        XCTAssertEqual(note.now(sent.addingTimeInterval(5)), note)
        let late = note.now(sent.addingTimeInterval(60))
        XCTAssertEqual([late.kind.rawValue, late.title, late.body, late.level], ["missed_call", "Missed call", "Your morning call", "passive"])
        let target = try XCTUnwrap(PushTarget(["heron-note": note.payload]))
        XCTAssertEqual([target.kind.rawValue, target.ring, target.session], ["call", "a1", nil])
    }

    func testOnlyThePairedComputersKeyOpensANotification() throws {
        let note = try XCTUnwrap(PushNote.open(box, keys: ["other": Data(repeating: 1, count: 32), "mac-1": key]))
        XCTAssertEqual([note.kind.rawValue, note.title, note.body, note.session, note.level, note.computer], ["needs", "Willow needs your answer", "npm install sharp", "s1", "time-sensitive", "mac-1"])
        XCTAssertNil(PushNote.open(box, keys: ["mac-1": Data(repeating: 1, count: 32)]))
        XCTAssertNil(PushNote.open(box, keys: ["mac-2": key]), "one computer can't speak for another")
        XCTAssertNil(PushNote.open("bm90IGEgYm94", keys: ["mac-1": key]))
        XCTAssertEqual(PushNote.box(in: ["heron": ["v": 1, "box": box] as [String: Any]]), box)
        let target = try XCTUnwrap(PushTarget(["heron-note": note.payload]))
        XCTAssertEqual([target.computer, target.session, target.kind.rawValue], ["mac-1", "s1", "needs"])
        XCTAssertNil(PushTarget(["heron": ["box": box]]))
    }

    func testTheComputerLearnsHowToNotifyThisPhoneAndIsToldToStop() async throws {
        let kept = Kept()
        let one = Computer(id: "mac-1", name: "Mac", hosts: ["mac.local"], port: 7879, fingerprint: "A", key: "k")
        let model = PhoneModel(vault: MemoryVault([one]), pushKeys: kept, register: { "\($0.host()!)/\($1)" }, connect: { _ in NotifyingLink(kept) })
        model.resume()
        for _ in 0..<500 where model.pushRelay == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(kept.told.isEmpty, "nothing before the owner allowed notifications")
        model.pushToken = "ab12"
        for _ in 0..<500 where kept.told.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(kept.told, [PushAddress(address: "push.example.com/ab12", key: Data(repeating: 1, count: 32))])

        let there = await model.open(try XCTUnwrap(PushTarget(["heron-note": ["kind": "done", "session": "demo-dark", "computer": "mac-1"]])))
        XCTAssertTrue(there)
        XCTAssertEqual(model.transcript?.id, "demo-dark")
        let gone = await model.open(try XCTUnwrap(PushTarget(["heron-note": ["kind": "done", "session": "x", "computer": "old"]])))
        XCTAssertFalse(gone)

        model.forget("mac-1")
        for _ in 0..<500 where kept.told.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(kept.told.last, .some(nil))
    }
}
