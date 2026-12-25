import XCTest
@testable import HeronCore
@testable import HeronUI

/// Calls from Heron on this Mac: when it says that the owner is busy, what rings, and what a click does.
@MainActor
final class IncomingCallTests: XCTestCase {
    private final class Core: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [IncomingCallRequest] = []
        var asked: [IncomingCallRequest] { lock.withLock { kept } }
        var refuses = false
        func answer(_ request: IncomingCallRequest) throws -> Data? {
            lock.withLock { kept.append(request) }
            if request == .settings { return nil }
            if refuses { throw CoreError.failed("This call is already over.") }
            if case .end(_, .answered) = request { return Data(#"{"agent":"heron","text":"Good morning."}"#.utf8) }
            return Data("{}".utf8)
        }
    }

    private let call = IncomingCall(id: "r1", kind: "morning", agentID: "heron", name: "Heron", why: "Your morning call", secs: 30)

    private func made() -> (IncomingCallStore, Core, OpenDesk) {
        let core = Core(), client = PreviewCoreClient(), desk = OpenDesk()
        client.interceptIncomingCalls { try core.answer($0) }
        return (IncomingCallStore(client: client, desk: desk), core, desk)
    }

    private func settle(_ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(2)) }
    }

    func test_theEventsOfTheCoreAreRead() throws {
        func kind(_ json: String) throws -> CoreEvent.Kind? { try CoreWire.envelope(Data(json.utf8)).event?.kind }
        XCTAssertEqual(try kind(#"{"seq":1,"type":"ring_ask","id":"r1"}"#), .ringAsk(id: "r1"))
        XCTAssertEqual(try kind(#"{"seq":2,"type":"ring","id":"r1","kind":"morning","agent_id":"heron","name":"Heron","why":"Your morning call","secs":30}"#), .ring(call))
        XCTAssertEqual(try kind(#"{"seq":3,"type":"ring_end","id":"r1","how":"missed","name":"Heron","by":""}"#), .ringEnd(id: "r1", how: .missed))
        let now = try CoreWire.decode(IncomingCall?.self, Data(#"{"id":"r1","kind":"morning","agent_id":"heron","name":"Heron","why":"Your morning call","secs":30}"#.utf8))
        XCTAssertEqual(now, call)
        XCTAssertNil(try CoreWire.decode(IncomingCall?.self, Data("null".utf8)))
    }

    func test_onlyABusyOwnerIsReported() async {
        let (store, core, desk) = made()
        XCTAssertTrue(store.handle(CoreEvent(kind: .ringAsk(id: "r1"))))
        desk.isBusy = true
        XCTAssertTrue(store.handle(CoreEvent(kind: .ringAsk(id: "r2"))))
        desk.isBusy = false
        store.isTalking = { true }
        XCTAssertTrue(store.handle(CoreEvent(kind: .ringAsk(id: "r3"))))
        await settle { core.asked.count == 2 }
        XCTAssertEqual(Set(core.asked.map(\.wire.path)), ["/ring/r2/busy", "/ring/r3/busy"])
        XCTAssertFalse(store.handle(CoreEvent(kind: .notice("x"))))
    }

    func test_itRingsQuietlyOverOtherSoundAndNotAtAllOnALockedScreen() {
        let (store, _, desk) = made()
        _ = store.handle(CoreEvent(kind: .ring(call)))
        XCTAssertEqual(store.ringing, call)
        XCTAssertTrue(desk.isRinging)
        _ = store.handle(CoreEvent(kind: .ringEnd(id: "r1", how: .declined)))
        XCTAssertNil(store.ringing)
        XCTAssertNil(store.missed)
        XCTAssertFalse(desk.isRinging)

        desk.isPlaying = true
        _ = store.handle(CoreEvent(kind: .ring(call)))
        XCTAssertEqual(store.ringing, call)
        XCTAssertFalse(desk.isRinging)
        _ = store.handle(CoreEvent(kind: .ringEnd(id: "another", how: .answered)))
        XCTAssertNotNil(store.ringing)
        _ = store.handle(CoreEvent(kind: .ringEnd(id: "r1", how: .answered)))

        (desk.isPlaying, desk.isLocked) = (false, true)
        _ = store.handle(CoreEvent(kind: .ring(call)))
        XCTAssertNil(store.ringing)
        XCTAssertFalse(desk.isRinging)
        _ = store.handle(CoreEvent(kind: .ringEnd(id: "r1", how: .missed)))
        XCTAssertEqual(store.missed, call, "it is there when the owner comes back")
    }

    func test_answeringStopsTheRingingAndTheAgentSpeaksFirst() async {
        let (store, core, desk) = made()
        var heard: [AnsweredCall] = []
        store.onAnswer = { heard.append($0) }
        _ = store.handle(CoreEvent(kind: .ring(call)))
        await store.answer()
        XCTAssertFalse(desk.isRinging)
        XCTAssertEqual(core.asked, [.end(id: "r1", how: .answered)])
        XCTAssertEqual(heard, [AnsweredCall(agent: "heron", text: "Good morning.")])
        await store.answer()
        XCTAssertEqual(heard.count, 1, "nothing rings any more")

        // Another device was first.
        core.refuses = true
        _ = store.handle(CoreEvent(kind: .ring(call)))
        await store.answer()
        XCTAssertEqual(heard.count, 1)
        XCTAssertNotNil(store.error)

        // Calling back late still reaches the agent.
        _ = store.handle(CoreEvent(kind: .ring(call)))
        _ = store.handle(CoreEvent(kind: .ringEnd(id: "r1", how: .missed)))
        await store.answer()
        XCTAssertEqual(heard.last, AnsweredCall(agent: "heron", text: ""))
        XCTAssertNil(store.missed)
    }

    func test_aRefusedChoiceGoesBack() async {
        let (store, core, _) = made()
        await store.load()
        XCTAssertEqual(store.choices, IncomingCallChoices(), "all of it is off")
        await store.change(.waiting(true))
        XCTAssertEqual(store.choices?.waiting, true)
        core.refuses = true
        await store.change(.morningAt("07:30"))
        XCTAssertEqual(store.choices?.morningAt, "08:00")
        XCTAssertNotNil(store.error)
        XCTAssertEqual(IncomingCallRequest.change(.morningAt("07:30")).wire.body, ["call_morning_at": .text("07:30")])
        XCTAssertEqual(IncomingCallSettings.time(IncomingCallSettings.date("07:05")), "07:05")
    }

    func test_theOpeningTakesThePlaceOfTheUsualHello() async throws {
        let preview = PreviewCoreClient(), speaker = FakePlaybackEngine()
        let audio = AudioOut(client: preview, engine: speaker, system: FakeSystemVoice())
        let call = CallStore(voice: VoiceStore(capture: FakeTalkCapture()), audio: audio, client: preview, now: { Date(timeIntervalSince1970: 1) })
        // Without this it is over before anyone looks.
        speaker.holdPlayback()
        await call.start(agent: "heron", name: "Heron", opening: "Two things today.")
        XCTAssertTrue(call.isOn)
        await settle { audio.saying != nil }
        XCTAssertEqual(audio.saying, "Two things today.")
        call.hangUp()
    }
}
