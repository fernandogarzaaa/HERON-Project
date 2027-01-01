import AVFoundation
import Foundation
import Speech
import HeronPractice
#if canImport(HeronCore)
import HeronCore
#endif

/// Hears Talk and calls: phrase after phrase from one open microphone. The recognizer would wait until the audio ends, so each phrase
/// is cut off as soon as the speaker pauses (`PhraseEnd`) and the next recognition takes over from there. Audio lives only in
/// the recognition request: nothing is written, and it is recognized on this device.
/// The iPhone app is built from this file too.
final class CallEars: @unchecked Sendable {
    private static let tickSeconds = 0.1
    /// A recognition that fails sooner than this never worked. After a few in a row the call says so instead of trying on.
    private static let quickFailureMs: Int64 = 1_000
    private static let maxQuickFailures = 5
    private static let retrySeconds = 0.3

    private let recognizer: SFSpeechRecognizer
    private let practice: PracticeListening?
    private var marks: [SpeechMark] = []
    private let onWords: @Sendable (String) -> Void
    private let onUtterance: @Sendable (HeardPhrase) -> Void
    private let onProblem: @Sendable (String) -> Void

    /// Guards what the audio thread reads: the request being fed, when its audio began, and the mute.
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var audioStart = AudioStart()
    private var muted = false
    private var loudness: Float = 0

    /// How loud the last moment was, 0 to 1. The avatar on a call listens to it.
    var level: Float { lock.withLock { muted ? 0 : loudness } }

    /// Everything below is touched only on this queue.
    private let queue = DispatchQueue(label: "app.heron.call.ears")
    private var task: SFSpeechRecognitionTask?
    private var timer: DispatchSourceTimer?
    /// Bumped for each recognition, so what an old one still says is ignored.
    private var turn = 0
    private var phrase = PhraseEnd()
    private var firstWordAt: TimeInterval?
    private var begunAtMs: Int64 = 0
    private var quickFailures = 0
    private var isOpen = false

    init(recognizer: SFSpeechRecognizer, practice: PracticeListening? = nil, onWords: @escaping @Sendable (String) -> Void,
         onUtterance: @escaping @Sendable (HeardPhrase) -> Void, onProblem: @escaping @Sendable (String) -> Void) {
        self.recognizer = recognizer
        self.practice = practice
        self.onWords = onWords
        self.onUtterance = onUtterance
        self.onProblem = onProblem
    }

    func open() {
        queue.sync {
            isOpen = true
            listen()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.tickSeconds, repeating: Self.tickSeconds)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        }
    }

    func close() {
        queue.sync {
            isOpen = false
            timer?.cancel()
            timer = nil
            letGo()
        }
    }

    /// From the audio thread.
    func hear(_ buffer: AVAudioPCMBuffer) {
        let feed = lock.withLock { muted ? nil : request.map { ($0, audioStart) } }
        guard let (request, start) = feed, let buffer = OneChannel.of(buffer) else { return }
        start.mark(buffer)
        measure(buffer)
        request.append(buffer)
    }

    private func measure(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += channel[i] * channel[i] }
        let decibels = 10 * log10(sum / Float(buffer.frameLength) + 1e-9)
        // From a quiet room to a voice close by.
        let now = max(0, min(1, (decibels + 50) / 35))
        lock.withLock { loudness = now }
    }

    /// Muting drops the phrase under way: what the owner did not finish is not sent.
    func setMuted(_ on: Bool) {
        lock.withLock { muted = on }
        queue.async { [self] in
            guard isOpen else { return }
            letGo()
            onWords("")
            listen()
        }
    }

    // MARK: On the queue

    private func listen() {
        turn += 1
        let current = turn
        phrase.reset()
        marks = []
        firstWordAt = nil
        begunAtMs = HostClock.nowMs()
        let next = SFSpeechAudioBufferRecognitionRequest()
        next.requiresOnDeviceRecognition = true
        next.shouldReportPartialResults = true
        next.addsPunctuation = true
        next.taskHint = .dictation
        if let practice { next.contextualStrings = practice.terms }
        let clock = AudioStart()
        let report = practice?.reportPace == true
        lock.withLock {
            request = next
            audioStart = clock
        }
        task = recognizer.recognitionTask(with: next) { [weak self] result, error in
            let words = result?.bestTranscription.formattedString
            let first = result?.bestTranscription.segments.first.flatMap { $0.duration > 0 ? $0.timestamp : nil }
            let marks: [SpeechMark]
            if report, let segments = result?.bestTranscription.segments, segments.count <= 6_000 {
                marks = segments.compactMap { segment in
                    guard segment.duration.isFinite, segment.duration > 0, segment.duration < 600,
                          let start = clock.hostMs(after: segment.timestamp) else { return nil }
                    return SpeechMark(words: segment.substring, start: start, duration: Int64((segment.duration * 1_000).rounded()))
                }
            } else {
                marks = []
            }
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            self?.queue.async { self?.heard(words, firstWordAt: first, marks: marks, isFinal: isFinal, failed: failed, turn: current) }
        }
    }

    private func letGo() {
        turn += 1
        let old = lock.withLock { () -> SFSpeechAudioBufferRecognitionRequest? in
            defer { request = nil }
            return request
        }
        old?.endAudio()
        task?.cancel()
        task = nil
    }

    private func heard(_ words: String?, firstWordAt first: TimeInterval?, marks: [SpeechMark], isFinal: Bool, failed: Bool, turn heardIn: Int) {
        guard isOpen, heardIn == turn else { return }
        if let words, !words.isEmpty {
            quickFailures = 0
            if let first { firstWordAt = first }
            self.marks = marks
            if words != phrase.words {
                phrase.heard(words, atMs: HostClock.nowMs())
                onWords(words)
            }
        }
        guard isFinal || failed else { return }
        // The recognizer ends by itself too, such as after a long silence.
        if !phrase.words.isEmpty { return finishPhrase() }
        let quick = HostClock.nowMs() - begunAtMs < Self.quickFailureMs
        quickFailures = failed && quick ? quickFailures + 1 : 0
        letGo()
        guard quickFailures < Self.maxQuickFailures else {
            onProblem("Speech recognition stopped working. End the call and try again.")
            return
        }
        let waiting = turn
        queue.asyncAfter(deadline: .now() + (quick ? Self.retrySeconds : 0)) { [weak self] in
            guard let self, self.isOpen, self.turn == waiting else { return }
            self.listen()
        }
    }

    private func tick() {
        if isOpen, phrase.isOver(atMs: HostClock.nowMs()) { finishPhrase() }
    }

    private func finishPhrase() {
        let start = lock.withLock { audioStart }
        let done = HeardPhrase(words: phrase.words, startMs: start.hostMs(after: firstWordAt), marks: marks)
        letGo()
        listen()
        onUtterance(done)
    }
}

/// The microphone's sound as one channel. With the echo canceller on, macOS delivers the voice on as many channels as the
/// microphone and the speakers have together, 8 on a MacBook Pro. Speech recognition and `AVAudioConverter` turn more than
/// two channels into silence, without an error, so the first channel is taken out before either gets the sound.
enum OneChannel {
    /// The buffer itself when it has one channel already, and nil when its sound can't be read.
    static func of(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.format.channelCount > 1 else { return buffer }
        guard let from = buffer.floatChannelData?[0],
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let one = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(buffer.frameLength, 1)), let to = one.floatChannelData?[0] else { return nil }
        // Interleaved channels lie one after the other, `stride` apart.
        let step = buffer.stride
        for i in 0..<Int(buffer.frameLength) { to[i] = from[i * step] }
        one.frameLength = buffer.frameLength
        return one
    }
}

/// A finished phrase, and when it began on the host clock if the recognizer said.
public struct HeardPhrase: Sendable, Equatable {
    public var words: String
    public var startMs: Int64?

    public let marks: [SpeechMark]

    public init(words: String, startMs: Int64? = nil, marks: [SpeechMark] = []) {
        self.marks = marks
        self.words = words
        self.startMs = startMs
    }
}

/// When the recognizer's audio began on the host clock. Segment timestamps count from the request's first buffer.
final class AudioStart: @unchecked Sendable {
    private let lock = NSLock()
    private var startMs: Int64?

    /// The first buffer arrives once it has been recorded, so its length is taken off.
    func mark(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard startMs == nil else { return }
            let lengthMs = Int64(Double(buffer.frameLength) / max(buffer.format.sampleRate, 1) * 1_000)
            startMs = HostClock.nowMs() - lengthMs
        }
    }

    func hostMs(after offset: TimeInterval?) -> Int64? {
        guard let offset, offset.isFinite, offset >= 0, offset <= 86_400 else { return nil }
        return lock.withLock { startMs.map { $0 + Int64(offset * 1_000) } }
    }
}
