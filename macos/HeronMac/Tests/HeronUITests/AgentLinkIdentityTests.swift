import XCTest
import HeronCore
@testable import HeronUI

/// Agent Link identity and "look at this" in the app (U10). The preview client stands in for the core, a fake scorer for
/// the Core ML models, and a fake frame source for the camera.
@MainActor
extension AgentLinkTests {
    private var identityNow: Date { Date(timeIntervalSince1970: 1_795_003_200) }

    private func identityClient(linkOn: Bool = true) async throws -> PreviewCoreClient {
        let preview = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: identityNow)
        try await preview.acceptRiskNotice(version: 3)
        if linkOn { try await preview.setAgentLink(true) }
        return preview
    }

    private func identityRig(_ preview: PreviewCoreClient, scorer: FakeIdentityScorer? = FakeIdentityScorer(),
                             frames: FakeLookFrames? = FakeLookFrames(), clock: ManualClock = ManualClock(100_000),
                             shutter: @escaping @MainActor () -> Void = {}) -> (IdentityStore, VoiceRing) {
        let voices = VoiceRing()
        let store = IdentityStore(client: preview, scorer: scorer, voices: voices, frames: frames,
                                  clock: { clock.now }, shutter: shutter)
        return (store, voices)
    }

    /// Runs a whole enrollment: faces at the owner's vector, then three sentences of "speech".
    private func enroll(_ identity: IdentityStore, voices: VoiceRing, clock: ManualClock) async {
        identity.beginEnrollment()
        for _ in 0..<(EnrollmentSession.minimumFaces * 2) {
            clock.now += 200
            identity.faceSampled(faces: 1, embedding: FakeIdentityScorer.ownerFace, atMs: clock.now)
        }
        for _ in EnrollmentSession.sentences {
            clock.now += 3_000
            voices.append([Float](repeating: 0.1, count: 48_000), sampleRate: 16_000, atMs: clock.now)
            await identity.finishSentence()
        }
    }

    // MARK: Scores on utterances and presence

    func test_identityScoresAttachedToUtterance() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let (identity, voices) = identityRig(preview, clock: clock)
        await enroll(identity, voices: voices, clock: clock)
        let enrollment = try XCTUnwrap(identity.enrollment)

        // The owner is at the desk while speaking.
        let start = clock.now + 100
        for i in 0..<5 {
            identity.faceSampled(faces: 1, embedding: FakeIdentityScorer.ownerFace, atMs: start + Int64(i) * 500)
        }
        voices.append([Float](repeating: 0.1, count: 40_000), sampleRate: 16_000, atMs: start + 2_500)
        let phrase = SpokenUtterance(text: "what's next", source: .desk, startMs: start, endMs: start + 2_000)

        let scored = await identity.evidence(for: phrase)
        let evidence = try XCTUnwrap(scored)
        XCTAssertEqual(evidence.facesMin, 1)
        XCTAssertEqual(evidence.facesMax, 1)
        XCTAssertEqual(evidence.faceScore, 1, accuracy: 1e-6, "the same face as enrolled")
        XCTAssertEqual(evidence.voiceScore, 1, accuracy: 1e-6, "the same voice as enrolled")
        XCTAssertEqual(evidence.enrollmentVersion, enrollment.version)
        XCTAssertEqual(evidence.faceSamples, 5)
        // On the wire: only numbers and the version, in the core's field names.
        let wire = try XCTUnwrap(CoreWire.utteranceBody(SpokenUtterance(text: "x", source: .desk, startMs: 1, endMs: 2, evidence: evidence),
                                                       sessionID: nil, agent: nil)["evidence"] as? [String: Any])
        XCTAssertEqual(Set(wire.keys), ["faces_min", "faces_max", "face_span_ms", "face_score", "voice_score", "face_samples", "enrollment_version"])

        // Presence carries the latest one-face score against the same enrollment.
        let presence = try XCTUnwrap(identity.presenceScore())
        XCTAssertEqual(presence.version, enrollment.version)
        XCTAssertEqual(presence.score, 1, accuracy: 1e-6)

        // Through the store the app builds: the desk listener's hook and Talk's both reach the same evidence.
        let rig = LinkRig(preview: preview, now: identityNow)
        XCTAssertNotNil(rig.listener.evidence, "the desk listener asks identity for evidence")
        XCTAssertNotNil(rig.observer.identity, "presence asks identity for a score")
    }

    func test_identityFaceScoreIsMinimumOverSpan() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let (identity, voices) = identityRig(preview, clock: clock)
        await enroll(identity, voices: voices, clock: clock)

        let start = clock.now + 100
        // One face throughout, but the third frame matches less well (the owner turned away).
        let turned = FakeIdentityScorer.turned(by: 0.6)
        let faces = [FakeIdentityScorer.ownerFace, FakeIdentityScorer.ownerFace, turned, FakeIdentityScorer.ownerFace]
        for (i, face) in faces.enumerated() {
            identity.faceSampled(faces: 1, embedding: face, atMs: start + Int64(i) * 500)
        }
        voices.append([Float](repeating: 0.1, count: 40_000), sampleRate: 16_000, atMs: start + 2_500)
        let phrase = SpokenUtterance(text: "send it", source: .desk, startMs: start, endMs: start + 1_600)

        let scored = await identity.evidence(for: phrase)
        let evidence = try XCTUnwrap(scored)
        let lowest = Embedding.cosine(turned, FakeIdentityScorer.ownerFace)
        XCTAssertLessThan(lowest, 0.9)
        XCTAssertEqual(evidence.faceScore, lowest, accuracy: 1e-6, "the lowest score over the span, not the average or the last")
        XCTAssertEqual(evidence.faceSamples, 4)

        // A second person in the frame breaks the span: nothing after it counts.
        identity.faceSampled(faces: 2, embedding: nil, atMs: start + 2_000)
        voices.append([Float](repeating: 0.1, count: 16_000), sampleRate: 16_000, atMs: start + 3_500)
        let later = await identity.evidence(for: SpokenUtterance(text: "x", source: .desk, startMs: start + 1_900, endMs: start + 3_000))
        let crowded = try XCTUnwrap(later)
        XCTAssertEqual(crowded.facesMax, 2)
    }

    // MARK: Enrollment

    func test_enrollCapturesFaceAndThreeSentences() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let scorer = FakeIdentityScorer()
        let (identity, voices) = identityRig(preview, scorer: scorer, clock: clock)
        XCTAssertFalse(identity.isEnrolled)
        XCTAssertEqual(identity.statusLine, AgentLinkStore.notEnrolledLine)

        identity.beginEnrollment()
        XCTAssertEqual(identity.step, .face(collected: 0))
        // Two people, or a face without an embedding, add nothing.
        identity.faceSampled(faces: 2, embedding: nil, atMs: clock.now)
        XCTAssertEqual(identity.step, .face(collected: 0))
        for i in 1...(EnrollmentSession.minimumFaces * 2) {
            clock.now += 200
            identity.faceSampled(faces: 1, embedding: FakeIdentityScorer.ownerFace, atMs: clock.now)
            if i < EnrollmentSession.minimumFaces * 2 { XCTAssertEqual(identity.step, .face(collected: i)) }
        }
        XCTAssertEqual(identity.step, .sentence(index: 0, text: EnrollmentSession.sentences[0]))
        for (index, _) in EnrollmentSession.sentences.enumerated() {
            if case .sentence(let shown, _) = identity.step { XCTAssertEqual(shown, index) } else { XCTFail("sentence \(index) not shown") }
            clock.now += 3_000
            voices.append([Float](repeating: 0.1, count: 48_000), sampleRate: 16_000, atMs: clock.now)
            await identity.finishSentence()
        }
        XCTAssertEqual(identity.step, .idle)
        XCTAssertEqual(scorer.voiceCalls, 3, "one voice embedding per sentence")
        let stored = try XCTUnwrap(identity.enrollment)
        XCTAssertEqual(stored.face.count, IdentityModelID.faceDimension)
        XCTAssertEqual(stored.voice.count, IdentityModelID.voiceDimension)
        XCTAssertEqual(stored.pins, scorer.pins, "the core is told which models made the templates")
        XCTAssertTrue(identity.isEnrolled)
        XCTAssertFalse(identity.trustVerifiedVoice, "trust stays off after enrolling")
    }

    private func readFaces(_ identity: IdentityStore, clock: ManualClock) {
        for _ in 0..<(EnrollmentSession.minimumFaces * 2) {
            clock.now += 200
            identity.faceSampled(faces: 1, embedding: FakeIdentityScorer.ownerFace, atMs: clock.now)
        }
    }

    private func speak(_ voices: VoiceRing, clock: ManualClock) {
        clock.now += 3_000
        voices.append([Float](repeating: 0.1, count: 48_000), sampleRate: 16_000, atMs: clock.now)
    }

    func test_pressingDoneTwiceCountsASentenceOnce() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let scorer = FakeIdentityScorer()
        let hold = DispatchSemaphore(value: 0)
        scorer.hold = hold
        let (identity, voices) = identityRig(preview, scorer: scorer, clock: clock)
        identity.beginEnrollment()
        readFaces(identity, clock: clock)
        speak(voices, clock: clock)
        let first = Task { await identity.finishSentence() }, second = Task { await identity.finishSentence() }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(identity.isScoring)
        scorer.hold = nil
        hold.signal(); hold.signal()
        await first.value
        await second.value
        XCTAssertEqual(identity.step, .sentence(index: 1, text: EnrollmentSession.sentences[1]))
        XCTAssertFalse(identity.isScoring)
        for _ in 1..<EnrollmentSession.sentences.count {
            speak(voices, clock: clock)
            await identity.finishSentence()
        }
        XCTAssertTrue(identity.isEnrolled)
        XCTAssertEqual(scorer.voiceCalls, 3, "one voice embedding per sentence")
    }

    /// Agent Link on and someone in view, with an enrollment store on the same clock.
    private func enrollingRig(_ preview: PreviewCoreClient) async -> (LinkRig, VoiceRing) {
        let clock = ManualClock(100_000)
        let (identity, voices) = identityRig(preview, clock: clock)
        let rig = LinkRig(preview: preview, now: identityNow, clock: clock, identity: identity)
        await rig.turnLinkOn()
        rig.listener.setPresent(true)
        return (rig, voices)
    }

    func test_sentencesReadForEnrollmentAreNotSentToAnAgent() async throws {
        let preview = try await identityClient(linkOn: false)
        let (rig, voices) = await enrollingRig(preview)
        let identity = rig.store.identity
        XCTAssertNil(rig.store.enrollBlock)
        rig.store.beginEnrollment()
        readFaces(identity, clock: rig.clock)
        var lastBegan: Int64 = 0
        for (index, sentence) in EnrollmentSession.sentences.enumerated() {
            lastBegan = rig.clock.now + 500
            speak(voices, clock: rig.clock)
            if index < EnrollmentSession.sentences.count - 1 { rig.capture.hear(HeardPhrase(words: sentence, startMs: lastBegan)) }
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertTrue(rig.capture.isRunning, "the microphone records what is read")
            await identity.finishSentence()
        }
        XCTAssertTrue(identity.isEnrolled)
        // The last sentence is recognized only now.
        rig.capture.hear(HeardPhrase(words: EnrollmentSession.sentences[2], startMs: lastBegan))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(preview.sentUtterances.isEmpty)

        rig.clock.now += 2_000
        rig.capture.hear(HeardPhrase(words: "Heron, what's next?", startMs: rig.clock.now - 1_000))
        for _ in 0..<200 where preview.sentUtterances.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(preview.sentUtterances.map(\.utterance.text), ["Heron, what's next?"], "afterwards Heron listens again")
    }

    func test_enrollingNeedsAHeronThatSeesAndHears() async throws {
        let preview = try await identityClient(linkOn: false)
        let (rig, _) = await enrollingRig(preview)
        let identity = rig.store.identity
        rig.store.beginEnrollment()
        XCTAssertEqual(identity.step, .face(collected: 0))
        await rig.store.setPaused(true)
        XCTAssertEqual(rig.store.enrollBlock, "Resume Agent Link to enroll.")
        rig.store.tick()
        XCTAssertEqual(identity.step, .failed("Enrolling stopped, because Heron could no longer see and hear you."))
        identity.cancelEnrollment()
        rig.store.beginEnrollment()
        XCTAssertEqual(identity.step, .idle, "not offered while paused")

        await rig.store.setPaused(false)
        XCTAssertNil(rig.store.enrollBlock)
        rig.listener.setTalkOpen(true)
        XCTAssertEqual(rig.store.enrollBlock, "End Talk or the call to enroll.")
        rig.listener.setTalkOpen(false)
        rig.calls.inCall = true
        rig.store.tick()
        XCTAssertEqual(rig.store.enrollBlock, "You can enroll when Heron can see and hear you.")
        await rig.store.turnOff()
        XCTAssertNotNil(rig.store.enrollBlock)
    }

    func test_aMicrophoneThatWasOffIsNotCalledSilent() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let (identity, _) = identityRig(preview, clock: clock)
        identity.beginEnrollment()
        readFaces(identity, clock: clock)
        clock.now += 3_000
        await identity.finishSentence()
        guard case .failed(let reason) = identity.step else { return XCTFail("nothing was recorded") }
        XCTAssertTrue(reason.contains("was not on"), reason)
    }

    func test_silenceIsNotSavedAsTheOwnersVoice() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let scorer = FakeIdentityScorer()
        let (identity, voices) = identityRig(preview, scorer: scorer, clock: clock)
        identity.beginEnrollment()
        readFaces(identity, clock: clock)
        clock.now += 3_000
        voices.append([Float](repeating: 0.0001, count: 48_000), sampleRate: 16_000, atMs: clock.now)
        await identity.finishSentence()
        guard case .failed(let reason) = identity.step else { return XCTFail("a switched-off microphone must not pass") }
        XCTAssertTrue(reason.contains("no sound"))
        XCTAssertEqual(scorer.voiceCalls, 0)
        XCTAssertFalse(identity.isEnrolled)
        XCTAssertFalse(VoiceRing.isSilent([Float](repeating: 0, count: 16_000) + [Float](repeating: 0.01, count: 1_600)), "a quiet voice after a pause counts")
    }

    func test_aSentenceScoredAfterCancelChangesNothing() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let scorer = FakeIdentityScorer()
        let (identity, voices) = identityRig(preview, scorer: scorer, clock: clock)
        identity.beginEnrollment()
        readFaces(identity, clock: clock)
        for restarts in [false, true] {
            let hold = DispatchSemaphore(value: 0)
            scorer.hold = hold
            speak(voices, clock: clock)
            let late = Task { await identity.finishSentence() }
            try await Task.sleep(for: .milliseconds(50))
            identity.cancelEnrollment()
            if restarts { identity.beginEnrollment() }
            scorer.hold = nil
            hold.signal()
            await late.value
            XCTAssertEqual(identity.step, restarts ? .face(collected: 0) : .idle)
            identity.beginEnrollment()
            readFaces(identity, clock: clock)
        }
        let answer = try await preview.linkEnrollment()
        XCTAssertNil(answer.enrollment)
    }

    /// Once the templates are on their way there is nothing left to cancel, so the page never says it was.
    func test_savingAnEnrollmentCannotBeCancelled() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let (identity, voices) = identityRig(preview, clock: clock)
        preview.runBeforeEnrollReturns { @MainActor in
            identity.cancelEnrollment()
            XCTAssertEqual(identity.step, .saving)
        }
        await enroll(identity, voices: voices, clock: clock)
        XCTAssertEqual(identity.step, .idle)
        XCTAssertTrue(identity.isEnrolled)
    }

    func test_enrollDeleteRemovesTemplates() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let (identity, voices) = identityRig(preview, clock: clock)
        await enroll(identity, voices: voices, clock: clock)
        let before = try await preview.linkEnrollment()
        XCTAssertNotNil(before.enrollment)

        await identity.deleteEnrollment()

        XCTAssertNil(identity.enrollment)
        let after = try await preview.linkEnrollment()
        XCTAssertNil(after.enrollment, "the core no longer has the templates")
        XCTAssertNil(identity.presenceScore(), "no score without an enrollment")
        let phrase = SpokenUtterance(text: "hi", source: .desk, startMs: clock.now, endMs: clock.now + 2_000)
        let evidence = await identity.evidence(for: phrase)
        XCTAssertNil(evidence, "nothing is scored after Delete")

        // Agent Link off: the core deletes them, and the app forgets its copy.
        await enroll(identity, voices: voices, clock: clock)
        XCTAssertTrue(identity.isEnrolled)
        identity.linkTurnedOff()
        XCTAssertFalse(identity.isEnrolled)
        XCTAssertTrue(voices.slice(startMs: 0, endMs: clock.now + 1).isEmpty, "the heard audio is dropped too")
    }

    func test_enrollStaleShowsReenroll() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let (identity, voices) = identityRig(preview, clock: clock)
        await enroll(identity, voices: voices, clock: clock)
        XCTAssertFalse(identity.needsReenroll)

        preview.markEnrollmentStale()
        await identity.load()

        XCTAssertTrue(identity.needsReenroll)
        XCTAssertEqual(identity.statusLine, "Heron was updated: re-enroll so it can tell your face and voice again.")
        identity.faceSampled(faces: 1, embedding: FakeIdentityScorer.ownerFace, atMs: clock.now + 10)
        XCTAssertNil(identity.presenceScore(), "a stale enrollment scores nothing")
        let phrase = SpokenUtterance(text: "hi", source: .desk, startMs: clock.now, endMs: clock.now + 2_000)
        let evidence = await identity.evidence(for: phrase)
        XCTAssertNil(evidence)
        XCTAssertFalse(identity.canTrustVerifiedVoice)

        // Re-enroll replaces it.
        await enroll(identity, voices: voices, clock: clock)
        XCTAssertFalse(identity.needsReenroll)
        XCTAssertEqual(identity.enrollment?.version, "preview-2")
    }

    func test_trustVerifiedVoiceNeedsMeasuredRates() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let (identity, voices) = identityRig(preview, clock: clock)
        await enroll(identity, voices: voices, clock: clock)

        await identity.setTrustVerifiedVoice(true)

        XCTAssertFalse(identity.trustVerifiedVoice, "no measured rates on this Mac, so the switch stays off")
        let core = try await preview.linkEnrollment()
        XCTAssertFalse(core.trustVerifiedVoice)
    }

    // MARK: Look at this

    func test_lookRequestPostsOneFrame() async throws {
        let preview = try await identityClient()
        let frames = FakeLookFrames()
        let (identity, _) = identityRig(preview, frames: frames)
        preview.openLook(id: "look-1")

        await identity.lookRequested(id: "look-1")
        await identity.lookRequested(id: "look-1")

        XCTAssertEqual(preview.lookFrames.map(\.id), ["look-1"], "one frame, once")
        XCTAssertEqual(preview.lookFrames.first?.bytes, FakeLookFrames.jpeg.count)
        XCTAssertEqual(frames.asked, 1, "the camera is asked once")
        XCTAssertNil(identity.error)
    }

    func test_lookShowsSentAFrame() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let shutters = Counter()
        let (identity, _) = identityRig(preview, clock: clock, shutter: { shutters.n += 1 })
        let rig = LinkRig(preview: preview, now: identityNow)
        let link = AgentLinkStore(client: preview, observer: rig.observer, listener: rig.listener, audio: rig.audio,
                                  permissions: rig.permissions, watcher: rig.watcher, identity: identity,
                                  defaults: rig.defaults, tickEvery: nil)
        XCTAssertNotEqual(link.statusText, "Sent a frame")
        preview.openLook(id: "look-2")

        await identity.lookRequested(id: "look-2")
        XCTAssertEqual(link.statusText, "Sent a frame", "the menu bar line says so")

        XCTAssertTrue(identity.showsSentAFrame)
        XCTAssertEqual(shutters.n, 1, "the shutter sound plays when a frame leaves")
        clock.now += IdentityStore.sentFrameMs - 1
        XCTAssertTrue(identity.showsSentAFrame)
        clock.now += 1
        XCTAssertFalse(identity.showsSentAFrame, "shown for 5 seconds")
    }

    func test_lookExpiredIdPostsNothing() async throws {
        let preview = try await identityClient()
        let clock = ManualClock(100_000)
        let frames = FakeLookFrames()
        let shutters = Counter()
        let (identity, _) = identityRig(preview, frames: frames, clock: clock, shutter: { shutters.n += 1 })
        preview.openLook(id: "late")

        // The request reached the app more than 5 seconds after the core made it.
        await identity.lookRequested(id: "late", receivedMs: clock.now - IdentityStore.lookExpiryMs - 1)
        XCTAssertTrue(preview.lookFrames.isEmpty)
        XCTAssertEqual(frames.asked, 0, "the camera isn't even asked")

        // The camera took too long: the frame came after the id expired, so it is dropped.
        frames.delay = { clock.now += IdentityStore.lookExpiryMs + 1 }
        preview.openLook(id: "slow")
        await identity.lookRequested(id: "slow")
        XCTAssertTrue(preview.lookFrames.isEmpty)
        XCTAssertEqual(shutters.n, 0)
        XCTAssertFalse(identity.showsSentAFrame)
    }

    func test_lookRequestEventDecoded() throws {
        let events = try CoreWire.events(jsonLines: #"{"seq":7,"session_id":"","type":"look_request","id":"3f2a"}"#)
        XCTAssertEqual(events.count, 1)
        guard case .lookRequest(let id) = events[0].kind else { return XCTFail("not a look request: \(events[0].kind)") }
        XCTAssertEqual(id, "3f2a")
        XCTAssertThrowsError(try CoreWire.events(jsonLines: #"{"seq":8,"type":"look_request"}"#), "a look request needs its id")
    }
}

/// Embeddings from fixed vectors, so scores are exact: the owner's face is e0, a turned face is rotated toward e1.
final class FakeIdentityScorer: IdentityScoring, @unchecked Sendable {
    static let ownerFace: [Float] = (0..<IdentityModelID.faceDimension).map { $0 == 0 ? 1 : 0 }
    static func turned(by angle: Float) -> [Float] {
        (0..<IdentityModelID.faceDimension).map { $0 == 0 ? cos(angle) : $0 == 1 ? sin(angle) : 0 }
    }

    let pins = IdentityModelPins(faceSHA256: String(repeating: "a", count: 64), voiceSHA256: String(repeating: "b", count: 64),
                                 voiceMeanSHA256: nil)
    var voiceMean: [Float]? { nil }
    private let lock = NSLock()
    private var voices = 0
    private var held: DispatchSemaphore?
    /// A score waits here while it is set.
    var hold: DispatchSemaphore? { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
    var voiceCalls: Int { lock.withLock { voices } }

    func faceEmbedding(rgb: [UInt8]) throws -> [Float] { Self.ownerFace }

    func voiceEmbedding(samples: [Float]) throws -> [Float] {
        guard samples.count >= 16_000 else { throw IdentityError("Too little speech.") }
        lock.withLock { voices += 1 }
        hold?.wait()
        return (0..<IdentityModelID.voiceDimension).map { $0 == 0 ? 1 : 0 }
    }
}

/// The camera for "look at this": a fixed JPEG, counted.
final class FakeLookFrames: LookFrameSource, @unchecked Sendable {
    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0xFF, 0xD9])
    private let lock = NSLock()
    private var count = 0
    var asked: Int { lock.withLock { count } }
    /// Runs before the frame is returned, so a test can move the clock past the expiry.
    var delay: (@Sendable () -> Void)?

    func nextJPEG(timeoutMs: Int64) async -> Data? {
        lock.withLock { count += 1 }
        delay?()
        return Self.jpeg
    }
}

@MainActor
final class Counter {
    var n = 0
}
