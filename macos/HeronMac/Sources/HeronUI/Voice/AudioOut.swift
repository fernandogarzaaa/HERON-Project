import Foundation
import NaturalLanguage
import Observation
import QuartzCore
import HeronAvatar
import HeronCore

/// The speaker side of the app's one audio engine (agent-link.md §4). Everything Heron says goes through here,
/// whichever voice made it, so one echo canceller and one set of playback spans cover all of it.
public protocol PlaybackEngine: AnyObject, Sendable {
    /// Gets the engine and its player ready. Throws when there is nothing to play on.
    func start() throws
    /// Queues mono samples at 24 kHz. `finished` is called once, with true when they have played and false when
    /// `stop()` dropped them first.
    func schedule(_ samples: [Float], finished: @escaping @Sendable (Bool) -> Void)
    /// Stops now: queued audio is dropped and every unfinished `schedule` is answered false.
    func stop()
    /// Nothing more to say for now. The engine may let go of the speaker.
    func idle()
    /// Seconds from playing a sound to hearing it. Wireless headphones take a noticeable moment.
    var delay: TimeInterval { get }
}

public extension PlaybackEngine {
    var delay: TimeInterval { 0 }
}

/// One sentence as sound, and what a mouth does while it is said.
struct SpokenAudio: Sendable {
    let samples: [Float]
    let motion: SpeechMotion

    /// Worked out away from the main thread, before the sentence plays.
    static func make(_ samples: [Float]) async -> SpokenAudio {
        await Task.detached(priority: .userInitiated) { SpokenAudio(samples: samples, motion: SpeechMotion(samples: samples, rate: 24_000)) }.value
    }
}

/// The Mac's own voice, rendered to samples instead of played, so it goes through the same engine as Kokoro's.
public protocol SystemVoiceRendering: Sendable {
    /// One sentence as mono 24 kHz samples. Nothing is played here.
    func render(_ text: String) async throws -> [Float]
}

/// A stretch of host time in which Heron's own voice was audible.
public struct PlaybackSpan: Sendable, Equatable {
    public var startMs: Int64
    public var endMs: Int64

    public init(startMs: Int64, endMs: Int64) {
        self.startMs = startMs
        self.endMs = endMs
    }
}

/// What a spoken turn reports about Heron's own voice: whether it overlapped the phrase, and when it last went quiet.
@MainActor
public protocol PlaybackTiming: AnyObject {
    var lastPlaybackEndMs: Int64? { get }
    /// True when playback overlapped `[startMs - 500, endMs]`, or is going on now.
    func heronSpeaking(from startMs: Int64, to endMs: Int64) -> Bool
}

/// Heron's voice in the Mac app. It asks the core for speech (`GET /api/voice/speak`), plays the PCM it gets, and
/// when the core can't speak (no model, an Intel Mac, a request that failed) renders the Mac's voice and plays that
/// through the same engine, with the reason in `fallbackReason`. After each sentence it reports what it said
/// (`POST /api/voice/played`), so the core can drop Heron's own voice heard back through the microphone.
///
/// The text is spoken a sentence at a time: one request per sentence, the next one made while the last plays. That
/// is what gives each sentence its own span and its own report, which a single byte stream could not.
@MainActor
@Observable
public final class AudioOut: PlaybackTiming, AvatarVoice {
    /// How long after Heron falls silent its voice can still be heard back, in milliseconds (the room, the echo).
    public static let echoMarginMs: Int64 = 500
    /// A reply longer than this is read to the end of the sentence it reaches. The rest stays on screen.
    public static let maxSpokenCharacters = 3_000

    public private(set) var isSpeaking = false
    /// Why the Mac's voice speaks instead of the agent's, in the core's words. Nil while the agent's voice does.
    public private(set) var fallbackReason: String?
    /// When Heron last went quiet, on the host clock. Nil before it has said anything.
    public private(set) var lastPlaybackEndMs: Int64?
    public private(set) var spans: [PlaybackSpan] = []
    /// How often speech was stopped. A reply that is still being written uses it to stay silent after a stop.
    public private(set) var stopCount = 0
    /// An agent's voice began (true) or ended.
    @ObservationIgnored public var onVoice: (@MainActor (_ agent: String, _ isSpeaking: Bool) -> Void)?
    /// The sentence being said now. nil while Heron is silent.
    public private(set) var saying: String?
    /// The last few sentences that were begun, the one being said included: what may be heard back through the microphone.
    @ObservationIgnored public private(set) var recentlySaid: [String] = []
    /// The sentence being heard, for the avatar's mouth, and when its sound began.
    @ObservationIgnored private var heard: (motion: SpeechMotion, from: CFTimeInterval)?
    @ObservationIgnored private var speaker: String? {
        didSet {
            guard speaker != oldValue else { return }
            if let oldValue { onVoice?(oldValue, false) }
            if let speaker { onVoice?(speaker, true) }
        }
    }

    /// "Using the Mac's voice: <reason>", the line Settings › Voice shows under the picker.
    public var voiceLine: String? { fallbackReason.map { "Using the Mac's voice: \($0)" } }

    @ObservationIgnored private let client: any CoreClientProtocol
    @ObservationIgnored private let engine: any PlaybackEngine
    @ObservationIgnored private let system: any SystemVoiceRendering
    @ObservationIgnored private let clock: @Sendable () -> Int64
    /// Bumped by `stop()`: work that started before it ends at its next step.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var queued = 0
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var renders: [UUID: Task<SpokenAudio?, Never>] = [:]
    /// Host time the current stretch of speech began. Nil while Heron is silent.
    @ObservationIgnored private var activeSince: Int64?

    public init(client: any CoreClientProtocol, engine: any PlaybackEngine, system: any SystemVoiceRendering,
                clock: @escaping @Sendable () -> Int64 = { HostClock.nowMs() }) {
        self.client = client
        self.engine = engine
        self.system = system
        self.clock = clock
    }

    /// The sentence a voice preview speaks.
    public static func sampleLine(for name: String) -> String { "Hi, I'm \(name)." }

    /// Speaks the sample line in `agent`'s saved voice (nil is Heron's own), or in `voice` before it is chosen. Returns when
    /// it has been said. Trying the next voice ends the last one.
    public func preview(agentName name: String, agent: String? = nil, voice: AgentVoice? = nil) async {
        if voice != nil, isSpeaking { stop() }
        await enqueue(Self.sampleLine(for: name), agent: agent, voice: voice)?.value
    }

    // MARK: Speaking

    /// Speaks `text` and returns when it has been said, or was stopped. Text that arrives while Heron is already
    /// speaking waits its turn.
    public func speak(_ text: String, agent: String? = nil) async {
        await enqueue(text, agent: agent)?.value
    }

    /// Starts speaking `text` after whatever is being said, and returns at once.
    /// With `ahead` the first sentence is made while earlier speech still plays, so a reply that comes in pieces has no gaps.
    @discardableResult
    public func enqueue(_ text: String, agent: String? = nil, voice: AgentVoice? = nil, ahead: Bool = false) -> Task<Void, Never>? {
        let sentences = SentenceSplitter.split(SpokenText.plain(text), limit: Self.maxSpokenCharacters)
        guard !sentences.isEmpty else { return nil }
        let gen = generation
        let previous = tail
        let first = ahead && queued < 3 ? startRender(sentences[0], agent: agent, voice: voice) : nil
        let id = UUID()
        queued += 1
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if self.generation == gen, !Task.isCancelled {
                await self.play(sentences, first: first, agent: agent, voice: voice, generation: gen)
            }
            self.finished(id: id, generation: gen)
        }
        tail = task
        running[id] = task
        return task
    }

    /// A stop command, a Talk press, or anything else that makes Heron stop now: playback halts, the connection to
    /// the core closes, and what was queued is dropped.
    public func stop() {
        let wasActive = isSpeaking || queued > 0
        generation += 1
        stopCount += 1
        queued = 0
        tail = nil
        for task in running.values { task.cancel() }
        running.removeAll()
        for task in renders.values { task.cancel() }
        renders.removeAll()
        isSpeaking = false
        saying = nil
        heard = nil
        speaker = nil
        activeSince = nil
        guard wasActive else { return }
        engine.stop()
        // The stopped work ends under an old generation, so `finished` never idles the engine: it is let go here.
        engine.idle()
    }

    public func heronSpeaking(from startMs: Int64, to endMs: Int64) -> Bool {
        if let since = activeSince, endMs >= since { return true }
        let from = startMs - Self.echoMarginMs
        return spans.contains { $0.endMs >= from && $0.startMs <= endMs }
    }

    public func mouth(at time: CFTimeInterval) -> AvatarMouth? { heard.map { $0.motion.mouth(at: time - $0.from) } }

    // MARK: One item

    private func finished(id: UUID, generation gen: Int) {
        running[id] = nil
        guard gen == generation else { return }
        queued = max(0, queued - 1)
        guard queued == 0 else { return }
        isSpeaking = false
        saying = nil
        speaker = nil
        activeSince = nil
        engine.idle()
    }

    private func play(_ sentences: [String], first: Task<SpokenAudio?, Never>?, agent: String?, voice: AgentVoice?, generation gen: Int) async {
        do { try engine.start() } catch { return }
        isSpeaking = true
        speaker = agent ?? NamedAgent.defaultID
        if activeSince == nil { activeSince = clock() }
        var lastReport: Task<Void, Never>?
        var upcoming: Task<SpokenAudio?, Never>? = first ?? startRender(sentences[0], agent: agent, voice: voice)
        for index in sentences.indices {
            guard let current = upcoming else { break }
            upcoming = index + 1 < sentences.count ? startRender(sentences[index + 1], agent: agent, voice: voice) : nil
            let rendered = await current.value
            guard gen == generation, !Task.isCancelled else {
                upcoming?.cancel()
                break
            }
            guard let spoken = rendered, !spoken.samples.isEmpty else { continue }
            saying = sentences[index]
            recentlySaid = recentlySaid.suffix(2) + [sentences[index]]
            let start = clock()
            heard = (spoken.motion, CACurrentMediaTime() + engine.delay)
            let completed = await playBuffer(spoken.samples)
            if gen == generation { heard = nil }
            let end = max(clock(), start)
            record(PlaybackSpan(startMs: start, endMs: end))
            lastReport = report(sentences[index], start: start, end: end, after: lastReport)
            if !completed {
                upcoming?.cancel()
                break
            }
        }
        await lastReport?.value
    }

    private func playBuffer(_ samples: [Float]) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            engine.schedule(samples) { continuation.resume(returning: $0) }
        }
    }

    private func record(_ span: PlaybackSpan) {
        spans.append(span)
        if spans.count > 32 { spans.removeFirst(spans.count - 32) }
        lastPlaybackEndMs = span.endMs
    }

    /// What was said, to the core, in the order it was said. A sentence that was cut off is reported too: the
    /// microphone heard it.
    private func report(_ text: String, start: Int64, end: Int64, after previous: Task<Void, Never>?) -> Task<Void, Never> {
        Task { [client] in
            await previous?.value
            _ = try? await client.reportPlayed(text: text, startMs: start, endMs: end)
        }
    }

    // MARK: Rendering

    private func startRender(_ text: String, agent: String?, voice: AgentVoice?) -> Task<SpokenAudio?, Never> {
        let id = UUID()
        let task = Task { [weak self] () -> SpokenAudio? in
            guard let self else { return nil }
            let samples = await self.render(text, agent: agent, voice: voice)
            let spoken: SpokenAudio? = if let samples { await SpokenAudio.make(samples) } else { nil }
            self.renders[id] = nil
            return spoken
        }
        renders[id] = task
        return task
    }

    /// One sentence as samples: the core's voice, or the Mac's with the reason.
    private func render(_ text: String, agent: String?, voice: AgentVoice?) async -> [Float]? {
        do {
            let stream = try await client.speak(text: text, agent: agent, voice: voice)
            var decoder = PCMDecoder()
            var samples: [Float] = []
            for try await chunk in stream { samples.append(contentsOf: decoder.decode(chunk)) }
            if Task.isCancelled { return nil }
            fallbackReason = nil
            return samples
        } catch let unavailable as SpeechUnavailable {
            return await renderWithSystemVoice(text, reason: unavailable.reason)
        } catch is CancellationError {
            return nil
        } catch {
            if Task.isCancelled { return nil }
            return await renderWithSystemVoice(text, reason: "Heron's voice didn't answer (\(describe(error)))")
        }
    }

    private func renderWithSystemVoice(_ text: String, reason: String) async -> [Float]? {
        fallbackReason = reason
        guard let samples = try? await system.render(text), !Task.isCancelled else { return nil }
        return samples
    }
}

/// The core's PCM: signed 16-bit little-endian, mono, 24 kHz. The network cuts the stream anywhere, so an odd byte
/// at the end of one read is kept for the next.
public struct PCMDecoder: Sendable {
    private var carry: UInt8?

    public init() {}

    public mutating func decode(_ data: Data) -> [Float] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(data.count + 1)
        if let held = carry {
            bytes.append(held)
            carry = nil
        }
        bytes.append(contentsOf: data)
        if bytes.count % 2 == 1 { carry = bytes.removeLast() }
        var samples: [Float] = []
        samples.reserveCapacity(bytes.count / 2)
        var index = 0
        while index + 1 < bytes.count {
            let raw = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
            samples.append(Float(Int16(bitPattern: raw)) / 32_768)
            index += 2
        }
        return samples
    }
}

/// Text as it is said: the reply's markdown marks are not read out.
public enum SpokenText {
    public static func plain(_ text: String) -> String {
        var result = text
        // Code and tables are for the eye. They are on screen.
        result = result.replacingOccurrences(of: #"(?s)```.*?(```|\z)"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?m)^\s*\|.*$"#, with: "", options: .regularExpression)
        // [words](address) is read as "words".
        result = result.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?m)^\s{0,3}#{1,6}\s+"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?m)^\s*([-*•]|\d+[.)])\s+"#, with: "", options: .regularExpression)
        // Of a bare address only the site is said.
        result = result.replacingOccurrences(of: #"https?://(?:www\.)?([^\s/)>\]]+)[^\s)>\]]*"#, with: "$1", options: .regularExpression)
        for mark in ["**", "__", "`", "*"] { result = result.replacingOccurrences(of: mark, with: "") }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Text cut into sentences, each short enough for one `/voice/speak` request. The core takes 2,000 characters as Rust
/// counts them, which is Unicode scalars, so pieces are measured in scalars and cut between characters.
public enum SentenceSplitter {
    public static let maxSentenceScalars = 1_500

    /// The sentences of `text`, in order, up to the end of the one that reaches `limit` characters in all.
    public static func split(_ text: String, limit: Int = .max) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = trimmed
        var sentences: [String] = []
        var total = 0
        tokenizer.enumerateTokens(in: trimmed.startIndex..<trimmed.endIndex) { range, _ in
            let sentence = trimmed[range].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sentence.isEmpty else { return true }
            for piece in clip(sentence) {
                sentences.append(piece)
                total += piece.count
            }
            return total < limit
        }
        return sentences.isEmpty ? clip(trimmed) : sentences
    }

    /// A sentence over the cap is cut between words.
    static func clip(_ sentence: String) -> [String] {
        guard sentence.unicodeScalars.count > maxSentenceScalars else { return [sentence] }
        var pieces: [String] = []
        var current = ""
        var size = 0
        for word in sentence.split(separator: " ", omittingEmptySubsequences: true) {
            var chunks = cut(word)
            let last = chunks.removeLast()
            if !chunks.isEmpty, size > 0 {
                pieces.append(current)
                current = ""
                size = 0
            }
            pieces.append(contentsOf: chunks)
            let lastSize = last.unicodeScalars.count
            if size > 0, size + 1 + lastSize > maxSentenceScalars {
                pieces.append(current)
                current = ""
                size = 0
            }
            current += size == 0 ? last : " " + last
            size += (size == 0 ? 0 : 1) + lastSize
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// A word over the cap (a pasted address) is cut between characters. Never empty.
    private static func cut(_ word: Substring) -> [String] {
        guard word.unicodeScalars.count > maxSentenceScalars else { return [String(word)] }
        var chunks: [String] = []
        var chunk = ""
        var size = 0
        for character in word {
            for part in parts(of: character) {
                let count = part.unicodeScalars.count
                if size + count > maxSentenceScalars {
                    chunks.append(chunk)
                    chunk = ""
                    size = 0
                }
                chunk += part
                size += count
            }
        }
        if !chunk.isEmpty { chunks.append(chunk) }
        return chunks
    }

    /// A character, or for one longer than the cap (a run of combining marks), its scalars in runs that fit.
    private static func parts(of character: Character) -> [String] {
        let scalars = Array(character.unicodeScalars)
        guard scalars.count > maxSentenceScalars else { return [String(character)] }
        return stride(from: 0, to: scalars.count, by: maxSentenceScalars).map { start in
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[start..<min(start + maxSentenceScalars, scalars.count)])
            return String(view)
        }
    }
}
