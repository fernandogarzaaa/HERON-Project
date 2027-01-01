#if os(iOS)
import Foundation
import HeronGlance
import Speech
import UIKit

/// The iPhone's part when the owner talks to an agent on their Watch. The Watch records a phrase; this phone turns it into words,
/// sends the words to the computer as a call does, and gives the Watch the voice that answers. The app may be out of sight, and the
/// phone in a pocket. Nothing said here approves anything.
@MainActor
final class WatchTalk {
    /// Without a word from the Watch for this long, its owner has gone.
    private static let silence: TimeInterval = 45
    /// How long a question from the Watch waits for something to say.
    private static let hold = Duration.seconds(5)

    private struct Off: LocalizedError { var errorDescription: String? }

    private let model: PhoneModel
    /// A call goes on here. There is one conversation at a time.
    private let isOnCall: () -> Bool
    private let onChange: (Bool) -> Void
    private let recognize: (URL) async throws -> String

    private(set) var talk: UUID? { didSet { if (talk == nil) != (oldValue == nil) { onChange(talk != nil) } } }
    private var computer: String?
    private var origin: (any HeronLink)?
    private var sameComputer: Bool {
        guard let origin else { return false }
        return computer == model.chosen && model.isCurrent(origin)
    }

    private func continueHere() -> Bool {
        guard sameComputer else {
            end("Another computer was chosen on your iPhone.")
            return false
        }
        return true
    }

    private var agent = "heron"
    private var session: String?
    private var phrase = 0
    private var tells: [TalkTell] = []
    private var number = 0
    private var waiting: (after: Int, reply: (Data) -> Void)?
    private var letGo: Task<Void, Never>?
    private var asking: Task<Void, Never>?
    private var isAsking = false
    /// The app shows a question of an agent.
    private var wasAsking = false
    /// What is being made into sound, one after another.
    private var voice: Task<Void, Never>?
    private var reply = ReplyStream()
    private var heardAt = Date.distantPast
    private var watch: Task<Void, Never>?
    private var time = UIBackgroundTaskIdentifier.invalid

    init(_ model: PhoneModel, isOnCall: @escaping () -> Bool, onChange: @escaping (Bool) -> Void, recognize: @escaping (URL) async throws -> String = WatchTalk.recognized) {
        (self.model, self.isOnCall, self.onChange, self.recognize) = (model, isOnCall, onChange, recognize)
    }

    // MARK: From the Watch

    func hear(_ data: Data, reply: @escaping (Data) -> Void) {
        guard let ask = TalkWire.ask(data) else { return reply(Data()) }
        if case .begin(let agent) = ask.what { begin(ask.talk, agent) }
        guard ask.talk == talk else {
            // An old talk, or one this app was closed on.
            if case .next(let after) = ask.what { return reply(TalkWire.pack([TalkTell(number: after + 1, phrase: 0, what: .over(nil))])) }
            return reply(Data())
        }
        heardAt = .now
        stayAwake()
        switch ask.what {
        case .next(let after): return next(after, reply)
        case .said(let phrase, let sound, let seconds, let cutIn): said(phrase, sound, seconds, cutIn)
        case .stop: stop()
        case .hangUp: close()
        case .begin: break
        }
        reply(Data())
    }

    /// The Watch has everything up to `after`.
    private func next(_ after: Int, _ reply: @escaping (Data) -> Void) {
        if isOnCall() { end("You are on a call on your iPhone.") }
        answerNow()
        tells.removeAll { $0.number <= after }
        // An agent may ask for something of the phone, which only the open app can show.
        if origin != nil { _ = continueHere() }
        let asks = sameComputer && model.reach.question != nil
        if asks, !wasAsking {
            say("I need to ask you something. Open \(AppName.text) on your iPhone to answer.")
            tell(.needsYou)
        }
        wasAsking = asks
        waiting = (after, reply)
        guard tells.isEmpty else { return answerNow() }
        letGo = Task { [weak self] in
            try? await Task.sleep(for: Self.hold)
            if !Task.isCancelled { self?.answerNow() }
        }
    }

    private func answerNow() {
        letGo?.cancel()
        guard let waiting else { return }
        self.waiting = nil
        let given = TalkWire.fitting(tells)
        waiting.reply(TalkWire.pack(given))
        // It heard that the talk is over, so nothing is left to do.
        if case .over = given.last?.what { close() }
    }

    private func tell(_ what: TalkTell.What, about phrase: Int? = nil) {
        number += 1
        tells.append(TalkTell(number: number, phrase: phrase ?? self.phrase, what: what))
        answerNow()
    }

    // MARK: The talk

    private func begin(_ talk: UUID, _ agent: String) {
        close()
        (self.agent, session, phrase, number, tells, computer) = (agent, nil, 0, 0, [], model.chosen)
        origin = model.line
        self.talk = talk
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                if -self.heardAt.timeIntervalSinceNow > Self.silence { return self.close() }
            }
        }
        asking = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.reach()
                guard self.talk == talk, !Task.isCancelled, self.continueHere() else { return }
                self.say("Hi, it's \(self.model.name(of: agent)). I'm listening.")
                self.sayDone()
            } catch {
                if self.talk == talk, !Task.isCancelled { self.tell(.over(PhoneModel.describe(error))) }
            }
        }
    }

    /// Everything a talk needs. The Watch can't ask for any of it.
    private func reach() async throws {
        if isOnCall() { throw Off(errorDescription: "You are on a call on your iPhone.") }
        guard model.chosen != nil, !model.isDemo else { throw Off(errorDescription: "Pair your computer in \(AppName.text) on your iPhone first.") }
        model.resume()
        // It may have been out of reach before, and connecting takes a moment.
        for _ in 0..<60 {
            if case .notPaired = model.status { break }
            if model.status == .awake { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        switch model.status {
        case .awake: break
        case .connecting: throw Off(errorDescription: "Your computer doesn't answer. Is it awake?")
        case .away(let why), .notPaired(let why): throw Off(errorDescription: why)
        }
        guard model.mayTalk() else { throw Off(errorDescription: "Open \(AppName.text) on your iPhone. It asks which AI may read what you say.") }
    }

    /// It is over, here and on the Watch.
    func end(_ why: String?) {
        guard talk != nil else { return }
        if case .over = tells.last?.what { return }
        asking?.cancel()
        hush()
        tell(.over(why))
    }

    /// Work the agent was asked to do goes on in its conversation.
    private func close() {
        guard talk != nil else { return }
        for task in [asking, voice, watch, letGo] { task?.cancel() }
        (asking, voice, watch, isAsking, tells) = (nil, nil, nil, false, [])
        waiting?.reply(Data())
        waiting = nil
        origin = nil
        talk = nil
        rest()
    }

    private func said(_ phrase: Int, _ sound: Data, _ seconds: Double, _ cutIn: Bool) {
        self.phrase = phrase
        isAsking = false
        hush()
        if isOnCall() { return end("You are on a call on your iPhone.") }
        // The words were meant for an agent at the other computer.
        guard continueHere() else { return }
        let end = HostClock.nowMs()
        asking?.cancel()
        asking = Task { [weak self] in
            guard let self else { return }
            do {
                let words = try await self.words(in: sound)
                guard !Task.isCancelled, self.continueHere() else { return }
                self.tell(.heard(words))
                if self.takes(words) { return }
                try await self.ask(Said(text: words, agent: self.agent, session: self.session, start: end - Int64(max(0, min(60, seconds)) * 1000), end: end, interrupted: cutIn))
            } catch {
                guard !Task.isCancelled, self.continueHere() else { return }
                self.isAsking = false
                self.say(PhoneModel.describe(error))
            }
            if !Task.isCancelled { self.sayDone() }
        }
    }

    /// Words that are for the talk itself, as on a call. True when they go no further.
    private func takes(_ words: String) -> Bool {
        if CallWords.tokens(words).isEmpty {
            tell(.done)
            return true
        }
        if CallWords.hangsUp(words, agent: model.name(of: agent)) {
            tell(.over(nil))
            return true
        }
        guard CallWords.isAssent(words), !model.needs(of: agent).isEmpty else { return false }
        say("That needs your yes on your iPhone.")
        tell(.needsYou)
        sayDone()
        return true
    }

    /// The sound is kept only as long as it takes to turn it into words.
    private func words(in sound: Data) async throws -> String {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try sound.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
        return try await recognize(url)
    }

    private func ask(_ said: Said) async throws {
        guard continueHere(), let line = origin else { return }
        guard model.mayTalk() else { throw Off(errorDescription: "Open \(AppName.text) on your iPhone first.") }
        (reply, isAsking) = (ReplyStream(), true)
        for try await event in try await line.say(said) {
            guard !Task.isCancelled, continueHere() else { return }
            follow(event)
        }
        guard !Task.isCancelled, continueHere() else { return }
        isAsking = false
        if let ready = reply.next(flush: true) { say(ready) }
    }

    private func follow(_ event: HeronEvent) {
        switch event.type {
        case "verdict":
            session = event.sessionId ?? session
            if let id = event.agentId { agent = id }
        case "text":
            reply.add(event.text ?? "")
            if let ready = reply.next() { say(ready) }
        case "done": if !reply.hasText { reply.add(event.text ?? "") }
        case "tool_start": if let ready = reply.next(flush: true) { say(ready) }
        case "approval":
            if let ready = reply.next(flush: true) { say(ready) }
            say("I need your OK for that. Open \(AppName.text) on your iPhone.")
            tell(.needsYou)
        case "error": say(event.message ?? "I could not finish this answer.")
        default: break
        }
    }

    /// The owner tapped Stop.
    private func stop() {
        hush()
        asking?.cancel()
        asking = nil
        guard isAsking else { return }
        isAsking = false
        if sameComputer, let session, let line = origin { Task { try? await line.stop(session) } }
    }

    // MARK: Speaking

    private func hush() {
        voice?.cancel()
        voice = nil
        tells.removeAll { if case .says = $0.what { true } else { $0.what == .done } }
    }

    /// Says it after whatever is being said, in the agent's voice at the computer, or else in this phone's.
    private func say(_ text: String) {
        guard sameComputer, let line = origin else { return }
        let agent = agent, phrase = phrase, sentences = SentenceSplitter.split(SpokenText.plain(text))
        lineUp { [weak self] in
            for sentence in sentences {
                guard !Task.isCancelled, self?.continueHere() == true else { return }
                var samples = (try? await line.speak(sentence, agent: agent)).flatMap { $0 }.map(Spoken.samples)
                if samples?.isEmpty ?? true, !Task.isCancelled { samples = try? await PhoneVoice.render(sentence) }
                let parts = await WatchSound.pack(samples ?? [])
                guard !Task.isCancelled, let self, self.continueHere() else { return }
                // Without any sound it can still be read.
                if parts.isEmpty { self.tell(.says(sentence, sound: Data()), about: phrase) }
                for (i, part) in parts.enumerated() { self.tell(.says(i == 0 ? sentence : "", sound: part), about: phrase) }
            }
        }
    }

    /// The answer is over once all of it was said.
    private func sayDone() {
        let phrase = phrase
        lineUp { [weak self] in self?.tell(.done, about: phrase) }
    }

    /// Cancelling the last one cancels all before it.
    private func lineUp(_ work: @escaping @MainActor () async -> Void) {
        let before = voice
        voice = Task {
            await withTaskCancellationHandler { await before?.value } onCancel: { before?.cancel() }
            if !Task.isCancelled { await work() }
        }
    }

    // MARK: Out of sight

    /// iOS gives an app that a message woke a moment to finish what it began. Each message brings a new one.
    private func stayAwake() {
        let old = time
        time = UIApplication.running?.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.rest() } } ?? .invalid
        if old != .invalid { UIApplication.running?.endBackgroundTask(old) }
    }

    private func rest() {
        if time != .invalid { UIApplication.running?.endBackgroundTask(time) }
        time = .invalid
    }

    // MARK: Words

    /// Turns a recording into words, on this phone.
    nonisolated static func recognized(_ file: URL) async throws -> String {
        // The question for this can only be shown while the app is open.
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw Off(errorDescription: "Call an agent once on your iPhone first, so \(AppName.text) may turn speech into words.") }
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else { throw Off(errorDescription: "Your iPhone can't recognize speech by itself in your language.") }
        let request = SFSpeechURLRecognitionRequest(url: file)
        (request.requiresOnDeviceRecognition, request.shouldReportPartialResults, request.addsPunctuation, request.taskHint) = (true, false, true, .dictation)
        let once = Once()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                once.begin(done)
                once.follow(recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal { once.finish(.success(result.bestTranscription.formattedString)) }
                    if let error { once.finish(silent(error) ? .success("") : .failure(Off(errorDescription: "Your iPhone couldn't make out the words. Try again."))) }
                })
                DispatchQueue.global().asyncAfter(deadline: .now() + 20) { once.finish(.failure(Off(errorDescription: "Your iPhone took too long to make out the words. Try again."))) }
            }
        } onCancel: { once.finish(.failure(CancellationError())) }
    }

    /// "No speech detected" is not a problem.
    private nonisolated static func silent(_ error: Error) -> Bool { (error as NSError).domain == "kAFAssistantErrorDomain" && (error as NSError).code == 1110 }

    /// The recognizer may answer more than once, and a continuation may be used only once.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done: CheckedContinuation<String, Error>?
        private var task: SFSpeechRecognitionTask?
        /// What came before anyone waited for it.
        private var early: Result<String, Error>?

        func begin(_ done: CheckedContinuation<String, Error>) {
            let early = lock.withLock {
                if self.early == nil { self.done = done }
                return self.early
            }
            if let early { done.resume(with: early) }
        }

        func follow(_ task: SFSpeechRecognitionTask) {
            let isOver = lock.withLock {
                self.task = task
                return done == nil
            }
            if isOver { task.cancel() }
        }

        func finish(_ result: Result<String, Error>) {
            let (done, task) = lock.withLock {
                defer { self.done = nil }
                if self.done == nil, early == nil { early = result }
                return (self.done, self.task)
            }
            guard let done else { return }
            if case .failure = result { task?.cancel() }
            done.resume(with: result)
        }
    }
}
#endif
