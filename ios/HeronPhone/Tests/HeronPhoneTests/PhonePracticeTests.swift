import HeronPractice
import HeronPush
import XCTest
@testable import HeronPhone

final class PhonePracticeTransportTests: XCTestCase {
    func testPairedRequestsKeepTheIDInOneSegmentAndWordsOutOfTheURL() throws {
        let setup = PracticeSetup(kind: "interview", person: "maple", about: "A design job", minutes: 10)
        let requests: [(PracticeRequest, String, String, TimeInterval)] = [
            (.room, "GET", "", 60),
            (.one("a/b"), "GET", "/a%2Fb", 60),
            (.start(setup), "POST", "", 75),
            (.say("a/b", text: "My answer?", after: 1, cutIn: true, turnID: "one"), "POST", "/a%2Fb/say", 75),
            (.finish("a/b"), "POST", "/a%2Fb/finish", 200),
            (.discardEmpty("a/b"), "POST", "/a%2Fb/discard-empty", 60),
            (.delete("a/b"), "DELETE", "/a%2Fb", 60),
        ]
        for address in [ComputerLink.Address(host: "mac.local", port: 7879), .init(host: "127.0.0.1", port: 58000)] {
            for (request, verb, path, timeout) in requests {
                let outgoing = try ComputerLink.request(address, practice: request, key: "paired")
                XCTAssertEqual(outgoing.url?.absoluteString, "https://\(address.host):\(address.port)/api/practice\(path)")
                XCTAssertEqual(outgoing.value(forHTTPHeaderField: "x-heron-token"), "paired")
                XCTAssertEqual(outgoing.httpMethod, verb)
                XCTAssertEqual(outgoing.timeoutInterval, timeout)
                if verb == "POST" {
                    XCTAssertEqual(outgoing.value(forHTTPHeaderField: "Content-Type"), "application/json")
                    let data = try XCTUnwrap(outgoing.httpBody)
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                    switch request {
                    case .say:
                        XCTAssertEqual(body["turn_id"] as? String, "one")
                        XCTAssertEqual(body["text"] as? String, "My answer?")
                        XCTAssertEqual(body["cut_in"] as? Bool, true)
                        XCTAssertEqual(body["after"] as? Int, 1)
                    case .start: XCTAssertEqual(body["about"] as? String, "A design job")
                    default: XCTAssertTrue(body.isEmpty)
                    }
                } else { XCTAssertNil(outgoing.httpBody) }
            }
        }
    }
}

private struct PracticeKeys: PushKeys {
    func key(for computer: String) throws -> Data { throw LinkError.unreachable }
    func forget(_ computer: String) {}
}

private actor RehearsalLink: HeronLink {
    private(set) var requests: [PracticeRequest] = []
    private(set) var agentMessages = 0
    let respond: @Sendable (PracticeRequest) async throws -> Data?

    init(respond: @escaping @Sendable (PracticeRequest) async throws -> Data? = { _ in nil }) {
        self.respond = respond
    }

    func hello() -> Hello { Hello(computer: "Mac", hosts: [], ready: true, ai: ["Practice provider"]) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    private var whenReading: (@Sendable () async -> Void)?
    func beforeReading(_ action: @escaping @Sendable () async -> Void) { whenReading = action }

    func transcript(_ id: String) async -> Transcript {
        let action = whenReading
        whenReading = nil
        await action?()
        return Transcript(id: id, title: "Rehearsal", messages: [], busy: false, team: false)
    }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) throws { throw LinkError.unreachable }
    func send(_ message: Outgoing) throws -> String { agentMessages += 1; throw LinkError.unreachable }
    func say(_ said: Said) throws -> AsyncThrowingStream<HeronEvent, Error> { agentMessages += 1; throw LinkError.unreachable }
    func speak(_ text: String, agent: String) throws -> Data? { agentMessages += 1; throw LinkError.unreachable }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { _ in } }

    private var onPickup: (@Sendable () async throws -> Void)?
    private(set) var pickups: [String] = []

    func onNextPickup(_ action: @escaping @Sendable () async throws -> Void) { onPickup = action }

    func endRing(_ id: String, _ how: Ringing.End) async throws -> Opening {
        pickups.append(id)
        let reply = onPickup
        onPickup = nil
        try await reply?()
        return Opening(agent: "willow", text: "A call from the first computer.")
    }

    func practice(_ request: PracticeRequest) async throws -> Data {
        requests.append(request)
        if let reply = try await respond(request) { return reply }
        switch request {
        case .room:
            return Data(#"""
            {"kinds":[{"id":"interview","title":"Interview","ask":"What is the job?","example":"A designer."}],
             "people":[{"id":"maple","name":"Maple","manner":"Kind and patient.",
             "look":{"body":"bear","wear":"scarf"},"voice":{"engine":"kokoro","voice_id":"bf_emma"}}],
             "practices":[{"id":"p1","kind":"interview","person":"maple","about":"A design job","minutes":10,
              "started_at":1798000000,"ended_at":1798000600,"has_feedback":true,"headline":"A clear result."}]}
            """#.utf8)
        case .start: return Self.session(answered: false)
        case .say: return Self.session(answered: true)
        case .one, .finish: return Self.session(answered: true, finished: true)
        case .delete, .discardEmpty: return Data()
        }
    }

    static func session(answered: Bool, finished: Bool = false) -> Data {
        let answer = answered ? #",{"you":true,"text":"I led three projects."},{"you":false,"text":"What changed?"}"# : ""
        let feedback = finished ? #"{"summary":"A clear result.","good":[{"quote":"I led three projects.","note":"Specific.","instead":""}],"better":[],"next":"Say what changed."}"# : "null"
        let now = Int(Date.now.timeIntervalSince1970)
        return Data(#"""
        {"id":"p1","kind":"interview","person":"maple","about":"A design job","minutes":10,
         "started_at":\#(now),"ended_at":\#(finished ? String(now) : "null"),
         "lines":[{"you":false,"text":"What have you done?"}\#(answer)],"feedback":\#(feedback),
         "numbers":{"your_words":\#(answered ? 4 : 0),"your_share":\#(answered ? 40 : 0),"longest_answer":\#(answered ? 4 : 0),
         "questions":0,"hedges":0,"cut_in":0},"rubric":{"earned":\#(answered ? 1 : 0),"possible":1,
         "criteria":[{"id":"detail","title":"Give a concrete example","met":\#(answered),"tip":"Try a number.",
         "evidence":\#(answered ? #""I led three projects.""# : "null")}]}}
        """#.utf8)
    }
}

@MainActor
final class PhonePracticeTests: XCTestCase {
    private func phone(_ link: RehearsalLink, vault: (any ComputerVault)? = nil) -> PhoneModel {
        let mac = Computer(id: "one", name: "Mac", hosts: ["mac.local"], port: 7879, fingerprint: "A", key: "paired")
        let suite = "phone-practice-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let reach = PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: defaults)
        let outbox = Outbox(folder: URL.applicationSupportDirectory.appending(path: suite))
        return PhoneModel(vault: vault ?? MemoryVault([mac]), pushKeys: PracticeKeys(), signer: OpenSigner(),
                          settings: defaults, outbox: outbox, reach: reach, connect: { _ in link })
    }

    private func ready(_ model: PhoneModel, allow: Bool = true) async throws -> PracticeStore {
        model.resume()
        let awake = await model.wakes(within: 5)
        XCTAssertTrue(awake)
        if allow { model.allowAI() }
        let store = try XCTUnwrap(model.practice)
        await store.load()
        store.about = "A design job"
        return store
    }

    func testOnlyTheSelectedCharactersVoiceIsRequestedOverThePairedRoute() async throws {
        let model = phone(RehearsalLink())
        defer { model.pause() }
        let store = try await ready(model)
        let character = try XCTUnwrap(store.person)
        let request = ComputerLink.request(.init(host: "mac.local", port: 7879), practiceSpeech: "A+B & C?", as: character, key: "paired")
        let url = try XCTUnwrap(request.url)
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "https")
        XCTAssertEqual(parts.path, "/api/voice/speak")
        XCTAssertTrue(parts.percentEncodedQuery?.contains("A%2BB") == true)
        XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "text", value: "A+B & C?"),
                                          URLQueryItem(name: "engine", value: "kokoro"),
                                          URLQueryItem(name: "voice_id", value: "bf_emma")])
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-heron-token"), "paired")
        XCTAssertNil(request.httpBody)
    }

    func testTextStaysInPracticeAndKeepsItsScoreAndCoaching() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let store = try await ready(model)
        await store.start(.text)
        XCTAssertTrue(model.isPracticing)
        XCTAssertFalse(store.isVoice)
        store.draft = "I led three projects."
        await store.sendText()
        XCTAssertEqual(store.practice?.rubric.earned, 1)
        XCTAssertEqual(store.practice?.rubric.criteria.first?.evidence, "I led three projects.")
        model.pause()
        XCTAssertTrue(store.isOn)
        model.resume()
        await store.end()
        XCTAssertFalse(model.isPracticing)
        XCTAssertEqual(store.shown?.feedback?.good.first?.quote, "I led three projects.")
        store.close()
        await store.open("p1")
        XCTAssertEqual(store.shown?.feedback?.next, "Say what changed.")
        let messages = await link.agentMessages
        XCTAssertEqual(messages, 0)
    }

    func testOpeningANotificationCannotNavigateAfterTheSelectionChanges() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        _ = try await ready(model)
        let target = try XCTUnwrap(PushTarget(["heron-note": ["computer": "one", "session": "local", "kind": "done"]]))
        let first = await model.open(target)
        XCTAssertTrue(first)
        XCTAssertEqual(model.transcript?.id, "local")
        await link.beforeReading { await model.choose(PhoneModel.demoID) }
        let late = await model.open(target)
        XCTAssertFalse(late)
        XCTAssertEqual(model.chosen, PhoneModel.demoID)
        XCTAssertNil(model.openID)
        XCTAssertNil(model.transcript)
    }

    func testTheConnectionAndConsentAreRequiredBeforeSendingAndAfterAnAnswer() async throws {
        let sent = expectation(description: "The Mac received an approved answer")
        let (waiting, reply) = AsyncStream<Data>.makeStream()
        defer { reply.finish() }
        let link = RehearsalLink { request in
            guard case .say = request else { return nil }
            sent.fulfill()
            for await data in waiting { return data }
            throw CancellationError()
        }
        let model = phone(link)
        defer { model.pause() }
        let idle = try XCTUnwrap(model.practice)
        await idle.load()
        XCTAssertNotNil(idle.note)
        let before = await link.requests
        XCTAssertTrue(before.isEmpty)
        let store = try await ready(model, allow: false)
        model.asksAI = false
        await store.start(.text)
        XCTAssertTrue(model.asksAI)
        XCTAssertFalse(store.isOn)
        let denied = await link.requests
        XCTAssertEqual(denied, [.room])
        model.allowAI()
        await store.start(.text)
        store.draft = "I led three projects."
        let answer = Task { await store.sendText() }
        await fulfillment(of: [sent], timeout: 5)
        model.stopAI()
        reply.yield(RehearsalLink.session(answered: true))
        await answer.value
        XCTAssertEqual(store.practice?.lines.count, 1)
        XCTAssertEqual(store.pending, "I led three projects.")
        XCTAssertNotNil(store.problem)
    }

    private struct LockedList: ComputerVault {
        func load() -> [Computer] {
            ["one", "two"].map {
                Computer(id: $0, name: "Mac", hosts: [], port: 7879, fingerprint: $0, key: "paired")
            }
        }
        func save(_ list: [Computer]) throws { throw LinkError.refused("The list is locked.") }
    }

    func testARejectedComputerChoicePreservesTheLivePracticeAndDraft() async throws {
        let link = RehearsalLink()
        let model = phone(link, vault: LockedList())
        defer { model.pause() }
        let room = try await ready(model)
        await room.start(.text)
        XCTAssertTrue(room.isOn)
        room.draft = "I led three projects."
        let target = try XCTUnwrap(PushTarget(["heron-note": ["computer": "two", "kind": "needs"]]))
        let opened = await model.open(target)
        XCTAssertFalse(opened)
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(model.chosen, "one")
        XCTAssertTrue(model.practice === room)
        XCTAssertEqual(model.status, .awake)
        XCTAssertTrue(room.isOn)
        XCTAssertEqual(room.draft, "I led three projects.")
        await room.sendText()
        XCTAssertEqual(room.practice?.rubric.earned, 1)
    }

    func testChangingComputersAndForgettingClearsDraftsAndLateReplies() async throws {
        let sent = expectation(description: "First computer is reading practice history")
        let (waiting, reply) = AsyncStream<Data>.makeStream()
        defer { reply.finish() }
        let link = RehearsalLink { request in
            guard case .one = request else { return nil }
            sent.fulfill()
            for await data in waiting { return data }
            throw CancellationError()
        }
        let model = phone(link)
        defer { model.pause() }
        let old = try await ready(model)
        let task = Task { await old.open("p1") }
        await fulfillment(of: [sent], timeout: 5)
        model.choose(PhoneModel.demoID)
        XCTAssertNil(model.practice)
        XCTAssertTrue(old.about.isEmpty)
        XCTAssertTrue(old.room.practices.isEmpty)
        model.choose("one")
        let current = try await ready(model)
        reply.yield(RehearsalLink.session(answered: true, finished: true))
        await task.value
        XCTAssertNil(old.shown)
        XCTAssertNil(current.shown)
        model.forget("one")
        XCTAssertNil(model.practice)
        XCTAssertTrue(current.room.people.isEmpty)
        XCTAssertTrue(current.about.isEmpty)
    }

    func testTwoAnswersToOneRingOnlyPickItUpOnce() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let call = try XCTUnwrap(PushTarget(["heron-note": ["computer": "one", "ring": "a", "kind": "call"]]))
        await link.onNextPickup {
            let duplicate = await model.answer(call)
            XCTAssertNil(duplicate)
        }
        let first = await model.answer(call)
        XCTAssertEqual(first?.agent, "willow")
        let pickups = await link.pickups
        XCTAssertEqual(pickups, ["a"])
    }

    func testCancelledNotificationCannotChangeComputerOrAnswer() async throws {
        let link = RehearsalLink()
        let vault = MemoryVault(LockedList().load())
        let model = phone(link, vault: vault)
        defer { model.pause() }
        let other = try XCTUnwrap(PushTarget(["heron-note": ["computer": "two", "ring": "b", "kind": "call"]]))
        let call = try XCTUnwrap(PushTarget(["heron-note": ["computer": "one", "ring": "a", "kind": "call"]]))
        let cancelled = Task { @MainActor in
            let answer = await model.answer(call)
            let opened = await model.open(other)
            return (answer, opened)
        }
        cancelled.cancel()
        let (answer, opened) = await cancelled.value
        XCTAssertNil(answer)
        XCTAssertFalse(opened)
        XCTAssertEqual(model.chosen, "one")
        XCTAssertEqual(try vault.load().first?.id, "one")
        let pickups = await link.pickups
        XCTAssertTrue(pickups.isEmpty)
    }

    func testVoicePreviewBlocksACallBeforeItCanSwitchComputers() async throws {
        let link = RehearsalLink()
        let model = phone(link, vault: MemoryVault(LockedList().load()))
        defer { model.pause() }
        let target = try XCTUnwrap(PushTarget(["heron-note": ["computer": "two", "ring": "b", "kind": "missed_call"]]))
        model.voicePickerBusy = true
        let blocked = await model.open(target)
        XCTAssertFalse(blocked)
        XCTAssertEqual(model.chosen, "one")
        model.voicePickerBusy = false
        let opened = await model.open(target)
        XCTAssertTrue(opened)
        XCTAssertEqual(model.chosen, "two")
    }

    func testANotificationFromAnOldConnectionCannotReopenTheSameConversation() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        _ = try await ready(model)
        let target = try XCTUnwrap(PushTarget(["heron-note": ["computer": "one", "session": "local", "kind": "done"]]))
        await link.beforeReading {
            await model.choose(PhoneModel.demoID)
            await model.choose("one")
            await model.open("local")
        }
        let late = await model.open(target)
        XCTAssertFalse(late)
        XCTAssertEqual(model.chosen, "one")
        XCTAssertEqual(model.transcript?.id, "local")
    }

    func testAnOngoingCallBlocksPickupAndInterruptsMissedCallRecovery() async throws {
        let link = RehearsalLink()
        let model = phone(link, vault: MemoryVault(LockedList().load()))
        defer { model.pause() }
        let other = try XCTUnwrap(PushTarget(["heron-note": ["computer": "two", "ring": "b", "kind": "call"]]))
        let missed = try XCTUnwrap(PushTarget(["heron-note": ["computer": "one", "ring": "a", "kind": "missed_call"]]))
        model.callBusy = { true }
        let blocked = await model.open(other)
        XCTAssertFalse(blocked)
        XCTAssertEqual(model.chosen, "one")
        let rejected = await model.answer(missed)
        XCTAssertNil(rejected)
        let initial = await link.pickups
        XCTAssertTrue(initial.isEmpty)
        model.problem = nil
        model.callBusy = { false }
        await link.onNextPickup {
            await MainActor.run { model.callBusy = { true } }
            throw LinkError.refused("That call ended.")
        }
        let obsolete = await model.answer(missed)
        XCTAssertNil(obsolete)
        XCTAssertNil(model.problem)
        model.callBusy = { false }
        let current = await model.answer(missed)
        XCTAssertEqual(current?.agent, "willow")
        let pickups = await link.pickups
        XCTAssertEqual(pickups, ["a", "a"])
    }

    func testADifferentRingCanSupersedeAStillPendingAnswer() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let first = try XCTUnwrap(PushTarget(["heron-note": ["computer": "one", "ring": "a", "kind": "call"]]))
        let next = try XCTUnwrap(PushTarget(["heron-note": ["computer": "one", "ring": "b", "kind": "call"]]))
        await link.onNextPickup {
            let accepted = await model.answer(next)
            XCTAssertEqual(accepted?.agent, "willow")
        }
        let obsolete = await model.answer(first)
        XCTAssertNil(obsolete)
        let pickups = await link.pickups
        XCTAssertEqual(pickups, ["a", "b"])
    }

    func testFailedSwitchKeepsTheOriginalPickupAlive() async throws {
        let link = RehearsalLink()
        let model = phone(link, vault: LockedList())
        defer { model.pause() }
        let first = try XCTUnwrap(PushTarget(["heron-note": ["computer": "one", "ring": "a", "kind": "call"]]))
        await link.onNextPickup { await model.choose("two") }
        let accepted = await model.answer(first)
        XCTAssertEqual(accepted?.agent, "willow")
        XCTAssertEqual(model.chosen, "one")
        XCTAssertNotNil(model.problem)
        let pickups = await link.pickups
        XCTAssertEqual(pickups, ["a"])
    }

    func testLatePickupAfterCancellationOrVoiceUseDoesNotOpenTheCall() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let call = try XCTUnwrap(PushTarget(["heron-note": ["computer": "one", "ring": "a", "kind": "call"]]))
        await link.onNextPickup { withUnsafeCurrentTask { $0?.cancel() } }
        let cancelled = Task { await model.answer(call) }
        let answer = await cancelled.value
        XCTAssertTrue(cancelled.isCancelled)
        XCTAssertNil(answer)
        await link.onNextPickup {
            await MainActor.run { model.voicePickerBusy = true }
        }
        let blocked = await model.answer(call)
        XCTAssertNil(blocked)
        model.voicePickerBusy = false
        let retry = await model.answer(call)
        XCTAssertEqual(retry?.agent, "willow")
        let pickups = await link.pickups
        XCTAssertEqual(pickups, ["a", "a", "a"])
    }

    func testCallOpeningRequiresTheOriginalComputerEvenAfterSwitchingBack() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let call = try XCTUnwrap(PushTarget(["heron-note": ["computer": "one", "ring": "a", "kind": "call"]]))
        let wrong = try XCTUnwrap(PushTarget(["heron-note": ["computer": "two", "ring": "b", "kind": "call"]]))
        let ignored = await model.answer(wrong)
        XCTAssertNil(ignored)
        await link.onNextPickup {
            await model.choose(PhoneModel.demoID)
            await model.choose("one")
        }
        let late = await model.answer(call)
        XCTAssertNil(late)
        XCTAssertEqual(model.chosen, "one")
        let current = await model.answer(call)
        XCTAssertEqual(current?.agent, "willow")
        let pickups = await link.pickups
        XCTAssertEqual(pickups, ["a", "a"])
    }

    func testMissedCallRecoveryDoesNotStartACallOnAnotherComputer() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let missed = try XCTUnwrap(PushTarget(["heron-note": ["computer": "one", "ring": "a", "kind": "missed_call"]]))
        await link.onNextPickup {
            await model.choose(PhoneModel.demoID)
            throw LinkError.refused("This call ended.")
        }
        let late = await model.answer(missed)
        XCTAssertNil(late)
        XCTAssertNil(model.problem)
        model.choose("one")
        await link.onNextPickup { throw LinkError.refused("This call ended.") }
        let retry = await model.answer(missed)
        XCTAssertEqual(retry, Opening(agent: "heron", text: ""))
    }

    func testAWatchCallOrRecordingAlreadyInProgressHoldsTheStart() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let store = try await ready(model)
        model.practiceBusy = { true }
        await store.start(.text)
        XCTAssertFalse(store.isActive)
        XCTAssertNotNil(store.note)
        model.practiceBusy = { false }
        model.voicePickerBusy = true
        await store.start(.text)
        XCTAssertFalse(store.isActive)
        let refused = await link.requests
        XCTAssertEqual(refused, [.room])
        model.voicePickerBusy = false
        await store.start(.text)
        XCTAssertTrue(store.isOn)
    }

    func testPracticeRevocationClearsEvenAnOpenSession() async throws {
        let link = RehearsalLink { request in
            if case .say = request { throw LinkError.notPaired("Pair again.") }
            return nil
        }
        let model = phone(link)
        defer { model.pause() }
        let store = try await ready(model)
        await store.start(.text)
        store.draft = "I led three projects."
        await store.sendText()
        XCTAssertEqual(model.status, .notPaired("Pair again."))
        XCTAssertNil(model.practice)
        XCTAssertNil(store.practice)
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertTrue(store.room.practices.isEmpty)
    }
}

#if os(iOS)
import SwiftUI

@MainActor
private final class RehearsalAudio: PhonePracticeAudio {
    var receive: (@MainActor (PracticeInput) -> Void)?
    var beforeOpening: (() async -> Void)?
    var duringPlayback: (() -> Void)?
    var mouthLevel: Float { playing ? 0.75 : 0 }
    var cancelsEcho = true
    var played: [[Float]] = []
    var closed = false
    var playing = false
    var muted = false

    func open(check: @escaping @MainActor () throws -> Void, receive: @escaping @MainActor (PracticeInput) -> Void) async throws {
        await beforeOpening?()
        try check()
        self.receive = receive
    }

    func play(_ samples: [Float]) async throws {
        played.append(samples)
        playing = true
        duringPlayback?()
        playing = false
    }
    func setMuted(_ on: Bool) { muted = on }
    func stop() { playing = false }
    func close() { closed = true; stop() }
}

extension PhonePracticeTests {
    func testPhoneVoiceFiltersEchoAndNodsAndIgnoresThePreviousMicrophone() async throws {
        let model = phone(RehearsalLink())
        defer { model.pause() }
        let store = try await ready(model)
        let character = try XCTUnwrap(store.person)
        let first = RehearsalAudio(), second = RehearsalAudio()
        var devices = [first, second]
        let voice = PhonePracticeVoice(check: {}, render: { _, _ in Data([0, 64]) }, makeAudio: { devices.removeFirst() })
        var heard: [String] = []
        let receive: @MainActor (PracticeVoiceEvent) -> Void = { event in
            switch event {
            case .partial(let text): if !text.isEmpty { heard.append("partial \(text)") }
            case .phrase(let text, let cut): heard.append(cut ? "cut \(text)" : text)
            case .goodbye(let text): heard.append("end \(text)")
            case .lost: heard.append("lost")
            }
        }
        try await voice.open(for: character, receive: receive)
        first.duringPlayback = { [unowned first, unowned voice] in
            XCTAssertEqual(voice.mouthLevel, 0.75)
            first.receive?(.words("What have you"))
            first.receive?(.phrase(HeardPhrase(words: "What have you done?")))
            first.receive?(.phrase(HeardPhrase(words: "Yeah")))
            XCTAssertTrue(first.playing)
            first.receive?(.words("Wait"))
            XCTAssertFalse(first.playing)
            first.receive?(.phrase(HeardPhrase(words: "Wait for my example.")))
        }
        try await voice.speak("What have you done?", as: character)
        XCTAssertEqual(heard, ["partial Wait", "cut Wait for my example."])
        XCTAssertEqual(voice.mouthLevel, 0)
        voice.setMuted(true)
        XCTAssertTrue(first.muted)
        first.receive?(.phrase(HeardPhrase(words: "Muted")))
        voice.close()
        XCTAssertTrue(first.closed)
        try await voice.open(for: character, receive: receive)
        first.receive?(.phrase(HeardPhrase(words: "Late")))
        first.receive?(.lost("Old session"))
        second.receive?(.phrase(HeardPhrase(words: "Goodbye Maple")))
        second.receive?(.lost("Interrupted"))
        XCTAssertEqual(heard, ["partial Wait", "cut Wait for my example.", "end Goodbye Maple", "lost"])
        XCTAssertTrue(second.closed)
    }

    func testCorrectedPartialGoodbyeDoesNotEndThePracticeOnPhone() async throws {
        let model = phone(RehearsalLink())
        defer { model.pause() }
        let store = try await ready(model)
        let person = try XCTUnwrap(store.person)
        let audio = RehearsalAudio()
        let voice = PhonePracticeVoice(check: {}, render: { _, _ in Data([0, 64]) }, makeAudio: { audio })
        var endings = 0
        try await voice.open(for: person) { event in
            if case .goodbye = event { endings += 1 }
        }
        defer { voice.close() }
        audio.duringPlayback = { [unowned audio] in
            audio.receive?(.words("Good"))
            XCTAssertFalse(audio.playing)
        }
        try await voice.speak("Goodbye.", as: person)
        audio.receive?(.phrase(HeardPhrase(words: "Goodbye")))
        XCTAssertEqual(endings, 0)
        audio.duringPlayback = { [unowned audio] in
            audio.receive?(.phrase(HeardPhrase(words: "Hang up")))
        }
        audio.cancelsEcho = false
        try await voice.speak("What was the result?", as: person)
        XCTAssertEqual(endings, 1)
    }

    func testTheCharacterVoicePlaysUntilUnavailableAndAnEchoCannotEndPractice() async throws {
        let model = phone(RehearsalLink())
        defer { model.pause() }
        let store = try await ready(model)
        let person = try XCTUnwrap(store.person)
        let audio = RehearsalAudio()
        var requested: [String] = []
        var spokenLocally: [String] = []
        var fallback = false
        let voice = PhonePracticeVoice(check: {}, render: { text, character in
            XCTAssertEqual(character.voiceID, "bf_emma")
            XCTAssertEqual(character.voiceEngine, "kokoro")
            requested.append(text)
            return requested.count == 1 ? Data([0, 64]) : nil
        }, local: { words in
            spokenLocally.append(words)
            return [0.25]
        }, fallback: { fallback = $0 }, makeAudio: { audio })
        var endings = 0
        var partial = ""
        try await voice.open(for: person) { event in
            if case .partial(let text) = event { partial = text }
            if case .goodbye = event { endings += 1 }
        }
        audio.duringPlayback = { [unowned audio] in
            audio.receive?(.words("Goodbye"))
            audio.receive?(.phrase(HeardPhrase(words: "Goodbye")))
        }
        try await voice.speak("Goodbye.", as: person)
        audio.receive?(.words("Good"))
        XCTAssertEqual(partial, "Good")
        audio.receive?(.phrase(HeardPhrase(words: "Goodbye", startMs: 1)))
        XCTAssertEqual(partial, "")
        XCTAssertEqual(endings, 0)
        XCTAssertEqual(audio.played, [[0.5]])
        XCTAssertFalse(fallback)
        audio.duringPlayback = nil
        try await voice.speak("Tell me more.", as: person)
        XCTAssertTrue(fallback)
        try await voice.speak("What did you learn?", as: person)
        XCTAssertEqual(requested, ["Goodbye.", "Tell me more."])
        XCTAssertEqual(spokenLocally, ["Tell me more.", "What did you learn?"])
        XCTAssertEqual(audio.played, [[0.5], [0.25], [0.25]])
        voice.close()
        XCTAssertFalse(fallback)
    }

    func testBackgroundingDuringMicrophonePermissionCannotStartPracticeLater() async throws {
        let link = RehearsalLink()
        let microphone = RehearsalAudio()
        let requested = expectation(description: "Waiting for microphone permission")
        let (waiting, permission) = AsyncStream<Void>.makeStream()
        defer { permission.finish() }
        microphone.beforeOpening = {
            requested.fulfill()
            for await _ in waiting { return }
        }
        let voice = PhonePracticeVoice(check: {}, render: { _, _ in Data([0, 64]) }, makeAudio: { microphone })
        let store = PracticeStore(voice: voice) { try await link.practice($0) }
        await store.load()
        store.about = "A design job"
        let task = Task { await store.start(.voice) }
        await fulfillment(of: [requested], timeout: 5)
        store.suspend()
        XCTAssertTrue(microphone.closed)
        permission.yield(())
        await task.value
        XCTAssertNil(microphone.receive)
        XCTAssertFalse(store.isActive)
        let requests = await link.requests
        XCTAssertEqual(requests, [.room])
    }

    func testOnlyHandsFreePracticeKeepsThePhoneAwakeAndNeverInTheCar() async throws {
        let link = RehearsalLink()
        let call = PhoneCall(phone(link))
        let audio = RehearsalAudio()
        let voice = PhonePracticeVoice(check: {}, render: { _, _ in Data([0, 64]) }, makeAudio: { audio })
        let store = PracticeStore(voice: voice) { try await link.practice($0) }
        await store.load()
        store.about = "A design job"
        XCTAssertFalse(RootView.keepsScreenAwake(call: call, practice: store))
        await store.start(.voice)
        XCTAssertTrue(store.isOn)
        XCTAssertTrue(RootView.keepsScreenAwake(call: call, practice: store))
        call.isInCar = true
        XCTAssertFalse(RootView.keepsScreenAwake(call: call, practice: store))
        call.isInCar = false
        await store.end()
        XCTAssertFalse(RootView.keepsScreenAwake(call: call, practice: store))
        store.close()
        await store.start(.text)
        XCTAssertTrue(store.isOn)
        XCTAssertFalse(RootView.keepsScreenAwake(call: call, practice: store))
        await store.end()
    }

    func testPracticeNeverDisplacesAnActiveAudioOwner() throws {
        let preview = NSObject(), practice = NSObject()
        guard AppSound.isFree else { return XCTFail("Another audio owner is active") }
        try AppSound.take(preview, lost: { XCTFail("The preview lost the sound") }) {}
        defer { AppSound.release(preview) {} }
        XCTAssertThrowsError(try AppSound.take(practice, lost: {}, onlyIfFree: true) {
            XCTFail("The practice opened a busy microphone")
        })
        XCTAssertFalse(AppSound.isFree)
    }

    func testActivePracticeBlocksAnAgentCallAndVoicePreviewWithoutOpeningAudio() async throws {
        let model = phone(RehearsalLink())
        defer { model.pause() }
        let store = try await ready(model)
        await store.start(.text)
        XCTAssertTrue(model.isPracticing)
        XCTAssertTrue(model.usesVoices)
        let call = PhoneCall(model)
        await call.start("heron")
        XCTAssertFalse(call.isOn)
        XCTAssertFalse(call.isConnecting)
        XCTAssertNotNil(call.note)
        let preview = VoiceSample()
        preview.toggle(Voice(engine: "kokoro", id: "bf_emma", name: "Emma"), model)
        XCTAssertNil(preview.now)
        XCTAssertTrue(store.isOn)
    }

    func testThePracticeSheetFitsACompactPhoneWithLargerText() async throws {
        let model = phone(RehearsalLink())
        defer { model.pause() }
        let store = try await ready(model)
        await store.open("p1")
        XCTAssertEqual(store.shown?.feedback?.summary, "A clear result.")
        let view = PhonePracticeView(model: model).dynamicTypeSize(.xxLarge)
        let host = UIHostingController(rootView: view)
        let size = host.sizeThatFits(in: CGSize(width: 320, height: 568))
        XCTAssertGreaterThan(size.height, 200)
        XCTAssertLessThanOrEqual(size.width, 321)
    }
}
#endif
