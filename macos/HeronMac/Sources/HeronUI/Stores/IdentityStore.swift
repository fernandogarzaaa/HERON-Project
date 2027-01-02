import Foundation
import HeronCore
import Observation

/// Agent Link identity and "look at this" in the app (agent-link.md §7, §8; U10).
///
/// - Enrollment: about 10 seconds of the owner's face, then three sentences read aloud. The averaged templates go to the core
///   once; nothing else is kept. Re-enroll replaces them, Delete removes them, and a stale enrollment (a model or threshold
///   changed) is shown with Re-enroll.
/// - Scoring: each one-face camera frame is compared with the face template, and a phrase's audio with the voice template.
///   Only the scores leave, as an utterance's `evidence` and presence's `face_score`. The core applies the thresholds.
/// - Look: on a `look_request` the next camera frame goes to the core as a JPEG, once, and the menu bar shows "Sent a frame"
///   for 5 seconds with the shutter sound. A request older than 5 seconds posts nothing.
/// - "Trust my verified voice" (`link_owner_verdict`) stays off and can't be turned on until this Mac's measured rates exist.
@MainActor
@Observable
public final class IdentityStore {
    /// How long "Sent a frame" shows.
    public static let sentFrameMs: Int64 = 5_000
    /// A look id expires this long after the core asked.
    public static let lookExpiryMs: Int64 = 5_000
    /// Speech shorter than this is not scored: a short phrase's voice embedding says too little.
    public static let minimumVoiceMs: Int64 = 1_000

    public enum EnrollStep: Equatable, Sendable {
        case idle
        /// Looking at the owner: `faces` of the needed embeddings so far.
        case face(collected: Int)
        /// Reading sentence `index` (0-based) aloud; `startedMs` is when the owner began.
        case sentence(index: Int, text: String)
        case saving
        case failed(String)

        var isUnderWay: Bool {
            switch self {
            case .face, .sentence, .saving: true
            case .idle, .failed: false
            }
        }
    }

    public private(set) var enrollment: LinkEnrollment?
    public private(set) var trustVerifiedVoice = false
    public private(set) var step: EnrollStep = .idle {
        didSet { if oldValue.isUnderWay, !step.isUnderWay { enrolledUntilMs = clock() } }
    }
    /// Why identity can't run on this Mac (no models), in words. Nil when it can.
    public private(set) var unavailable: String?
    public private(set) var error: String?
    /// Until when the menu bar shows "Sent a frame".
    public private(set) var sentFrameUntilMs: Int64?
    /// What this Mac measured (spike "Measurement protocol"), in words. Nil until it has been measured, and then
    /// "Trust my verified voice" stays off.
    public private(set) var measuredRates: String?

    @ObservationIgnored public private(set) var timeline = FaceTimeline()
    @ObservationIgnored private let client: any CoreClientProtocol
    @ObservationIgnored private let scorer: (any IdentityScoring)?
    @ObservationIgnored private let voices: VoiceRing
    @ObservationIgnored private let frames: (any LookFrameSource)?
    @ObservationIgnored private let clock: @Sendable () -> Int64
    @ObservationIgnored private let shutter: @MainActor () -> Void
    @ObservationIgnored private var session: EnrollmentSession?
    @ObservationIgnored private var sentenceStartMs: Int64 = 0
    /// When the last enrollment ended, one way or another.
    @ObservationIgnored private var enrolledUntilMs: Int64?
    /// Look ids already handled, so one is never posted twice.
    @ObservationIgnored private var looked: Set<String> = []

    public init(client: any CoreClientProtocol, scorer: (any IdentityScoring)?, voices: VoiceRing, frames: (any LookFrameSource)?,
                unavailable: String? = nil, measuredRates: String? = nil,
                clock: @escaping @Sendable () -> Int64 = { HostClock.nowMs() }, shutter: @escaping @MainActor () -> Void = {}) {
        self.client = client
        self.scorer = scorer
        self.voices = voices
        self.frames = frames
        self.unavailable = scorer == nil ? (unavailable ?? "Identity models are not installed, so nothing heard is verified.") : nil
        self.measuredRates = measuredRates
        self.clock = clock
        self.shutter = shutter
    }

    // MARK: What Settings shows

    public var isEnrolled: Bool { enrollment != nil }
    public var needsReenroll: Bool { enrollment?.stale == true }
    public var statusLine: String {
        if let unavailable { return unavailable }
        guard let enrollment else { return AgentLinkStore.notEnrolledLine }
        return enrollment.stale ? "Heron was updated: re-enroll so it can tell your face and voice again." : "Enrolled: Heron knows your face and voice."
    }
    /// Trust can only be turned on once this Mac's false-accept and false-reject rates have been measured and shown.
    public var canTrustVerifiedVoice: Bool { measuredRates != nil && isEnrolled && !needsReenroll }
    public var showsSentAFrame: Bool { sentFrameUntilMs.map { clock() < $0 } ?? false }

    // MARK: Loading

    public func load() async {
        do {
            let answer = try await client.linkEnrollment()
            enrollment = answer.enrollment
            trustVerifiedVoice = answer.trustVerifiedVoice
            error = nil
        } catch {
            if !calledOff(error) { self.error = describe(error) }
        }
    }

    /// Agent Link went off: the core deleted the templates.
    public func linkTurnedOff() {
        enrollment = nil
        trustVerifiedVoice = false
        session = nil
        step = .idle
        attempt += 1
        isScoring = false
        timeline.clear()
        voices.clear()
    }

    // MARK: Camera samples

    /// One camera sample from `IdentityCamera`: the face count and, for one face, its embedding.
    public func faceSampled(faces: Int, embedding: [Float]?, atMs: Int64) {
        if case .face = step, faces == 1, let embedding {
            session?.addFace(embedding)
            let collected = session?.faces.count ?? 0
            step = .face(collected: collected)
            if let session, session.facesDone, atMs - session.startedMs >= EnrollmentSession.faceSeconds * 1_000 || collected >= EnrollmentSession.minimumFaces * 2 {
                beginSentence(0)
            }
        }
        var score: Double?
        if faces == 1, let embedding, let enrollment, !enrollment.stale {
            score = Embedding.cosine(embedding, enrollment.face)
        }
        timeline.record(FaceSample(atMs: atMs, faces: faces, score: score))
    }

    /// What presence reports carry: the latest one-face score and the enrollment it was scored against.
    public func presenceScore() -> (score: Double, version: String)? {
        guard let enrollment, !enrollment.stale, let score = timeline.latestScore else { return nil }
        return (score, enrollment.version)
    }

    // MARK: Evidence

    /// The evidence for one phrase: the camera's samples around it and its voice's score. Nil before enrollment, for a stale
    /// one, without models, or for too little speech.
    public func evidence(for utterance: SpokenUtterance) async -> UtteranceEvidence? {
        guard let scorer, let enrollment, !enrollment.stale else { return nil }
        guard utterance.endMs - utterance.startMs >= Self.minimumVoiceMs else { return nil }
        let audio = voices.slice(startMs: utterance.startMs, endMs: utterance.endMs)
        guard !audio.isEmpty else { return nil }
        let template = enrollment.voice
        let voiceScore = await Task.detached { () -> Double? in
            guard let embedding = try? scorer.voiceEmbedding(samples: audio) else { return nil }
            return Embedding.cosine(Embedding.centered(embedding, mean: scorer.voiceMean), template)
        }.value
        guard let voiceScore else { return nil }
        return timeline.evidence(startMs: utterance.startMs, endMs: utterance.endMs, voiceScore: voiceScore, enrollmentVersion: enrollment.version)
    }

    // MARK: Enrollment

    /// The sentence just read is being scored.
    public private(set) var isScoring = false
    /// Counts enrollments started and left, so a slow answer only counts for its own.
    @ObservationIgnored private var attempt = 0

    /// Starts (or restarts) enrollment: the face first.
    public func beginEnrollment() {
        guard scorer != nil else { step = .failed(unavailable ?? "Identity isn't available."); return }
        guard step != .saving else { return }
        attempt += 1
        isScoring = false
        session = EnrollmentSession(startedMs: clock())
        step = .face(collected: 0)
        error = nil
    }

    /// Not once it is being saved: the templates are on their way to the core.
    public func cancelEnrollment() {
        guard step != .saving else { return }
        attempt += 1
        isScoring = false
        session = nil
        step = .idle
    }

    /// Heron stopped seeing or hearing the owner, so the enrollment can't go on.
    public func interruptEnrollment(_ reason: String) {
        switch step {
        case .face, .sentence:
            cancelEnrollment()
            step = .failed(reason)
        case .idle, .saving, .failed: break
        }
    }

    /// A phrase that began at `startMs` may be a sentence read for enrollment: it is not said to an agent. The last one
    /// is often recognized after the enrollment has ended.
    public func isReadingAloud(startMs: Int64) -> Bool {
        step.isUnderWay || enrolledUntilMs.map { startMs < $0 } == true
    }

    private func beginSentence(_ index: Int) {
        sentenceStartMs = clock()
        step = .sentence(index: index, text: EnrollmentSession.sentences[index])
    }

    /// The owner finished reading the sentence on screen: its audio, from when it was shown, is scored.
    public func finishSentence() async {
        guard case .sentence(let index, _) = step, let scorer, !isScoring else { return }
        let mine = attempt
        isScoring = true
        let audio = voices.slice(startMs: sentenceStartMs, endMs: clock())
        guard !audio.isEmpty else {
            isScoring = false
            step = .failed("Heron’s microphone was not on while you read. Stay in view of the camera and enroll again.")
            return
        }
        // The model makes a voice out of silence too, and that would be saved as the owner's.
        guard !VoiceRing.isSilent(audio) else {
            isScoring = false
            step = .failed("The microphone picked up no sound. Check which one is chosen in System Settings › Sound, then enroll again.")
            return
        }
        let embedding = await Task.detached { try? scorer.voiceEmbedding(samples: audio) }.value
        guard mine == attempt else { return }
        isScoring = false
        guard let embedding else {
            step = .failed("Heron didn't hear enough of that sentence. Try again, a little louder.")
            return
        }
        session?.addSentence(embedding)
        if index + 1 < EnrollmentSession.sentences.count {
            beginSentence(index + 1)
        } else {
            await save()
        }
    }

    private func save() async {
        guard let scorer, let session, let templates = session.templates(voiceMean: scorer.voiceMean) else {
            step = .failed("Enrollment didn't collect enough. Try again.")
            return
        }
        step = .saving
        let mine = attempt
        do {
            _ = try await client.enroll(face: templates.face, voice: templates.voice, pins: scorer.pins)
            if mine == attempt {
                self.session = nil
                step = .idle
            }
            await load()
        } catch {
            guard mine == attempt else { return }
            step = .failed(describe(error))
        }
    }

    /// "Delete my face and voice data".
    public func deleteEnrollment() async {
        do {
            try await client.deleteEnrollment()
            enrollment = nil
            trustVerifiedVoice = false
            timeline.clear()
            error = nil
        } catch {
            self.error = describe(error)
        }
    }

    /// "Trust my verified voice". Refused here until the measured rates exist.
    public func setTrustVerifiedVoice(_ on: Bool) async {
        guard !on || canTrustVerifiedVoice else { return }
        do {
            try await client.setTrustVerifiedVoice(on)
            trustVerifiedVoice = on
        } catch {
            self.error = describe(error)
        }
    }

    // MARK: Look at this

    /// The core asked for one frame (`look_request`), `receivedMs` on the host clock.
    public func lookRequested(id: String, receivedMs: Int64? = nil) async {
        guard looked.insert(id).inserted else { return }
        let asked = receivedMs ?? clock()
        guard let frames else { return }
        let left = Self.lookExpiryMs - (clock() - asked)
        guard left > 0, let jpeg = await frames.nextJPEG(timeoutMs: left) else { return }
        // Too late now: the core has expired the id, so nothing is sent.
        guard clock() - asked <= Self.lookExpiryMs else { return }
        do {
            try await client.postLookFrame(id: id, jpeg: jpeg)
            let until = clock() + Self.sentFrameMs
            sentFrameUntilMs = until
            shutter()
            // Time passing alone redraws nothing: clearing the value takes "Sent a frame" out of the menu bar.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(Self.sentFrameMs))
                if let self, self.sentFrameUntilMs == until { self.sentFrameUntilMs = nil }
            }
        } catch {
            self.error = describe(error)
        }
    }

    private func describe(_ error: Error) -> String {
        if let core = error as? CoreError, case .failed(let text) = core { return text }
        if let identity = error as? IdentityError { return identity.message }
        return error.localizedDescription
    }
}
