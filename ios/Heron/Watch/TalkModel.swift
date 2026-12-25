import AVFoundation
import HeronGlance
import Observation
import WatchConnectivity
import WatchKit

/// Talking to an agent on the Watch, by turns: the owner speaks, the agent answers out loud. The Watch only records and plays.
/// The iPhone turns the sound into words and asks the computer.
@MainActor
@Observable
final class TalkModel {
    enum Phase: Equatable { case connecting, listening, hearing, thinking, speaking, over(String?) }

    private(set) var phase = Phase.connecting
    /// How loud the owner is, 0 to 1.
    private(set) var level = 0.0
    /// What was said last.
    private(set) var words = ""
    private(set) var isMine = false
    private(set) var needsYou = false
    /// The wrist is down. Nobody is listened to who doesn't look.
    var isPaused = false { didSet { if isPaused != oldValue { pause() } } }

    /// A talk nobody speaks in for this long hangs up.
    private static let quiet: TimeInterval = 60

    @ObservationIgnored private let id = UUID()
    @ObservationIgnored private let agent: String
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var gate = SpeechGate()
    @ObservationIgnored private var ears: Task<Void, Never>?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var voice: Task<Void, Never>?
    @ObservationIgnored private var queue: [(words: String, sound: Data)] = []
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var phrase = 0
    /// Nothing more is to be said about this phrase and those before it.
    @ObservationIgnored private var stopped = -1
    /// The whole answer has arrived.
    @ObservationIgnored private var isAnswered = false
    @ObservationIgnored private var cutIn = false
    @ObservationIgnored private var lastSound = Date.now

    init(agent: String) { self.agent = agent }

    private var isOver: Bool { if case .over = phase { true } else { false } }

    // MARK: The talk

    func begin() async {
        guard phase == .connecting, asking == nil else { return }
        guard await AVAudioApplication.requestRecordPermission() else { return end("Allow the microphone in the Settings app on your Watch, under Privacy.") }
        guard !isOver else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch { return end("The microphone could not be opened. Try again.") }
        asking = Task { [weak self] in await self?.follow() }
    }

    func hangUp() {
        tell(.hangUp)
        end(nil)
    }

    private func end(_ why: String?) {
        guard !isOver else { return }
        phase = .over(why)
        asking?.cancel()
        dropRecording()
        silence()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        WKInterfaceDevice.current().play(.stop)
    }

    /// Asks the iPhone for one thing after another.
    private func follow() async {
        do { _ = try await Self.send(TalkAsk(id, .begin(agent: agent))) } catch { return end(Self.away) }
        var last = 0, failures = 0
        while !Task.isCancelled {
            do {
                let tells = TalkWire.tells(try await Self.send(TalkAsk(id, .next(after: last))))
                failures = 0
                for tell in tells where tell.number > last {
                    guard !Task.isCancelled else { return }
                    last = tell.number
                    take(tell)
                }
            } catch {
                failures += 1
                // With the wrist down the iPhone can be out of reach for a while. It keeps the answer.
                if failures > 4, !isPaused { return end(Self.away) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private static let away = "Your iPhone is out of reach."

    private func tell(_ what: TalkAsk.What) {
        let ask = TalkAsk(id, what)
        Task { _ = try? await Self.send(ask) }
    }

    private nonisolated static func send(_ ask: TalkAsk) async throws -> Data {
        let data = TalkWire.pack(ask)
        return try await withCheckedThrowingContinuation { done in
            WCSession.default.sendMessageData(data, replyHandler: { done.resume(returning: $0) }, errorHandler: { done.resume(throwing: $0) })
        }
    }

    private func take(_ tell: TalkTell) {
        switch tell.what {
        case .heard(let text):
            if tell.phrase == phrase, !text.isEmpty { (words, isMine) = (text, true) }
        case .says(let text, let sound):
            guard tell.phrase == phrase, phrase > stopped else { return }
            queue.append((text, sound))
            if voice == nil { voice = Task { [weak self] in await self?.play() } }
        case .done:
            guard tell.phrase == phrase, phrase > stopped else { return }
            isAnswered = true
            if voice == nil { listen() }
        case .needsYou:
            needsYou = true
            WKInterfaceDevice.current().play(.notification)
        case .over(let why): end(why)
        }
    }

    // MARK: The button

    /// Send what was said so far, or stop the answer.
    func press() {
        switch phase {
        case .hearing: finishPhrase()
        case .thinking, .speaking:
            (stopped, cutIn) = (phrase, true)
            tell(.stop)
            silence()
            listen()
        case .connecting, .listening, .over: break
        }
    }

    // MARK: Listening

    private func listen() {
        guard !isOver else { return }
        phase = .listening
        lastSound = .now
        if !isPaused { record() }
    }

    private func pause() {
        if !isPaused { if phase == .listening { listen() } } else if phase == .listening || phase == .hearing {
            // What was not finished is not sent.
            dropRecording()
            phase = .listening
        }
    }

    private func record() {
        dropRecording()
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 16_000]
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
        guard let recorder = try? AVAudioRecorder(url: url, settings: settings) else { return hangUp(because: "The microphone could not be opened. Try again.") }
        recorder.isMeteringEnabled = true
        guard recorder.record() else { return hangUp(because: "The microphone could not be opened. Try again.") }
        self.recorder = recorder
        gate.again()
        ears = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                self.hear()
            }
        }
    }

    private func hangUp(because why: String) {
        tell(.hangUp)
        end(why)
    }

    private func hear() {
        guard let recorder else { return }
        // Something else took the microphone, such as a phone call.
        guard recorder.isRecording else { return hangUp(because: "Something else needed the microphone.") }
        recorder.updateMeters()
        let loud = recorder.averagePower(forChannel: 0)
        level = Double(max(0, min(1, (loud + 50) / 35)))
        switch gate.hear(loud, at: recorder.currentTime) {
        case .quiet: if phase == .hearing { phase = .listening }
        case .speaking:
            lastSound = .now
            phase = .hearing
            needsYou = false
        case .over: finishPhrase()
        case .stale:
            if -lastSound.timeIntervalSinceNow > Self.quiet { hangUp(because: "Nobody spoke for a while.") } else { record() }
        }
    }

    private func finishPhrase() {
        guard let recorder else { return }
        let seconds = recorder.currentTime
        recorder.stop()
        let sound = try? Data(contentsOf: recorder.url)
        dropRecording()
        guard let sound, !sound.isEmpty, sound.count <= TalkWire.mostSound else { return listen() }
        phrase += 1
        (phase, isAnswered) = (.thinking, false)
        WKInterfaceDevice.current().play(.click)
        let ask = TalkAsk(id, .said(phrase: phrase, sound: sound, seconds: seconds, cutIn: cutIn))
        cutIn = false
        Task { [weak self] in
            do { _ = try await Self.send(ask) } catch { self?.hangUp(because: Self.away) }
        }
    }

    /// Stops recording. The file never outlives the phrase.
    private func dropRecording() {
        ears?.cancel()
        recorder?.stop()
        recorder?.deleteRecording()
        (ears, recorder, level) = (nil, nil, 0)
    }

    // MARK: Speaking

    private func play() async {
        while !queue.isEmpty {
            let next = queue.removeFirst()
            phase = .speaking
            if !next.words.isEmpty { (words, isMine) = (next.words, false) }
            guard let player = try? AVAudioPlayer(data: next.sound), player.play() else {
                // No sound came with it, so there is time to read it.
                try? await Task.sleep(for: .seconds(1 + Double(next.words.count) / 15))
                if Task.isCancelled { return }
                continue
            }
            self.player = player
            while player.isPlaying {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
            }
        }
        voice = nil
        if isAnswered { listen() } else if !isOver { phase = .thinking }
    }

    private func silence() {
        voice?.cancel()
        player?.stop()
        (voice, player, queue) = (nil, nil, [])
    }
}
