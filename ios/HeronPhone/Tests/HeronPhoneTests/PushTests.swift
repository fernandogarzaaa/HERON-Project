import Foundation
@testable import HeronPush
import XCTest
@testable import HeronPhone

/// Keeps keys in memory, and what a computer was told.
private final class Kept: PushKeys, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: Data] = [:]
    private var said: [PushAddress?] = []
    private var connection: AsyncThrowingStream<HeronEvent, Error>.Continuation?
    private var count = 0
    private var attempts = 0
    var connections: Int { lock.withLock { count } }
    var registrations: Int { lock.withLock { attempts } }
    func startRegistration() -> Int {
        lock.withLock {
            attempts += 1
            return attempts
        }
    }
    func listen() -> AsyncThrowingStream<HeronEvent, Error> {
        AsyncThrowingStream { channel in
            let number = lock.withLock {
                connection = channel
                count += 1
                return count
            }
            channel.yield(HeronEvent("text", session: "connection-\(number)", text: "ready"))
        }
    }
    func disconnect() { lock.withLock { connection }?.finish() }
    var told: [PushAddress?] { lock.withLock { said } }
    func hear(_ address: PushAddress?) { lock.withLock { said.append(address) } }
    func key(for computer: String) -> Data { lock.withLock { keys[computer, default: Data(repeating: UInt8(keys.count + 1), count: 32)] } }
    func forget(_ computer: String) { lock.withLock { keys[computer] = nil } }
    func has(_ computer: String) -> Bool { lock.withLock { keys[computer] != nil } }
}

/// The demo, but it sends notifications.
private actor NotifyingLink: HeronLink {
    let demo = DemoLink(), kept: Kept
    private let controlled: Bool
    init(_ kept: Kept, controlled: Bool = false) { self.kept = kept; self.controlled = controlled }
    func hello() -> Hello { Hello(computer: "Mac", hosts: [], ready: true, pushRelay: URL(string: "https://push.example.com")) }
    func today() async -> Today { await demo.today() }
    func workers() async -> [Worker] { await demo.workers() }
    func conversations() async -> [Conversation] { await demo.conversations() }
    func transcript(_ id: String) async throws -> Transcript { try await demo.transcript(id) }
    func needs() async -> [Need] { await demo.needs() }
    func answer(_ need: Need, allow: Bool) async { await demo.answer(need, allow: allow) }
    func send(_ message: Outgoing) async -> String { await demo.send(message) }
    func stop(_ session: String) async { await demo.stop(session) }
    func notify(at address: PushAddress?) { kept.hear(address) }
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> {
        controlled ? kept.listen() : demo.events(since: since)
    }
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

    private func paired(_ kept: Kept, register: @escaping @Sendable (URL, String) async throws -> String) -> PhoneModel {
        let suite = "heron-notifications-\(UUID().uuidString)"
        let settings = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let reach = PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: settings)
        let queue = Outbox(folder: FileManager.default.temporaryDirectory.appending(path: suite))
        let mac = Computer(id: "one", name: "Mac", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k")
        return PhoneModel(vault: MemoryVault([mac]), pushKeys: kept, signer: OpenSigner(), settings: settings,
                          outbox: queue, reach: reach, register: register, connect: { _ in NotifyingLink(kept, controlled: true) })
    }

    func testReplacementTokenReachesAPairedComputerAcrossAutomaticReconnect() async throws {
        let kept = Kept()
        let model = paired(kept) { _, token in "route-\(token)" }
        defer { model.pause() }
        model.pushToken = "ab12"
        model.resume()
        for _ in 0..<500 where kept.told.isEmpty || model.address == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(kept.told.compactMap { $0?.address }, ["route-ab12"])
        model.pushToken = "ab12"
        kept.disconnect()
        model.pushToken = "cd34"
        for _ in 0..<500 where kept.connections < 2 || kept.told.count < 2 || model.address == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertGreaterThanOrEqual(kept.connections, 2)
        XCTAssertEqual(kept.told.compactMap { $0?.address }, ["route-ab12", "route-cd34"])
        XCTAssertEqual(model.address, "route-cd34")
    }

    func testReconnectRetriesAnOverlappingRegistrationFailureOnce() async throws {
        let kept = Kept(), started = expectation(description: "Registration pending")
        let (wait, release) = AsyncStream<Void>.makeStream()
        let model = paired(kept) { _, token in
            if kept.startRegistration() == 1 {
                started.fulfill()
                for await _ in wait {}
                throw LinkError.unreachable
            }
            return "route-\(token)"
        }
        defer { release.finish(); model.pause() }
        model.pushToken = "ab12"
        model.resume()
        await fulfillment(of: [started], timeout: 5)
        kept.disconnect()
        for _ in 0..<500 where model.live["connection-2"] == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.live["connection-2"]?.text, "ready")
        release.finish()
        for _ in 0..<500 where model.address == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.address, "route-ab12")
        kept.disconnect()
        for _ in 0..<500 where model.live["connection-3"] == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.live["connection-3"]?.text, "ready")
        XCTAssertEqual(kept.registrations, 2)
        XCTAssertEqual(kept.told.compactMap { $0?.address }, ["route-ab12"])
    }

    func testLateRegistrationCannotPublishAReplacedToken() async throws {
        let kept = Kept(), started = expectation(description: "First registration started")
        let (wait, release) = AsyncStream<Void>.makeStream()
        let model = paired(kept) { _, token in
            if token == "ab12" {
                started.fulfill()
                for await _ in wait {}
            }
            return "route-\(token)"
        }
        defer { release.finish(); model.pause() }
        model.pushToken = "ab12"
        model.resume()
        await fulfillment(of: [started], timeout: 5)
        model.pushToken = "cd34"
        release.finish()
        for _ in 0..<500 where kept.told.isEmpty || model.address == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(kept.told.compactMap { $0?.address }, ["route-cd34"])
        XCTAssertEqual(model.address, "route-cd34")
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

    func testAPhoneThatMayNotNotifySaysSoAndTheComputerIsTold() async throws {
        let kept = Kept()
        let model = paired(kept) { _, token in
            if token == "bad" { throw LinkError.unreachable }
            return "route-\(token)"
        }
        defer { model.pause() }
        XCTAssertEqual(model.notices, .waiting)
        model.mayNotify = true
        model.pushToken = "ab12"
        model.resume()
        for _ in 0..<500 where model.address == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.notices, .on)
        // Switched off in the iPhone's Settings, and on again.
        model.mayNotify = false
        for _ in 0..<500 where kept.told.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(kept.told.last, .some(nil))
        XCTAssertEqual(model.notices, .off)
        model.mayNotify = true
        for _ in 0..<500 where model.address == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(kept.told.last, PushAddress(address: "route-ab12", key: Data(repeating: 1, count: 32)))
        XCTAssertEqual(model.notices, .on)
        // The relay refuses, or Apple does.
        model.pushToken = "bad"
        for _ in 0..<500 where model.notices != .failed { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.notices, .failed)
    }

    func testATappedQuestionNamesItself() throws {
        var note = PushNote(kind: .needs, title: "", body: "", level: "active", computer: "one")
        XCTAssertNil(try XCTUnwrap(PushTarget(["heron-note": note.payload])).need)
        note.need = "parked-7"
        XCTAssertEqual(try XCTUnwrap(PushTarget(["heron-note": note.payload])).need, "parked-7")
    }

    func testPairingTheSameComputerAgainEndsTheOldPairingsNotifications() async throws {
        let old = Kept(), new = Kept()
        let suite = "heron-notifications-\(UUID().uuidString)"
        let settings = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let one = Computer(id: "one", name: "Mac", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k")
        let model = PhoneModel(vault: MemoryVault([one]), pushKeys: old, signer: OpenSigner(), settings: settings,
                               outbox: Outbox(folder: FileManager.default.temporaryDirectory.appending(path: suite)),
                               reach: PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: settings),
                               connect: { NotifyingLink($0.id == "one" ? old : new) })
        _ = old.key(for: "one")
        try model.keep(Computer(id: "two", name: "Mac", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k2"))
        XCTAssertFalse(old.has("one"), "what the old pairing still sends can't be opened")
        for _ in 0..<500 where old.told.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(old.told, [nil], "the computer is told over the old pairing")
        XCTAssertTrue(new.told.isEmpty)
    }
}
