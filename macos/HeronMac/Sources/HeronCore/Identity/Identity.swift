import Foundation

// Agent Link identity on the Mac (agent-link.md §7, U10). Embeddings are computed here, compared with the owner's
// enrolled templates here, and only the resulting scores cross to the core. No frame and no audio leaves this file's
// types: the evidence carries numbers only.

/// The pinned models, as the core checks them (`src/link/enrollment.rs`).
public enum IdentityModelID {
    public static let face = "sface-2021dec"
    public static let voice = "wespeaker-voxceleb-resnet34"
    public static let faceDimension = 128
    public static let voiceDimension = 256
}

/// Which compiled models produced an embedding, for `POST /api/link/enrollment` and the enrollment version.
public struct IdentityModelPins: Sendable, Equatable {
    public var faceSHA256: String
    public var voiceSHA256: String
    public var voiceMeanSHA256: String?

    public init(faceSHA256: String, voiceSHA256: String, voiceMeanSHA256: String?) {
        self.faceSHA256 = faceSHA256
        self.voiceSHA256 = voiceSHA256
        self.voiceMeanSHA256 = voiceMeanSHA256
    }

    /// Reads `identity.sha256` as `convert-identity-models.sh` writes it: `<sha>  <name>` per line.
    public static func parse(_ text: String) -> IdentityModelPins? {
        var found: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, parts[0].count == 64 else { continue }
            found[String(parts[1])] = String(parts[0])
        }
        guard let face = found["face.mlmodelc"], let voice = found["voice.mlmodelc"] else { return nil }
        return IdentityModelPins(faceSHA256: face, voiceSHA256: voice, voiceMeanSHA256: found["voice_mean.json"])
    }
}

/// The owner's enrollment as the core keeps it (`GET /api/link/enrollment`).
public struct LinkEnrollment: Sendable, Equatable {
    public var version: String
    /// A model or threshold changed since enrollment: Settings offers Re-enroll, and nothing heard is verified.
    public var stale: Bool
    public var faceThreshold: Double
    public var voiceThreshold: Double
    public var face: [Float]
    public var voice: [Float]
    public var pins: IdentityModelPins

    public init(version: String, stale: Bool, faceThreshold: Double, voiceThreshold: Double, face: [Float], voice: [Float], pins: IdentityModelPins) {
        self.version = version
        self.stale = stale
        self.faceThreshold = faceThreshold
        self.voiceThreshold = voiceThreshold
        self.face = face
        self.voice = voice
        self.pins = pins
    }
}

/// What the Mac measured around one utterance (agent-link.md §2, `evidence`). Numbers only.
public struct UtteranceEvidence: Sendable, Equatable {
    public var facesMin: Int
    public var facesMax: Int
    public var faceSpanStartMs: Int64
    public var faceSpanEndMs: Int64
    /// The lowest owner-match score over the frames in the face span.
    public var faceScore: Double
    public var voiceScore: Double
    public var faceSamples: Int
    public var enrollmentVersion: String

    public init(facesMin: Int, facesMax: Int, faceSpanStartMs: Int64, faceSpanEndMs: Int64, faceScore: Double, voiceScore: Double,
                faceSamples: Int, enrollmentVersion: String) {
        self.facesMin = facesMin
        self.facesMax = facesMax
        self.faceSpanStartMs = faceSpanStartMs
        self.faceSpanEndMs = faceSpanEndMs
        self.faceScore = faceScore
        self.voiceScore = voiceScore
        self.faceSamples = faceSamples
        self.enrollmentVersion = enrollmentVersion
    }

    /// The `evidence` object of `POST /api/voice/utterance`.
    public var wire: [String: Any] {
        [
            "faces_min": facesMin, "faces_max": facesMax,
            "face_span_ms": ["start": faceSpanStartMs, "end": faceSpanEndMs],
            "face_score": faceScore, "voice_score": voiceScore,
            "face_samples": faceSamples, "enrollment_version": enrollmentVersion,
        ]
    }
}

/// Vector arithmetic for embeddings.
public enum Embedding {
    public static func normalized(_ v: [Float]) -> [Float] {
        let norm = sqrt(v.reduce(0) { $0 + Double($1) * Double($1) })
        guard norm > 0 else { return v }
        return v.map { Float(Double($0) / norm) }
    }

    /// Cosine similarity; 0 when either vector is empty, zero or of another length.
    public static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0, na = 0.0, nb = 0.0
        for i in a.indices {
            dot += Double(a[i]) * Double(b[i])
            na += Double(a[i]) * Double(a[i])
            nb += Double(b[i]) * Double(b[i])
        }
        guard na > 0, nb > 0 else { return 0 }
        return dot / (na.squareRoot() * nb.squareRoot())
    }

    /// The template: the mean of the normalised embeddings, normalised again. Nil for none, or vectors of mixed length.
    public static func average(_ vectors: [[Float]]) -> [Float]? {
        guard let first = vectors.first, !first.isEmpty, vectors.allSatisfy({ $0.count == first.count }) else { return nil }
        var sum = [Double](repeating: 0, count: first.count)
        for v in vectors { for (i, x) in normalized(v).enumerated() { sum[i] += Double(x) } }
        return normalized(sum.map { Float($0 / Double(vectors.count)) })
    }

    /// Voice embeddings are centred with the fixed public mean before averaging or scoring (spike, "Thresholds").
    public static func centered(_ v: [Float], mean: [Float]?) -> [Float] {
        guard let mean, mean.count == v.count else { return v }
        return zip(v, mean).map { $0 - $1 }
    }
}

/// One camera sample, as identity needs it: when, how many faces, and the owner-match score when exactly one face was
/// scored.
public struct FaceSample: Sendable, Equatable {
    public var atMs: Int64
    public var faces: Int
    public var score: Double?

    public init(atMs: Int64, faces: Int, score: Double?) {
        self.atMs = atMs
        self.faces = faces
        self.score = score
    }
}

/// The last half minute of camera samples, and the evidence built from them for one utterance.
public struct FaceTimeline: Sendable {
    public static let keepMs: Int64 = 30_000
    public private(set) var samples: [FaceSample] = []

    public init() {}

    public mutating func record(_ sample: FaceSample) {
        samples.append(sample)
        let cutoff = sample.atMs - Self.keepMs
        samples.removeAll { $0.atMs < cutoff }
    }

    public mutating func clear() { samples = [] }

    /// The latest score, when the latest sample had one face scored: what presence reports carry.
    public var latestScore: Double? { samples.last.flatMap { $0.faces == 1 ? $0.score : nil } }

    /// Evidence for an utterance spoken over `[startMs, endMs]` (agent-link.md §2):
    /// - `facesMin`/`facesMax` over the samples inside the utterance, or, when none fell inside, over the two that bracket it;
    /// - the face span is the longest run of consecutive one-face, scored samples that reaches into the utterance, grown
    ///   outwards from it; its score is the lowest score in that run, and its sample count the run's length.
    /// Nil when there is no sample at all near the utterance.
    public func evidence(startMs: Int64, endMs: Int64, voiceScore: Double, enrollmentVersion: String) -> UtteranceEvidence? {
        guard !samples.isEmpty else { return nil }
        let inside = samples.filter { $0.atMs >= startMs && $0.atMs <= endMs }
        let before = samples.last { $0.atMs < startMs }
        let after = samples.first { $0.atMs > endMs }
        let counted = inside.isEmpty ? [before, after].compactMap { $0 } : inside
        guard !counted.isEmpty else { return nil }
        let facesMin = counted.map(\.faces).min() ?? 0
        let facesMax = counted.map(\.faces).max() ?? 0
        let good: (FaceSample) -> Bool = { $0.faces == 1 && $0.score != nil }
        // Seed: a good sample inside the utterance, else the nearest good one just before it.
        var seed: Int?
        if let i = samples.firstIndex(where: { $0.atMs >= startMs && $0.atMs <= endMs && good($0) }) {
            seed = i
        } else if let i = samples.lastIndex(where: { $0.atMs < startMs }), good(samples[i]) {
            seed = i
        }
        guard let seed else {
            return UtteranceEvidence(facesMin: facesMin, facesMax: facesMax, faceSpanStartMs: startMs, faceSpanEndMs: startMs, faceScore: 0,
                                     voiceScore: voiceScore, faceSamples: 0, enrollmentVersion: enrollmentVersion)
        }
        var lo = seed, hi = seed
        while lo > 0, good(samples[lo - 1]) { lo -= 1 }
        while hi < samples.count - 1, good(samples[hi + 1]) { hi += 1 }
        let run = samples[lo...hi]
        let score = run.compactMap(\.score).min() ?? 0
        return UtteranceEvidence(facesMin: facesMin, facesMax: facesMax, faceSpanStartMs: run.first!.atMs, faceSpanEndMs: run.last!.atMs,
                                 faceScore: score, voiceScore: voiceScore, faceSamples: run.count, enrollmentVersion: enrollmentVersion)
    }
}

/// The last 20 seconds heard by the microphone, resampled to 16 kHz mono and stamped on the host clock, so the voice of
/// one utterance can be scored. Memory only; nothing is written.
public final class VoiceRing: @unchecked Sendable {
    public static let seconds = 20.0
    private let lock = NSLock()
    private var samples: [Float] = []
    /// Host time of the sample after the last one kept.
    private var endMs: Int64 = 0

    public init() {}

    /// Mono samples at `sampleRate`, the last of which was heard at `atMs`.
    public func append(_ input: [Float], sampleRate: Double, atMs: Int64) {
        guard !input.isEmpty, sampleRate > 0 else { return }
        let resampled = Self.resample(input, from: sampleRate)
        lock.withLock {
            samples.append(contentsOf: resampled)
            let limit = Int(Self.seconds * KaldiFbank.sampleRate)
            if samples.count > limit { samples.removeFirst(samples.count - limit) }
            endMs = atMs
        }
    }

    public func clear() { lock.withLock { samples = []; endMs = 0 } }

    /// The samples heard over `[startMs, endMs]`, as far as they are still kept.
    public func slice(startMs: Int64, endMs end: Int64) -> [Float] {
        lock.withLock {
            guard !samples.isEmpty, end > startMs else { return [] }
            let perMs = KaldiFbank.sampleRate / 1_000
            let firstMs = endMs - Int64(Double(samples.count) / perMs)
            let from = max(0, Int(Double(startMs - firstMs) * perMs))
            let to = min(samples.count, Int(Double(end - firstMs) * perMs))
            guard to > from else { return [] }
            return Array(samples[from..<to])
        }
    }

    /// Nobody can have spoken: even the loudest tenth of a second is under -60 dB. A microphone that is switched off, such
    /// as a MacBook's own with its lid shut, still delivers samples.
    public static func isSilent(_ samples: [Float]) -> Bool {
        let piece = Int(KaldiFbank.sampleRate / 10)
        return !stride(from: 0, to: samples.count, by: piece).contains { start in
            let part = samples[start..<min(start + piece, samples.count)]
            return part.reduce(0) { $0 + $1 * $1 } / Float(part.count) >= 1e-6
        }
    }

    /// Linear interpolation to 16 kHz.
    static func resample(_ input: [Float], from rate: Double) -> [Float] {
        if abs(rate - KaldiFbank.sampleRate) < 0.5 { return input }
        let ratio = rate / KaldiFbank.sampleRate
        let count = Int(Double(input.count) / ratio)
        guard count > 0 else { return [] }
        return (0..<count).map { i in
            let x = Double(i) * ratio
            let a = Int(x), b = min(a + 1, input.count - 1)
            let t = Float(x - Double(a))
            return input[a] * (1 - t) + input[b] * t
        }
    }
}

/// What turns a face crop or a stretch of speech into an embedding. The Core ML scorer is the real one; tests use fakes.
public protocol IdentityScoring: AnyObject, Sendable {
    var pins: IdentityModelPins { get }
    /// The fixed voice centering mean, when the models ship one.
    var voiceMean: [Float]? { get }
    /// An aligned 112x112 RGB crop, row-major, 3 bytes per pixel.
    func faceEmbedding(rgb: [UInt8]) throws -> [Float]
    /// 16 kHz mono speech, at least a second of it.
    func voiceEmbedding(samples: [Float]) throws -> [Float]
}

/// Why identity could not score, in words for Settings.
public struct IdentityError: Error, Sendable, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// Enrollment as Settings runs it (agent-link.md §7): about 10 seconds of face frames and three read sentences. It only
/// collects embeddings; the averaged, centred templates are what is posted, and nothing else is kept.
public struct EnrollmentSession: Sendable {
    public static let faceSeconds: Int64 = 10
    public static let minimumFaces = 8
    public static let sentences = [
        "Heron, this is my voice, and I am the one at this desk.",
        "Please remind me about the meeting with Dana at three.",
        "The quick brown fox jumps over the lazy dog by the river.",
    ]

    public private(set) var faces: [[Float]] = []
    public private(set) var voices: [[Float]] = []
    public let startedMs: Int64

    public init(startedMs: Int64) { self.startedMs = startedMs }

    public var facesDone: Bool { faces.count >= Self.minimumFaces }
    public var sentenceIndex: Int { voices.count }
    public var nextSentence: String? { voices.count < Self.sentences.count ? Self.sentences[voices.count] : nil }
    public var isComplete: Bool { facesDone && voices.count == Self.sentences.count }

    public mutating func addFace(_ embedding: [Float]) {
        guard embedding.count == IdentityModelID.faceDimension else { return }
        faces.append(embedding)
    }

    public mutating func addSentence(_ embedding: [Float]) {
        guard embedding.count == IdentityModelID.voiceDimension, voices.count < Self.sentences.count else { return }
        voices.append(embedding)
    }

    /// The templates to post: face, and voice after centering with `voiceMean`.
    public func templates(voiceMean: [Float]?) -> (face: [Float], voice: [Float])? {
        guard isComplete, let face = Embedding.average(faces),
              let voice = Embedding.average(voices.map { Embedding.centered($0, mean: voiceMean) }) else { return nil }
        return (face, voice)
    }
}
