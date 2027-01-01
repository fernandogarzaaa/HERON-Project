import HeronGlance
import Observation
import XCTest
@testable import HeronPhone

@MainActor
final class PhoneStatusTests: XCTestCase {
    private let suite = "heron-status-\(UUID().uuidString)"

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    private func phone(_ first: StatusLink, other: StatusLink? = nil) -> PhoneModel {
        let computers = ["one", "two"].map {
            Computer(id: $0, name: $0, hosts: [], port: 7879, fingerprint: String(repeating: "AB", count: 32), key: "test")
        }
        return PhoneModel(vault: MemoryVault(computers), signer: OpenSigner(), settings: UserDefaults(suiteName: suite)!,
                          connect: { $0.id == "one" ? first : other ?? first })
    }

    func testConnectionCannotReapplyItsFirstHelloAfterANewerEvent() async throws {
        let first = expectation(description: "Listens from the snapshot")
        let next = expectation(description: "Resumes after the last event")
        let link = StatusLink { cursor in
            switch cursor {
            case 41: first.fulfill()
            case 42: next.fulfill()
            default: XCTFail("Unexpected event cursor")
            }
        }
        let model = phone(link)
        defer { model.pause() }
        let initial = try Wire.decode(Hello.self, Data(#"{"computer":"one","hosts":[],"ready":true,"events_since":41,"unrestricted":true,"unrestricted_until":2000000000,"approving":"on"}"#.utf8))
        await link.reply(initial)
        await link.before(.workers) {
            await link.reply(Hello(computer: "one", hosts: [], ready: true, approving: .on, unrestricted: false, eventsSince: 49))
            await model.take(HeronEvent("unrestricted_changed", seq: 42))
            await model.take(HeronEvent("phone_approving"))
        }
        let awake = expectation(description: "Connection settled")
        withObservationTracking { _ = model.status } onChange: { awake.fulfill() }
        model.resume()
        await fulfillment(of: [first, awake], timeout: 5)
        XCTAssertEqual(model.status, .awake)
        XCTAssertFalse(model.showsNotice)
        XCTAssertNil(model.unrestrictedUntil)
        XCTAssertEqual(model.approving, .off)
        let requests = await link.requests
        XCTAssertEqual(requests[.hello], 2, "One handshake and one status event")
        XCTAssertEqual(requests[.workers], 1)
        model.pause()
        model.resume()
        await fulfillment(of: [next], timeout: 5)
    }

    func testForegroundWithAnOpenConnectionOnlyChecksTheNotice() async {
        let link = StatusLink()
        let model = phone(link)
        defer { model.pause() }
        let awake = expectation(description: "Connected")
        withObservationTracking { _ = model.status } onChange: { awake.fulfill() }
        model.resume(foreground: true)
        await fulfillment(of: [awake], timeout: 5)
        let changed = expectation(description: "Heard the new mode")
        withObservationTracking { _ = model.unrestricted } onChange: { changed.fulfill() }
        await link.reply(Hello(computer: "one", hosts: [], ready: true, approving: .on, unrestricted: true))
        model.resume(foreground: true)
        await fulfillment(of: [changed], timeout: 5)
        XCTAssertTrue(model.showsNotice)
        XCTAssertEqual(model.approving, .off)
        let requests = await link.requests
        XCTAssertEqual(requests[.hello], 2)
        XCTAssertEqual(requests[.workers], 1)
        XCTAssertEqual(requests[.needs], 1)
    }

    func testOlderFullRefreshCannotReplaceANewerFullRefreshOrApprovalEvent() async {
        let link = StatusLink()
        let model = phone(link)
        await link.reply(Hello(computer: "one", hosts: [], ready: true, approving: .on, unrestricted: true))
        await link.before(.hello) {
            await link.reply(Hello(computer: "one", hosts: [], ready: true, approving: .off, unrestricted: false))
            await model.refresh()
        }
        await model.refresh()
        XCTAssertFalse(model.unrestricted)
        XCTAssertEqual(model.approving, .off)

        await link.reply(Hello(computer: "one", hosts: [], ready: true, approving: .on, unrestricted: true))
        await link.before(.hello) { await model.take(HeronEvent("phone_approving")) }
        await model.refresh()
        XCTAssertEqual(model.approving, .off)
        XCTAssertTrue(model.unrestricted, "The approval event did not cancel the notice read")
    }

    func testWatchHandoffDoesNotUseCachedQuestionsWhenTheReadFails() async {
        let link = StatusLink()
        let model = phone(link)
        let item = Need(kind: .parked(3), tool: "shell", summary: "Read a folder", phoneMayAllow: false)
        let question = GlanceWire.Question(need: item.id, computer: "one")
        await link.ask([item])
        await model.loadNeeds()
        XCTAssertEqual(model.needs, [item])
        await link.ask(nil)
        let stale = await model.selectWatchQuestion(question)
        XCTAssertFalse(stale)
        XCTAssertNil(model.askedFor)
        XCTAssertNotNil(model.problem)
        await link.ask([item])
        let retry = await model.selectWatchQuestion(question)
        XCTAssertTrue(retry)
        XCTAssertEqual(model.askedFor, item.id)
        XCTAssertEqual(model.needs, [item])
    }

    func testWatchHandoffShowsTheRequestedQuestionFirstForTheSameAgent() async {
        let link = StatusLink()
        let model = phone(link)
        let first = Need(kind: .parked(3), tool: "shell", summary: "Read a folder", phoneMayAllow: false)
        let second = Need(kind: .parked(4), tool: "shell", summary: "Write a file", phoneMayAllow: false)
        let request = GlanceWire.Question(need: second.id, computer: "one")
        await link.ask([first])
        let resolved = await model.selectWatchQuestion(request)
        XCTAssertFalse(resolved)
        XCTAssertNil(model.askedFor)
        await link.ask([first, second])
        let selected = await model.selectWatchQuestion(request)
        XCTAssertTrue(selected)
        XCTAssertEqual(model.askedFor, second.id)
        XCTAssertEqual(model.needs(of: "heron"), [second, first])
        XCTAssertTrue(model.answering.isEmpty)
    }

    func testLateWatchQuestionCannotFollowASelectionRoundTrip() async {
        let link = StatusLink()
        let model = phone(link)
        let item = Need(kind: .parked(7), tool: "shell", summary: "Read a folder", phoneMayAllow: false)
        let request = GlanceWire.Question(need: item.id, computer: "one")
        await link.ask([item])
        await link.before(.needs) {
            await model.choose("two")
            await model.choose("one")
            await model.loadNeeds()
        }
        let opened = await model.selectWatchQuestion(request)
        XCTAssertEqual(model.chosen, "one")
        XCTAssertEqual(model.needs, [item])
        XCTAssertFalse(opened)
        XCTAssertNil(model.askedFor)
        XCTAssertNil(model.problem)
    }

    func testLateNeedsCannotBringBackAResolvedQuestion() async {
        let link = StatusLink()
        let model = phone(link)
        await link.ask([Need(kind: .live("one"), tool: "shell", summary: "Show folder", phoneMayAllow: false)])
        await link.before(.needs) {
            await link.ask([])
            await model.take(HeronEvent("approval_resolved"))
        }
        await model.refresh()
        XCTAssertTrue(model.needs.isEmpty)
    }

    func testApprovalReadDoesNotHideTheNoticeOrOutliveARevocation() async {
        let link = StatusLink()
        let model = phone(link)
        await link.reply(Hello(computer: "one", hosts: [], ready: true, unrestricted: true))
        await model.refreshNotice()
        var enabled = HeronEvent("phone_approving")
        enabled.approving = .on
        await link.reply(nil)
        await model.take(enabled)
        XCTAssertEqual(model.approving, .off)
        await link.reply(Hello(computer: "one", hosts: [], ready: true, approving: .on, unrestricted: false))
        await model.take(enabled)
        XCTAssertEqual(model.approving, .on)
        await link.before(.hello) { await model.take(HeronEvent("phone_approving")) }
        await model.take(enabled)
        XCTAssertEqual(model.approving, .off)
        XCTAssertTrue(model.unrestricted)
        XCTAssertFalse(model.noticeUnavailable)
    }

    func testStatusFailureAndRetryKeepTheCurrentFaceIDSetupAndTouchOnlyHello() async throws {
        let link = StatusLink()
        let model = phone(link)
        await model.startApproving()
        let digits = try XCTUnwrap(model.digits)
        await link.reply(nil)
        await model.take(HeronEvent("unrestricted_changed"))
        XCTAssertFalse(model.unrestricted)
        XCTAssertTrue(model.showsNotice)
        XCTAssertTrue(model.noticeUnavailable)
        await link.reply(Hello(computer: "one", hosts: [], ready: true, approving: .on, unrestricted: true))
        await model.refreshNotice()
        XCTAssertTrue(model.unrestricted)
        XCTAssertFalse(model.noticeUnavailable)
        XCTAssertNil(model.noticeWindow)
        XCTAssertEqual(model.approving, .waiting)
        XCTAssertEqual(model.digits, digits)
        await link.reply(Hello(computer: "one", hosts: [], ready: true, approving: .off, unrestricted: false, unrestrictedUntil: 2_000_000_000))
        await model.take(HeronEvent("unrestricted_changed"))
        XCTAssertFalse(model.showsNotice)
        XCTAssertNil(model.unrestrictedUntil)
        XCTAssertEqual(model.digits, digits)
        let requests = await link.requests
        XCTAssertEqual(requests, [.hello: 3])
    }

    func testExpiryChecksOnceAndKeepsTheWarningUntilTheMacConfirms() async throws {
        let link = StatusLink()
        let model = phone(link)
        let until = Date(timeIntervalSince1970: 2_000_000_000)
        let active = try Wire.decode(Hello.self, Data(#"{"computer":"one","hosts":[],"ready":true,"unrestricted":true,"unrestricted_until":2000000000}"#.utf8))
        for reply in [nil, active] {
            await link.reply(active)
            await model.refreshNotice()
            XCTAssertEqual(model.unrestrictedUntil, until)
            let window = try XCTUnwrap(model.noticeWindow)
            await link.reply(reply)
            await model.checkNotice(window, now: until)
            XCTAssertTrue(model.unrestricted)
            XCTAssertTrue(model.noticeUnavailable)
            XCTAssertNil(model.noticeWindow)
            await model.checkNotice(window, now: until)
            await link.reply(Hello(computer: "one", hosts: [], ready: true, unrestricted: false))
            await model.refreshNotice()
            XCTAssertFalse(model.showsNotice)
        }
        let requests = await link.requests
        XCTAssertEqual(requests, [.hello: 6])
    }

    func testOldWindowAndReplyCannotFollowTheSameLinkAcrossPairings() async throws {
        let link = StatusLink()
        let model = phone(link)
        await link.reply(Hello(computer: "one", hosts: [], ready: true, approving: .on, unrestricted: true, unrestrictedUntil: 2_000_000_000))
        await model.refreshNotice()
        let window = try XCTUnwrap(model.noticeWindow)
        await link.before(.hello) { await model.choose("two") }
        await model.refresh()
        XCTAssertFalse(model.showsNotice)
        XCTAssertEqual(model.approving, .off)
        await model.checkNotice(window, now: window.until)
        let requests = await link.requests
        XCTAssertEqual(requests[.hello], 2)

        await link.before(.hello) { await model.pause() }
        await model.refreshNotice()
        XCTAssertFalse(model.showsNotice)
    }

    func testANewerReadSupersedesTheOldTimerEvenWhenItsReplyHasNotArrived() async throws {
        let link = StatusLink()
        let model = phone(link)
        await link.reply(Hello(computer: "one", hosts: [], ready: true, unrestricted: true, unrestrictedUntil: 2_000_000_000))
        await model.refreshNotice()
        let old = try XCTUnwrap(model.noticeWindow)
        await link.reply(Hello(computer: "one", hosts: [], ready: true, unrestricted: false))
        await link.before(.hello) { await model.checkNotice(old, now: old.until) }
        await model.refresh()
        XCTAssertFalse(model.showsNotice)
        let requests = await link.requests
        XCTAssertEqual(requests[.hello], 2)
    }

    func testAStaleRingReplyCannotDismissOrReplaceTheCurrentCall() async {
        for reuse in [true, false] {
            let first = StatusLink()
            let second = reuse ? first : StatusLink()
            let model = phone(first, other: second)
            await first.ring("old")
            await first.before(.ringing) {
                await model.choose("two")
                await second.ring("new")
                await model.loadRinging()
            }
            await model.loadRinging()
            XCTAssertEqual(model.ringing?.id, "new")
            await second.ring(nil)
            await model.loadRinging()
            XCTAssertNil(model.ringing)
        }
    }
}

private actor StatusLink: HeronLink {
    enum Read: Hashable { case hello, workers, needs, ringing }
    private var status: Hello? = Hello(computer: "one", hosts: [], ready: true)
    private var questions: [Need]? = []
    private var call: Ringing?
    private var actions: [Read: @Sendable () async -> Void] = [:]
    private(set) var requests: [Read: Int] = [:]
    private let opened: @Sendable (Int?) -> Void

    init(opened: @escaping @Sendable (Int?) -> Void = { _ in }) { self.opened = opened }

    func reply(_ hello: Hello?) { status = hello }
    func ask(_ needs: [Need]?) { questions = needs }
    func ring(_ id: String?) { call = id.map { Ringing(id: $0, agentId: "heron", name: "Pip", why: "Morning", secs: 30) } }
    func before(_ read: Read, _ action: @escaping @Sendable () async -> Void) { actions[read] = action }

    private func capture<Value: Sendable>(_ value: Value, for read: Read) async -> Value {
        requests[read, default: 0] += 1
        if let action = actions.removeValue(forKey: read) { await action() }
        return value
    }

    func hello() async throws -> Hello {
        guard let value = await capture(status, for: .hello) else { throw LinkError.unreachable }
        return value
    }
    func workers() async -> [Worker] { await capture([], for: .workers) }
    func needs() async throws -> [Need] {
        guard let value = await capture(questions, for: .needs) else { throw LinkError.unreachable }
        return value
    }
    func ringing() async throws -> Ringing? { await capture(call, for: .ringing) }
    func offer(_ key: SigningKey) async throws -> Data { Data(repeating: 1, count: 32) }
    func today() -> Today { Today() }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func answer(_ need: Need, allow: Bool) throws { throw LinkError.unreachable }
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func stop(_ session: String) throws { throw LinkError.unreachable }
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> {
        opened(since)
        return AsyncThrowingStream { _ in }
    }
}
