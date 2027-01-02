import XCTest
import HeronCore
import HeronPractice
@testable import HeronUI

/// Talk, the voice choice, and the rule that speech never approves and never writes audio.
@MainActor
final class VoiceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private func client() async throws -> PreviewCoreClient {
        let preview = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        try await preview.acceptRiskNotice(version: 3)
        return preview
    }

    func testKokoroAfHeartIsTheDefaultAndPocketIsOptional() {
        XCTAssertEqual(AgentVoice.kokoroDefault, AgentVoice(engine: "kokoro", voiceID: "af_heart"))
        XCTAssertTrue(VoiceCatalog.isAllowed(.kokoroDefault))
        XCTAssertTrue(VoiceCatalog.isAllowed(AgentVoice(engine: "pocket", voiceID: "alba")))
        XCTAssertFalse(VoiceCatalog.isAllowed(AgentVoice(engine: "kokoro", voiceID: "alba")))
        XCTAssertFalse(VoiceCatalog.isAllowed(AgentVoice(engine: "pocket", voiceID: "owner")))
        XCTAssertEqual(VoiceCatalog.normalized(AgentVoice(engine: "nope", voiceID: "x")), .kokoroDefault)
        // Heron's voice lives in the core now: an older build's choice is only read, to be carried over.
        let defaults = TestDefaults.make()
        let preferences = DisplayPreferences(defaults: defaults)
        XCTAssertFalse(preferences.hasLegacyVoice)
        XCTAssertNil(preferences.legacyVoice())
        defaults.set("pocket", forKey: DisplayPreferences.LegacyKey.voiceEngine)
        defaults.set("bria", forKey: DisplayPreferences.LegacyKey.voiceID)
        XCTAssertEqual(preferences.legacyVoice(), AgentVoice(engine: "pocket", voiceID: "bria"))
        defaults.set("owner", forKey: DisplayPreferences.LegacyKey.voiceID)
        XCTAssertNil(preferences.legacyVoice(), "an unrecorded clone is not carried over")
    }

    func testAVoiceChosenInACallKeepsInstructionsThatWereChangedMeanwhile() async throws {
        let preview = try await client()
        _ = try await preview.addAgent(name: "Mango")
        let store = AgentsStore(client: preview)
        await store.load()
        _ = try await preview.editAgent(id: "mango", instructions: "Answer in Spanish.", ceiling: .ask, voice: nil, model: nil)
        let problem = await store.setVoice(AgentVoice(engine: "pocket", voiceID: "alba"), of: "mango")
        XCTAssertNil(problem)
        let mango = try XCTUnwrap(store.agents.first { $0.id == "mango" })
        XCTAssertEqual(mango.voice.voiceID, "alba")
        XCTAssertEqual(mango.instructions, "Answer in Spanish.")
        XCTAssertEqual(mango.modeCeiling, .ask)
    }

    func testANamedAgentKeepsTheVoiceItWasGiven() async throws {
        let preview = try await client()
        _ = try await preview.addAgent(name: "Mango")
        let store = AgentsStore(client: preview)
        await store.load()
        let mango = try XCTUnwrap(store.agents.first { $0.id == "mango" })
        XCTAssertEqual(mango.voice, .kokoroDefault)
        store.beginEdit(mango, desktop: .ask)
        store.draftVoice = AgentVoice(engine: "kokoro", voiceID: "bm_george")
        await store.saveEdit(desktop: .ask)
        XCTAssertEqual(store.agents.first { $0.id == "mango" }?.voice.voiceID, "bm_george")
        store.beginEdit(try XCTUnwrap(store.agents.first { $0.id == "mango" }), desktop: .ask)
        store.draftVoice = AgentVoice(engine: "pocket", voiceID: "alba")
        await store.saveEdit(desktop: .ask)
        XCTAssertEqual(store.agents.first { $0.id == "mango" }?.voice, AgentVoice(engine: "pocket", voiceID: "alba"))
        store.beginEdit(try XCTUnwrap(store.agents.first { $0.id == "mango" }), desktop: .ask)
        store.draftVoice = AgentVoice(engine: "pocket", voiceID: "owner")
        await store.saveEdit(desktop: .ask)
        XCTAssertEqual(store.saveError, "Record your own voice before an agent can use it.")
        XCTAssertEqual(store.agents.first { $0.id == "mango" }?.voice.voiceID, "alba", "a refused voice is not saved")
    }

    func testASessionWritesNoAudioFileAndSpeechCannotApprove() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("heron-voice-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var session = LiveVoiceSession()
        XCTAssertThrowsError(try session.pushSamples([1, -2, 3])) { error in
            XCTAssertEqual(error as? VoiceSessionError, .talkIsOff)
        }
        XCTAssertTrue(session.toggle())
        try session.pushSamples([1, -40, 3])
        XCTAssertEqual(session.sampleCount, 3)
        XCTAssertEqual(session.peak, 40)
        XCTAssertFalse(session.toggle())
        XCTAssertThrowsError(try session.persistAudio([1, 2, 3, 4])) { error in
            XCTAssertEqual(error as? VoiceSessionError, .notWritten)
        }
        XCTAssertThrowsError(try session.approvalFromSpeech("yes")) { error in
            XCTAssertEqual(error as? VoiceSessionError, .cannotApprove)
        }
        XCTAssertThrowsError(try session.approvalFromSpeech("approve")) { error in
            XCTAssertEqual(error as? VoiceSessionError, .cannotApprove)
        }
        let written = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(written, [], "a voice session writes no audio file")
    }

    func testSpokenYesOrApproveChangesNothingWhileACardIsUp() async throws {
        let preview = try await client()
        let chat = ChatStore(client: preview, now: { self.now })
        let voice = VoiceStore(capture: FakeTalkCapture())
        let stream = preview.events(since: nil)
        await chat.send("Draft a reply")
        var checked = false
        for await event in stream {
            chat.handle(event)
            if case .approval = event.kind {
                let card = chat.liveApproval
                let count = chat.messages.count
                await voice.apply("yes", chat: chat)
                await voice.apply("Approve!", chat: chat)
                XCTAssertEqual(chat.liveApproval?.id, card?.id)
                XCTAssertEqual(chat.messages.count, count, "the spoken words are not sent and do not answer the card")
                XCTAssertEqual(voice.ignoredUtterance, "Approve!")
                checked = true
                await chat.answer(.deny)
            }
            if case .runEnd = event.kind { break }
        }
        XCTAssertTrue(checked)
        XCTAssertNil(chat.liveApproval)
    }

    func testADeniedMicrophoneLeavesTalkOffAndShowsTheBlock() async throws {
        let capture = FakeTalkCapture()
        capture.readiness = .microphoneDenied
        let voice = VoiceStore(capture: capture)
        await voice.toggle()
        XCTAssertFalse(voice.microphoneIsOn)
        XCTAssertEqual(voice.block, .microphoneDenied)
        XCTAssertEqual(voice.block?.settingsURL?.absoluteString, "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        capture.readiness = .ready
        await voice.toggle()
        XCTAssertTrue(voice.microphoneIsOn)
        XCTAssertNil(voice.block)
        XCTAssertTrue(capture.started)
        await voice.toggle()
        XCTAssertFalse(voice.microphoneIsOn)
        XCTAssertFalse(capture.started)
    }

    func testAShutLidIsNamedInsteadOfListeningToSilence() async {
        let capture = FakeTalkCapture()
        capture.startFailure = .lidShut
        let voice = VoiceStore(capture: capture)
        await voice.toggle()
        XCTAssertFalse(voice.microphoneIsOn)
        XCTAssertEqual(voice.block, .lidShut)
        XCTAssertEqual(voice.block?.message, VoiceSessionError.lidShut.message)
        XCTAssertNotNil(voice.block?.settingsURL)
    }

    /// Starts `press` and waits until it is asking macOS for the microphone, where `capture` holds it.
    private func startOpening(_ capture: FakeTalkCapture, _ press: @escaping @MainActor () async -> Void) async -> Task<Void, Never> {
        let asked = capture.waiting
        let task = Task { await press() }
        for _ in 0..<2_500 where capture.waiting == asked { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertEqual(capture.waiting, asked + 1)
        return task
    }

    func testPressingTalkAgainWhileItOpensOpensItOnce() async {
        let capture = FakeTalkCapture()
        capture.holdsPrepare = true
        let voice = VoiceStore(capture: capture, watcher: FakeSessionWatcher())
        var changes: [Bool] = []
        voice.onOpenChanged = { changes.append($0) }
        let first = await startOpening(capture) { await voice.toggle() }
        let second = Task { await voice.toggle() }
        for _ in 0..<50 { try? await Task.sleep(nanoseconds: 1_000_000) }
        capture.answer()
        await first.value
        await second.value
        XCTAssertTrue(capture.started)
        XCTAssertTrue(voice.microphoneIsOn, "an open microphone is always shown")
        XCTAssertEqual(capture.starts, 1)
        capture.holdsPrepare = false
        await voice.toggle()
        XCTAssertFalse(capture.started)
        XCTAssertFalse(voice.microphoneIsOn)
        XCTAssertEqual(changes, [true, false])
    }

    func testACallTakesOverFromTalkThatIsStillOpening() async {
        let capture = FakeTalkCapture()
        capture.holdsPrepare = true
        let voice = VoiceStore(capture: capture, watcher: FakeSessionWatcher())
        var opened = false
        let talk = await startOpening(capture) { await voice.toggle() }
        let call = await startOpening(capture) { opened = await voice.startCall() }
        let again = Task { await voice.toggle() }
        for _ in 0..<50 { try? await Task.sleep(nanoseconds: 1_000_000) }
        capture.answer()
        await talk.value
        await call.value
        await again.value
        XCTAssertTrue(opened)
        XCTAssertTrue(voice.microphoneIsOn)
        XCTAssertTrue(voice.isOnCall)
        XCTAssertEqual(capture.starts, 1)
        voice.endCall()
        XCTAssertFalse(capture.started)
        XCTAssertFalse(voice.microphoneIsOn)
    }

    func testTheScreenLockingWhileTalkOpensKeepsTheMicrophoneClosed() async {
        let capture = FakeTalkCapture(), watcher = FakeSessionWatcher()
        capture.holdsPrepare = true
        let voice = VoiceStore(capture: capture, watcher: watcher)
        var changes: [Bool] = []
        voice.onOpenChanged = { changes.append($0) }
        let talk = await startOpening(capture) { await voice.toggle() }
        watcher.fire(locked: true)
        capture.answer()
        await talk.value
        XCTAssertFalse(capture.started)
        XCTAssertFalse(voice.microphoneIsOn)
        XCTAssertFalse(watcher.isWatching)
        XCTAssertEqual(changes, [true, false])
    }

    func testTalkHotKeyIsControlOptionT() {
        XCTAssertEqual(TalkHotKey.key, "t")
        XCTAssertTrue(TalkHotKey.control)
        XCTAssertTrue(TalkHotKey.option)
        XCTAssertFalse(TalkHotKey.command)
        XCTAssertFalse(TalkHotKey.shift)
    }

    func testTheAppDeclaresTheMicrophonePurposeAndTheAudioInputEntitlement() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("packaging/macos/Info.plist")), options: [], format: nil) as? [String: Any]
        let purpose = try XCTUnwrap(plist?["NSMicrophoneUsageDescription"] as? String)
        XCTAssertTrue(purpose.contains("not saved"))
        XCTAssertNotNil(plist?["NSSpeechRecognitionUsageDescription"] as? String)
        let entitlements = try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("packaging/macos/Heron.entitlements")), options: [], format: nil) as? [String: Any]
        XCTAssertEqual(entitlements?["com.apple.security.device.audio-input"] as? Bool, true)
    }

    func testTalkClosesWhenRecognitionGivesUp() async throws {
        let capture = FakeTalkCapture()
        let voice = VoiceStore(capture: capture, watcher: FakeSessionWatcher())
        await voice.toggle()
        XCTAssertTrue(voice.microphoneIsOn)
        let old = try XCTUnwrap(capture.problemOfThisOpening)
        old("Speech recognition stopped working.")
        for _ in 0..<200 where voice.microphoneIsOn { await Task.yield() }
        XCTAssertFalse(voice.microphoneIsOn)
        XCTAssertFalse(capture.started)
        XCTAssertEqual(voice.block, .stopped)
        await voice.toggle()
        XCTAssertNil(voice.block)
        old("Speech recognition stopped working.")
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(voice.microphoneIsOn, "an earlier opening's failure does not close this one")
        await voice.toggle()
    }
}

final class FakeTalkCapture: TalkCapture, @unchecked Sendable {
    var readiness: TalkReadiness = .ready
    var echoCancellationProblem: String?
    private let lock = NSLock()
    private var running = false
    private var heard: (@Sendable (HeardPhrase) -> Void)?
    private var words: (@Sendable (String) -> Void)?
    private var preference: PracticeListening?
    var practiceInput: PracticeListening? { lock.withLock { preference } }
    private var mutes: [Bool] = []
    var muteChanges: [Bool] { lock.withLock { mutes } }
    var started: Bool { lock.withLock { running } }
    private var startCount = 0
    /// Set: the microphone does not open, for this reason.
    var startFailure: VoiceSessionError?
    /// How often the microphone was opened.
    var starts: Int { lock.withLock { startCount } }
    /// While true, `prepare` waits for `answer()`, as it does while macOS asks for the microphone.
    var holdsPrepare = false
    private var held: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { lock.withLock { held.count } }

    func answer() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { held = [] }
            return held
        }
        all.forEach { $0.resume() }
    }

    /// What the recognizer would deliver while Talk is open.
    func hear(_ phrase: HeardPhrase) {
        lock.withLock { heard }?(phrase)
    }

    /// What the recognizer has made of a phrase that goes on, during a call.
    func hearSoFar(_ text: String) {
        lock.withLock { words }?(text)
    }

    func startCall(practice: PracticeListening?, onWords: @escaping @Sendable (String) -> Void, onUtterance: @escaping @Sendable (HeardPhrase) -> Void,
                   onProblem: @escaping @Sendable (String) -> Void) throws {
        if let startFailure { throw startFailure }
        lock.withLock {
            running = true
            startCount += 1
            preference = practice
            heard = onUtterance
            words = onWords
        }
    }

    func setMuted(_ on: Bool) { lock.withLock { mutes.append(on) } }

    func prepare() async -> TalkReadiness {
        if holdsPrepare { await withCheckedContinuation { waiter in lock.withLock { held.append(waiter) } } }
        return readiness
    }

    private var problem: (@Sendable (String) -> Void)?
    /// Listening ended by itself, as after five recognitions that failed.
    func fail(_ why: String) { lock.withLock { problem }?(why) }
    var problemOfThisOpening: (@Sendable (String) -> Void)? { lock.withLock { problem } }

    func start(onUtterance: @escaping @Sendable (HeardPhrase) -> Void, onProblem: @escaping @Sendable (String) -> Void) throws {
        try start(onUtterance: onUtterance)
        lock.withLock { problem = onProblem }
    }

    func start(onUtterance: @escaping @Sendable (HeardPhrase) -> Void) throws {
        if let startFailure { throw startFailure }
        lock.withLock {
            running = true
            startCount += 1
            heard = onUtterance
        }
    }

    func stop() { lock.withLock { running = false } }
}
