import XCTest
import HeronCore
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
}

final class FakeTalkCapture: TalkCapture, @unchecked Sendable {
    var readiness: TalkReadiness = .ready
    var echoCancellationProblem: String?
    private let lock = NSLock()
    private var running = false
    private var heard: (@Sendable (HeardPhrase) -> Void)?
    private var words: (@Sendable (String) -> Void)?
    private var mutes: [Bool] = []
    var muteChanges: [Bool] { lock.withLock { mutes } }
    var started: Bool { lock.withLock { running } }

    /// What the recognizer would deliver while Talk is open.
    func hear(_ phrase: HeardPhrase) {
        lock.withLock { heard }?(phrase)
    }

    /// What the recognizer has made of a phrase that goes on, during a call.
    func hearSoFar(_ text: String) {
        lock.withLock { words }?(text)
    }

    func startCall(onWords: @escaping @Sendable (String) -> Void, onUtterance: @escaping @Sendable (HeardPhrase) -> Void,
                   onProblem: @escaping @Sendable (String) -> Void) throws {
        lock.withLock {
            running = true
            heard = onUtterance
            words = onWords
        }
    }

    func setMuted(_ on: Bool) { lock.withLock { mutes.append(on) } }

    func prepare() async -> TalkReadiness { readiness }

    func start(onUtterance: @escaping @Sendable (HeardPhrase) -> Void) throws {
        lock.withLock {
            running = true
            heard = onUtterance
        }
    }

    func stop() { lock.withLock { running = false } }
}
