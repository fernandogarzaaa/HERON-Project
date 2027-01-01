import HeronPractice
import HeronPush
import XCTest
@testable import HeronPhone

final class PhonePracticeTransportTests: XCTestCase {
    func testPairedRequestsKeepTheIDInOneSegmentAndWordsOutOfTheURL() throws {
        let setup = PracticeSetup(kind: "interview", person: "maple", about: "A design job", minutes: 10)
        let requests: [(PracticeRequest, String, String, TimeInterval)] = [
            (.room, "GET", "", 60),
            (.prep, "GET", "/prep", 60),
            (.one("a/b"), "GET", "/a%2Fb", 60),
            (.start(setup), "POST", "", 75),
            (.say("a/b", text: "My answer?", after: 1, cutIn: true, turnID: "one"), "POST", "/a%2Fb/say", 75),
            (.compare("a/b", line: 1, text: "A better answer.", revision: 12), "POST", "/a%2Fb/compare", 60),
            (.cardReply(objection: "Too late.", context: "Friday.", answer: "When?"), "POST", "/cards/reply", 75),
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
                    case .cardReply:
                        XCTAssertEqual(body as? [String: String], ["objection":"Too late.", "context":"Friday.", "answer":"When?"])
                    case .compare:
                        XCTAssertEqual(body["line"] as? Int, 1)
                        XCTAssertEqual(body["text"] as? String, "A better answer.")
                        XCTAssertEqual(body["revision"] as? Int, 12)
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
    private var viewOnly = false
    func restrictToViewing() { viewOnly = true }
    private(set) var requests: [PracticeRequest] = []
    private(set) var agentMessages = 0
    let respond: @Sendable (PracticeRequest) async throws -> Data?

    init(respond: @escaping @Sendable (PracticeRequest) async throws -> Data? = { _ in nil }) {
        self.respond = respond
    }

    private var provider = "Practice provider"
    private var onRoom: (@Sendable () async -> Void)?
    func beforeNextRoom(_ work: @escaping @Sendable () async -> Void) { onRoom = work }
    private var onAnswer: (@Sendable () async -> Void)?
    func beforeConsentOrAnswer(_ work: @escaping @Sendable () async -> Void) { onHello = work; onAnswer = work }
    private var onHello: (@Sendable () async -> Void)?
    func switchProvider(to name: String) { provider = name }
    func beforeNextHello(_ work: @escaping @Sendable () async -> Void) { onHello = work }
    func hello() async -> Hello {
        let response = Hello(computer: "Mac", hosts: [], ready: true, ai: [provider])
        let work = onHello
        onHello = nil
        onAnswer = nil
        await work?()
        return response
    }
    func practiceSpeech(_ text: String, as person: PracticePerson) -> Data? { Data([0, 64]) }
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
        if case .say = request, let work = onAnswer {
            onAnswer = nil
            onHello = nil
            await work()
        }
        if case .room = request {
            let work = onRoom
            onRoom = nil
            await work?()
        }
        if let reply = try await respond(request) { return reply }
        switch request {
        case .room:
            return Data(#"""
            {"read_only":\#(viewOnly), "kinds":[{"id":"interview","title":"Interview","ask":"What is the job?","example":"A designer."}],
             "people":[{"id":"maple","name":"Maple","manner":"Kind and patient.",
             "look":{"body":"bear","wear":"scarf"},"voice":{"engine":"kokoro","voice_id":"bf_emma"}}],
             "practices":[{"id":"p1","kind":"interview","person":"maple","about":"A design job","minutes":10,
              "started_at":1798000000,"ended_at":1798000600,"has_feedback":true,"headline":"A clear result."}]}
            """#.utf8)
        case .start: return Self.session(answered: false)
        case .say: return Self.session(answered: true)
        case .one, .finish: return Self.session(answered: true, finished: true)
        case .prep, .compare, .cardReply: throw LinkError.tooOld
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

    #if os(iOS)
    func testOpenPracticeRequiresTheSelectedPhoneAndNeverStartsAudio() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        let stage = Stage(model: model)
        defer { stage.hide(.phone) }
        stage.requestPracticeShortcut()
        XCTAssertFalse(stage.takePracticeShortcut(canPresent: true))
        stage.show(.phone)
        let store = try await ready(model)
        let before = await link.requests
        stage.requestPracticeShortcut()
        XCTAssertFalse(stage.takePracticeShortcut(canPresent: false))
        stage.requestPracticeShortcut()
        XCTAssertTrue(stage.takePracticeShortcut(canPresent: true))
        XCTAssertFalse(stage.takePracticeShortcut(canPresent: true))
        XCTAssertFalse(store.isActive)
        XCTAssertFalse(stage.call.isOn)
        let after = await link.requests
        XCTAssertEqual(before, after)
        stage.requestPracticeShortcut()
        model.choose(PhoneModel.demoID)
        XCTAssertFalse(stage.takePracticeShortcut(canPresent: true))
        stage.requestPracticeShortcut()
        XCTAssertNil(stage.wantedPractice)
    }
    #endif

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

    func testChangingTheProviderBeforeAnAnswerRequiresFreshConsent() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let store = try await ready(model)
        await store.start(.text)
        await link.switchProvider(to: "Another provider")
        let before = await link.requests
        store.draft = "I led three projects."
        await store.sendText()
        let held = await link.requests
        XCTAssertEqual(held, before)
        XCTAssertTrue(model.asksAI)
        XCTAssertEqual(model.aiToAllow, ["Another provider"])
        XCTAssertEqual(store.pending, "I led three projects.")
        XCTAssertNotNil(store.problem)
        model.allowAI()
        await store.retryTurn()
        let sent = await link.requests
        XCTAssertEqual(sent.count, before.count + 1)
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertEqual(store.practice?.lines.count, 3)
    }

    func testLateRefreshCannotRestoreConsentForAPreviousProvider() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let store = try await ready(model)
        let started = expectation(description: "The first refresh has read the old provider")
        let (hold, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        await link.beforeNextHello {
            started.fulfill()
            for await _ in hold { return }
        }
        let slow = Task { await model.refresh() }
        await fulfillment(of: [started], timeout: 5)
        await link.switchProvider(to: "A new provider")
        await model.refresh()
        XCTAssertEqual(model.aiToAllow, ["A new provider"])
        release.yield(())
        await slow.value
        XCTAssertEqual(model.aiToAllow, ["A new provider"])
        XCTAssertTrue(model.asksAI)
        await store.start(.text)
        XCTAssertFalse(store.isActive)
        let requests = await link.requests
        XCTAssertEqual(requests, [.room])
        model.allowAI()
        await store.start(.text)
        XCTAssertTrue(store.isOn)
    }

    func testPracticeRefusalClosesTheSessionButKeepsItsHistoryAvailable() async throws {
        let link = RehearsalLink { request in
            if case .say = request {
                let url = URL(string: "https://mac.invalid/api/practice/p1/say")!
                let response = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!
                try ComputerLink.check(response, Data())
            }
            return nil
        }
        let model = phone(link)
        defer { model.pause() }
        let store = try await ready(model)
        await store.start(.text)
        store.draft = "I led three projects."
        await store.sendText()
        XCTAssertTrue(store.isReadOnly)
        XCTAssertFalse(store.isActive)
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertFalse(store.canStart)
        let denied = await link.requests
        await store.retryTurn()
        let after = await link.requests
        XCTAssertEqual(after, denied)
        await store.open("p1")
        XCTAssertEqual(store.shown?.id, "p1")
        await store.load()
        XCTAssertFalse(store.isReadOnly)
    }

    func testOrdinaryRefusalsKeepTheAnswerAvailableForRetry() async throws {
        for (status, path) in [(403, "/api/practice-extra"), (429, "/api/practice/p1/say")] {
            let link = RehearsalLink { request in
                if case .say = request {
                    let url = URL(string: "https://mac.invalid" + path)!
                    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
                    try ComputerLink.check(response, Data())
                }
                return nil
            }
            let model = phone(link)
            defer { model.pause() }
            let store = try await ready(model)
            await store.start(.text)
            store.draft = "I led three projects."
            await store.sendText()
            XCTAssertFalse(store.isReadOnly)
            XCTAssertTrue(store.isOn)
            XCTAssertNotNil(store.problem)
            XCTAssertEqual(store.pending, "I led three projects.")
        }
    }

    func testAnOlderConsentCheckCannotSendWhileANewerCheckIsPending() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let store = try await ready(model)
        await store.start(.text)
        let before = await link.requests
        let first = expectation(description: "The answer is checking the approved provider")
        let second = expectation(description: "The refresh is checking the changed provider")
        let (holdAnswer, releaseAnswer) = AsyncStream<Void>.makeStream()
        let (holdRefresh, releaseRefresh) = AsyncStream<Void>.makeStream()
        defer { releaseAnswer.finish(); releaseRefresh.finish() }
        await link.beforeConsentOrAnswer {
            first.fulfill()
            for await _ in holdAnswer { return }
        }
        store.draft = "I led three projects."
        let answer = Task { await store.sendText() }
        await fulfillment(of: [first], timeout: 3)
        await link.switchProvider(to: "Another provider")
        await link.beforeNextHello {
            second.fulfill()
            for await _ in holdRefresh { return }
        }
        let refresh = Task { await model.refresh() }
        await fulfillment(of: [second], timeout: 3)
        releaseAnswer.finish()
        await answer.value
        let held = await link.requests
        XCTAssertEqual(before, held)
        XCTAssertEqual(store.pending, "I led three projects.")
        releaseRefresh.finish()
        await refresh.value
        XCTAssertEqual(model.aiToAllow, ["Another provider"])
        model.allowAI()
        await store.retryTurn()
        let sent = await link.requests
        XCTAssertEqual(sent.count, before.count + 1)
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testHangingUpDuringTheGreetingDiscardsOnlyTheEmptySession() async throws {
        try await interruptGreeting { _, _, store in await store.end() }
    }

    func testNewProviderDuringATextGreetingDiscardsTheEmptySession() async throws {
        try await interruptGreeting { link, model, _ in
            await link.switchProvider(to: "The new provider")
            var event = HeronEvent("phone_approving")
            event.approving = .on
            await model.take(event)
            XCTAssertEqual(model.aiToAllow, ["The new provider"])
            XCTAssertTrue(model.asksAI)
        }
    }

    func testWithdrawingConsentDuringATextGreetingDiscardsTheEmptySession() async throws {
        try await interruptGreeting { _, model, _ in model.stopAI() }
    }

    private func interruptGreeting(_ interrupt: @MainActor (RehearsalLink, PhoneModel, PracticeStore) async -> Void) async throws {
        let sent = expectation(description: "The Mac is preparing the greeting")
        let (hold, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let greeting = Task { for await _ in hold { return } }
        let link = RehearsalLink { request in
            if case .start = request {
                sent.fulfill()
                await greeting.value
            }
            return nil
        }
        let model = phone(link)
        defer { model.pause() }
        let store = try await ready(model)
        let opening = Task { await store.start(.text) }
        await fulfillment(of: [sent], timeout: 3)
        await interrupt(link, model, store)
        XCTAssertFalse(store.isActive)
        release.finish()
        await opening.value
        XCTAssertFalse(store.isActive)
        XCTAssertNil(store.practice)
        let requests = await link.requests
        XCTAssertEqual(requests.filter { $0 == .discardEmpty("p1") }.count, 1)
        XCTAssertFalse(requests.contains(.delete("p1")))
    }

    func testApprovalUpdateInvalidatesAnAnswerStillCheckingThePreviousProvider() async throws {
        try await checkAnswer(during: .on, switchProvider: true)
    }

    func testApprovalOffDoesNotBlockAnAnswerToTheSameProvider() async throws {
        try await checkAnswer(during: .off, switchProvider: false)
    }

    func testApprovalOffCannotSendAnAnswerToANewProvider() async throws {
        try await checkAnswer(during: .off, switchProvider: true)
    }

    private func checkAnswer(during approval: Approving, switchProvider: Bool) async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let store = try await ready(model)
        await store.start(.text)
        let before = await link.requests
        let reading = expectation(description: "The answer is checking the old provider")
        let (hold, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        await link.beforeConsentOrAnswer {
            reading.fulfill()
            for await _ in hold { return }
        }
        store.draft = "I led three projects."
        let answer = Task { await store.sendText() }
        await fulfillment(of: [reading], timeout: 3)
        if switchProvider { await link.switchProvider(to: "The new provider") }
        var event = HeronEvent("phone_approving")
        event.approving = approval
        await model.take(event)
        release.finish()
        await answer.value
        let held = await link.requests
        if !switchProvider {
            XCTAssertEqual(held.count, before.count + 1)
            XCTAssertTrue(store.pending.isEmpty)
            XCTAssertNil(store.problem)
            XCTAssertTrue(model.aiToAllow.isEmpty)
            return
        }
        XCTAssertEqual(held, before)
        XCTAssertEqual(store.pending, "I led three projects.")
        XCTAssertEqual(model.aiToAllow, ["The new provider"])
        XCTAssertTrue(model.asksAI)
        model.allowAI()
        await store.retryTurn()
        let sent = await link.requests
        XCTAssertEqual(sent.count, before.count + 1)
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testRetryRecognizesTheOriginalProviderWithoutApprovingTheOtherOne() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let store = try await ready(model)
        await store.start(.text)
        let before = await link.requests
        await link.switchProvider(to: "Another provider")
        store.draft = "I led three projects."
        await store.sendText()
        let denied = await link.requests
        XCTAssertEqual(denied, before)
        XCTAssertEqual(model.aiToAllow, ["Another provider"])
        model.asksAI = false
        await link.switchProvider(to: "Practice provider")
        await store.retryTurn()
        let sent = await link.requests
        XCTAssertEqual(sent.count, before.count + 1)
        XCTAssertEqual(model.aiAllowed, ["Practice provider"])
        XCTAssertFalse(model.asksAI)
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertEqual(store.practice?.lines.count, 3)
    }

    func testPhoneRechecksWritePermissionBeforeResumingAPractice() async throws {
        let link = RehearsalLink { request in
            if case .one = request { return RehearsalLink.session(answered: true) }
            return nil
        }
        let model = phone(link)
        defer { model.pause() }
        let store = try await ready(model)
        await store.open("p1")
        XCTAssertTrue(store.canResume)
        await link.restrictToViewing()
        await store.resume(.text)
        XCTAssertFalse(store.isActive)
        XCTAssertEqual(store.shown?.id, "p1")
        XCTAssertTrue(store.isReadOnly)
        let requests = await link.requests
        XCTAssertEqual(requests, [.room, .one("p1"), .one("p1"), .room])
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
    private(set) var preferences: PracticeListening?
    var receive: (@MainActor (PracticeInput) -> Void)?
    var beforeOpening: (() async -> Void)?
    var duringPlayback: (() -> Void)?
    var mouthLevel: Float { playing ? 0.75 : 0 }
    var cancelsEcho = true
    var played: [[Float]] = []
    var closed = false
    var playing = false
    var muted = false

    func open(listening: PracticeListening, check: @MainActor () throws -> Void, authorize: @MainActor () async throws -> Void,
              receive: @escaping @MainActor (PracticeInput) -> Void) async throws {
        preferences = listening
        await beforeOpening?()
        try check()
        try await authorize()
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
    func testViewOnlyDuringPermissionCannotOpenTheMicrophone() async throws {
        let link = RehearsalLink { request in
            if case .one = request { return RehearsalLink.session(answered: true) }
            return nil
        }
        let microphone = RehearsalAudio()
        microphone.beforeOpening = { await link.restrictToViewing() }
        let model = phone(link)
        defer { model.pause() }
        model.makePracticeAudio = { microphone }
        let store = try await ready(model)
        await store.open("p1")
        await store.resume(.voice)
        XCTAssertTrue(store.isReadOnly)
        XCTAssertFalse(store.isActive)
        XCTAssertEqual(store.shown?.id, "p1")
        XCTAssertNil(microphone.receive)
        XCTAssertTrue(microphone.closed)
        let requests = await link.requests
        XCTAssertEqual(requests, [.room, .one("p1"), .one("p1"), .room, .room])
    }

    func testNewProviderDuringPermissionCannotHearAPractice() async throws {
        let link = RehearsalLink()
        let microphone = RehearsalAudio()
        microphone.beforeOpening = { await link.switchProvider(to: "Another provider") }
        let model = phone(link)
        defer { model.pause() }
        model.makePracticeAudio = { microphone }
        let store = try await ready(model)
        await store.start(.voice)
        XCTAssertNil(microphone.receive)
        XCTAssertTrue(microphone.closed)
        XCTAssertFalse(store.isActive)
        XCTAssertEqual(model.aiToAllow, ["Another provider"])
        let requests = await link.requests
        XCTAssertEqual(requests, [.room, .room, .room])
    }

    func testANewReaderStopsVoiceWithoutSubmittingOrLosingTheDraft() async throws {
        let link = RehearsalLink()
        let model = phone(link)
        defer { model.pause() }
        let microphone = RehearsalAudio()
        model.makePracticeAudio = { microphone }
        let store = try await ready(model)
        await store.start(.voice)
        XCTAssertTrue(store.isVoice)
        let receive = try XCTUnwrap(microphone.receive)
        receive(.words("An unfinished thought"))
        let before = await link.requests
        await link.switchProvider(to: "Another provider")
        await model.refresh()
        receive(.words("Late words"))
        XCTAssertTrue(microphone.closed)
        XCTAssertTrue(store.isOn)
        XCTAssertFalse(store.isVoice)
        XCTAssertEqual(store.draft, "An unfinished thought")
        XCTAssertEqual(model.aiToAllow, ["Another provider"])
        let after = await link.requests
        XCTAssertEqual(after, before)
    }

    func testProviderChangeDuringTheFinalRoomReadCannotStartListening() async throws {
        let link = RehearsalLink()
        let microphone = RehearsalAudio()
        microphone.beforeOpening = {
            await link.beforeNextRoom {
                await link.switchProvider(to: "Another provider")
            }
        }
        let model = phone(link)
        defer { model.pause() }
        model.makePracticeAudio = { microphone }
        let store = try await ready(model)
        await store.start(.voice)
        XCTAssertNil(microphone.receive)
        XCTAssertTrue(microphone.closed)
        XCTAssertFalse(store.isActive)
        XCTAssertEqual(model.aiToAllow, ["Another provider"])
        let requests = await link.requests
        XCTAssertEqual(requests, [.room, .room, .room])
    }

    func testPhoneVoiceFiltersEchoAndNodsAndIgnoresThePreviousMicrophone() async throws {
        let model = phone(RehearsalLink())
        defer { model.pause() }
        let store = try await ready(model)
        let character = try XCTUnwrap(store.person)
        let first = RehearsalAudio(), second = RehearsalAudio()
        var devices = [first, second]
        let voice = PhonePracticeVoice(check: {}, authorize: {}, render: { _, _ in Data([0, 64]) }, makeAudio: { devices.removeFirst() })
        var heard: [String] = []
        let receive: @MainActor (PracticeVoiceEvent) -> Void = { event in
            switch event {
            case .partial(let text): if !text.isEmpty { heard.append("partial \(text)") }
            case .phrase(let text, let cut, _): heard.append(cut ? "cut \(text)" : text)
            case .goodbye(let text, _, _): heard.append("end \(text)")
            case .lost: heard.append("lost")
            }
        }
        let preferences = PracticeListening(terms: ["Laurel"], reportPace: true)
        try await voice.open(for: character, listening: preferences, receive: receive)
        XCTAssertEqual(first.preferences, preferences)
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

    func testPhoneGoodbyeKeepsMarksAndInterruptsPlayback() async throws {
        let model = phone(RehearsalLink())
        defer { model.pause() }
        let store = try await ready(model)
        let person = try XCTUnwrap(store.person)
        let audio = RehearsalAudio()
        audio.cancelsEcho = false
        let voice = PhonePracticeVoice(check: {}, authorize: {}, render: { _, _ in Data([0, 64]) }, makeAudio: { audio })
        let mark = try XCTUnwrap(SpeechMark(words: "Hang up", start: 200, duration: 600))
        var endings: [String] = []
        try await voice.open(for: person, listening: PracticeListening(reportPace: true)) { event in
            if case .goodbye(let words, let cutIn, let marks) = event {
                endings.append(words)
                XCTAssertTrue(cutIn)
                XCTAssertEqual(marks, [mark])
            }
        }
        defer { voice.close() }
        audio.duringPlayback = { [unowned audio] in
            XCTAssertTrue(audio.playing)
            audio.receive?(.phrase(HeardPhrase(words: "Hang up", marks: [mark])))
            XCTAssertFalse(audio.playing)
        }
        try await voice.speak("What was the result?", as: person)
        XCTAssertEqual(endings, ["Hang up"])
    }

    func testCorrectedPartialGoodbyeDoesNotEndThePracticeOnPhone() async throws {
        let model = phone(RehearsalLink())
        defer { model.pause() }
        let store = try await ready(model)
        let person = try XCTUnwrap(store.person)
        let audio = RehearsalAudio()
        let voice = PhonePracticeVoice(check: {}, authorize: {}, render: { _, _ in Data([0, 64]) }, makeAudio: { audio })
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
        let voice = PhonePracticeVoice(check: {}, authorize: {}, render: { text, character in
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
        let voice = PhonePracticeVoice(check: {}, authorize: {}, render: { _, _ in Data([0, 64]) }, makeAudio: { microphone })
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
        let voice = PhonePracticeVoice(check: {}, authorize: {}, render: { _, _ in Data([0, 64]) }, makeAudio: { audio })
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

    func testACallGivenUpWhileItOpensDoesNotBlameTheMicrophone() async {
        var giveUp: (() -> Void)?
        let call = PhoneCall(phone(RehearsalLink()), recognizer: {
            giveUp?()
            throw CancellationError()
        })
        giveUp = { call.end("Your Mac went away.") }
        await call.start("heron")
        XCTAssertFalse(call.isOn)
        XCTAssertFalse(call.isConnecting)
        XCTAssertEqual(call.note, "Your Mac went away.")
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
