import Foundation
import Observation

@MainActor @Observable
public final class PracticeStore {
    private enum Phase: Equatable {
        case idle, connecting(PracticeMode), live(PracticeMode), ending, invalid

        var active: Bool { self != .idle && self != .invalid }
    }

    /// A longer answer after a pause is the same turn. A confirmed answer ends that identity.
    private struct Turn: Equatable {
        let id = UUID().uuidString
        var words: String
        var cutIn: Bool
        var marks: [SpeechMark] = []
        var submitted = false
    }

    private enum Connection {
        case start(PracticeSetup), resume(String)
    }

    private enum Job: Hashable {
        case room, details, connect, pause, answer, speech, feedback, remove(String)
    }

    private var jobs: [Job: Task<Void, Never>] = [:]
    private var phase = Phase.idle {
        didSet {
            if oldValue.active != phase.active { activityChanged(self) }
        }
    }
    @ObservationIgnored private var retryStart: (setup: PracticeSetup, id: String)?
    private let paired: Bool
    private let availability: @MainActor () -> String?
    private let activityChanged: @MainActor (PracticeStore) -> Void
    private var turn: Turn?
    private var draftTurn: Turn?
    private enum VoiceReview: Equatable {
        case automatic, waiting, editing(Turn)
    }
    private var review = VoiceReview.automatic
    public var reviewBeforeSending: Bool {
        get { review != .automatic }
        set {
            guard phase == .idle else { return }
            review = newValue ? .waiting : .automatic
        }
    }
    public var isReviewingVoice: Bool {
        if case .editing = review { return true }
        return false
    }
    var canUnmute: Bool {
        !isReviewingVoice && !(reviewBeforeSending && turn?.submitted == true)
    }
    var hasUnsentDraft: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            (isVoice && reviewBeforeSending && (turn?.submitted == false || !hearing.isEmpty))
    }
    private let shortcut: PracticeShortcut?
    private var pinned: String?
    private(set) var shortcutRequest: UUID?
    private(set) var choosingDraft = false
    private var loadProblem: String?
    private var notice: String?
    @ObservationIgnored private var opening: String?
    @ObservationIgnored private var callID: UUID?
    @ObservationIgnored private var quietCheck: Task<Void, Never>?
    @ObservationIgnored private var lastSound = Date.distantPast
    private var wordCheck: UUID?
    private var scenarioWords: [String: String] = [:]
    private var trial: (kind: String, heard: String)?
    private var measuredSession: String?
    private var measurements: [Int: (index: Int, text: String, timing: RehearsalTiming)] = [:]
    private var paceEnabled = false
    var reportPace: Bool {
        get { paceEnabled }
        set {
            guard phase == .idle, !isReadOnly else { return }
            paceEnabled = newValue
            if !newValue { clearPace() }
        }
    }

    private func clearPace() {
        measurements = [:]
        measuredSession = nil
    }

    private func clearListening() {
        scenarioWords = [:]
        trial = nil
        wordCheck = nil
        paceEnabled = false
        clearPace()
    }

    private let voice: (any PracticeVoice)?
    private let now: () -> Date
    /// Waits in seconds, not in `Duration`: with that type in this class, a debug build stops on macOS 15 ("freed pointer was
    /// not the last allocation"). A generic call such as `max` inside the default closure of `init` does the same, so the sum is
    /// worked out in `nanoseconds`.
    private let sleep: @Sendable (Double) async throws -> Void
    private let fetch: @Sendable (PracticeRequest) async throws -> Data

    public private(set) var room = PracticeRoom()
    public var kindID = "interview"
    public var personID = "maple"
    public var about = ""
    public var minutes = 10
    public var draft = ""
    public private(set) var practice: Practice?
    public private(set) var hearing = ""
    public private(set) var problem: String?
    public private(set) var isMuted = false
    public private(set) var shown: Practice?
    public private(set) var feedbackProblem: String?

    public init(voice: (any PracticeVoice)? = nil, now: @escaping () -> Date = Date.init,
                sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: PracticeStore.nanoseconds($0)) },
                paired: Bool = false,
                availability: @escaping @MainActor () -> String? = { nil },
                activityChanged: @escaping @MainActor (PracticeStore) -> Void = { _ in },
                shortcut: PracticeShortcut? = nil,
                fetch: @escaping @Sendable (PracticeRequest) async throws -> Data) {
        self.shortcut = shortcut
        self.pinned = shortcut?.selection
        self.paired = paired
        self.availability = availability
        self.activityChanged = activityChanged
        self.voice = voice
        self.now = now
        self.sleep = sleep
        self.fetch = fetch
    }

    public var isReadOnly: Bool { room.readOnly == true }
    public var isLoading: Bool { jobs[.room] != nil || jobs[.details] != nil }
    public var isWritingFeedback: Bool { jobs[.feedback] != nil }
    public var isSending: Bool { jobs[.answer] != nil }
    public var isSpeaking: Bool { jobs[.speech] != nil }
    public var isConnecting: Bool { if case .connecting = phase { true } else { false } }
    public var isOn: Bool { if case .live = phase { true } else { false } }
    public var isEnding: Bool { phase == .ending }
    public var isVoice: Bool { phase == .live(.voice) || phase == .connecting(.voice) }
    public var isActive: Bool { phase.active }
    public var mouthLevel: Float { isSpeaking ? (voice?.mouthLevel ?? 0) : 0 }
    public var pending: String { turn?.words ?? "" }
    var canRetryAnswer: Bool { turn?.submitted == true && !isSending && hearing.isEmpty && problem != nil }
    private static let expiredDraftNotice = "Time is up. You can read the draft or practice again."
    public var note: String? { notice ?? loadProblem ?? (draftExpired && !isReadOnly ? Self.expiredDraftNotice : nil) }
    public var kind: PracticeKind? { room.kinds.first { $0.id == kindID } }
    public var person: PracticePerson? { isConnecting ? castPreviewPerson : person(personID) }
    public var castPreviewPerson: PracticePerson? { person(shown?.person ?? personID) }

    public func title(ofKind id: String) -> String { room.kinds.first { $0.id == id }?.title ?? "Practice" }
    public func person(_ id: String) -> PracticePerson? { room.people.first { $0.id == id } }

    private var subject: String { about.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var canStart: Bool {
        phase == .idle && !isReadOnly && shown == nil && !choosingDraft && !isWritingFeedback && kind != nil && person != nil &&
            !subject.isEmpty && subject.unicodeScalars.count <= 4_000 && (3...30).contains(minutes)
    }

    private var canManageDraft: Bool {
        guard let shown else { return false }
        return phase == .idle && !isReadOnly && !isWritingFeedback && jobs[.remove(shown.id)] == nil &&
            shown.endedAt == nil && shown.feedback == nil && person(shown.person) != nil
    }

    private var draftExpired: Bool {
        guard let shown, shown.endedAt == nil, shown.feedback == nil else { return false }
        return now() >= shown.timeIsUpAt
    }

    public var canResume: Bool { canManageDraft && !draftExpired }

    // MARK: Requests

    /// Cancelling a task marks its response stale even if the transport goes on to deliver it.
    @discardableResult
    public nonisolated static func nanoseconds(_ seconds: Double) -> UInt64 {
        seconds > 0 ? UInt64(seconds * 1_000_000_000) : 0
    }

    private func launch(_ job: Job, _ work: @escaping @MainActor (PracticeStore) async -> Void) -> Task<Void, Never> {
        cancel(job)
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await work(self)
            if !Task.isCancelled { self.jobs[job] = nil }
        }
        jobs[job] = task
        return task
    }

    private func cancel(_ job: Job) {
        jobs.removeValue(forKey: job)?.cancel()
    }

    private func read<T: Decodable>(_ request: PracticeRequest) async throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: await fetch(request))
    }

    private func detail(_ id: String) async throws -> Practice {
        let item: Practice = try await read(.one(id))
        guard item.id == id else { throw PracticeError.mismatch }
        return item
    }

    public func restrictToViewing() {
        guard phase != .invalid else { return }
        cancel(.room)
        room.readOnly = true
        stopWriting()
    }

    private func stopWriting() {
        for job in Array(jobs.keys) where job != .room && job != .details { cancel(job) }
        retryStart = nil
        clearListening()
        if isActive { leaveSession() }
    }

    public func load() async {
        guard phase != .invalid else { return }
        let selection = shown?.id ?? opening
        await launch(.room) { store in
            do {
                let room: PracticeRoom = try await store.read(.room)
                guard !Task.isCancelled else { return }
                if store.phase == .idle, let id = selection, (room.unavailable ?? 0) == 0,
                   !room.practices.contains(where: { $0.id == id }),
                   (store.room.unavailable ?? 0) > 0 || store.room.practices.contains(where: { $0.id == id }) {
                    store.forgetPractice(id)
                }
                store.room = room
                if store.isReadOnly { store.stopWriting() }
                store.loadProblem = nil
            } catch {
                if !Task.isCancelled { store.loadProblem = message(error) }
            }
        }.value
    }

    // MARK: Connecting

    var vocabulary: String {
        get { scenarioWords[kindID] ?? "" }
        set {
            scenarioWords[kindID] = String(newValue.prefix(2_400))
            trial = nil
        }
    }

    var trialText: String? { trial?.kind == kindID ? trial?.heard : nil }
    var isTestingWords: Bool { wordCheck != nil }
    var acceptsVocabulary: Bool { voice != nil && !isReadOnly }

    func checkWords() async {
        guard phase == .idle, !isReadOnly, let voice, let character = person, kind != nil,
              shown == nil, !choosingDraft, !isLoading, !isWritingFeedback,
              !PracticeVocabulary(vocabulary).terms.isEmpty else { return }
        if let error = availability() { notice = error; return }
        let id = UUID()
        let scenario = kindID
        wordCheck = id
        callID = id
        phase = .connecting(.voice)
        trial = nil
        notice = nil
        let listening = PracticeListening(terms: PracticeVocabulary(vocabulary).terms)
        await launch(.connect) { store in
            do {
                try await store.checkPairedAccess()
                try await voice.open(for: character, listening: listening) { [weak store] event in
                    guard let store, store.callID == id, store.wordCheck == id else { return }
                    switch event {
                    case .partial(let words): store.hearing = words
                    case .phrase(let words, _, _), .goodbye(let words, _, _):
                        store.trial = (scenario, words)
                        store.finishCheck()
                    case .lost(let reason):
                        store.notice = reason
                        store.finishCheck()
                    }
                }
                guard store.callID == id, !Task.isCancelled else {
                    if store.callID == nil { voice.close() }
                    return
                }
                try await store.sleep(10)
                guard store.callID == id else { return }
                store.notice = "No complete phrase heard. Try again in a quieter place."
                store.finishCheck()
            } catch {
                guard store.callID == id else { return }
                store.notice = message(error)
                store.finishCheck()
            }
        }.value
    }

    func finishCheck() {
        guard wordCheck != nil else { return }
        cancel(.connect)
        leaveSession()
    }

    func timings(for item: Practice) -> [Int: RehearsalTiming] {
        guard !isReadOnly, measuredSession == item.id else { return [:] }
        return measurements.compactMapValues { sample in
            guard item.lines.indices.contains(sample.index), item.lines[sample.index].you,
                  item.lines[sample.index].text == sample.text else { return nil }
            return sample.timing
        }
    }

    public func start(_ mode: PracticeMode) async {
        guard canStart, let person else { return }
        let setup = PracticeSetup(kind: kindID, person: person.id, about: subject, minutes: minutes)
        await connect(mode, .start(setup), character: person)
    }

    public func resume(_ mode: PracticeMode) async {
        guard canManageDraft, let shown, let character = person(shown.person) else { return }
        guard !draftExpired else {
            notice = Self.expiredDraftNotice
            return
        }
        await connect(mode, .resume(shown.id), character: character)
    }

    public func checkPairedAccess() async throws {
        guard paired else { return }
        let current: PracticeRoom = try await read(.room)
        try Task.checkCancellation()
        guard let readOnly = current.readOnly else { throw PracticeError.permission }
        if readOnly || isReadOnly {
            cancel(.room)
            room.readOnly = true
            retryStart = nil
            throw PracticeError.permission
        }
    }

    private func connect(_ mode: PracticeMode, _ connection: Connection, character: PracticePerson) async {
        if let reason = availability() {
            notice = reason
            return
        }
        cancel(.details)
        opening = nil
        notice = nil
        feedbackProblem = nil
        phase = .connecting(mode)
        await launch(.connect) { store in
            do {
                if case .resume(let id) = connection {
                    let latest = try await store.detail(id)
                    guard !Task.isCancelled else { return }
                    store.shown = latest
                    guard latest.endedAt == nil, latest.feedback == nil, !store.draftExpired else {
                        store.phase = .idle
                        return
                    }
                    guard latest.person == character.id else { throw PracticeError.mismatch }
                }
                try await store.checkPairedAccess()
                if mode == .voice {
                    guard let voice = store.voice else { throw PracticeError.noVoice }
                    let call = UUID()
                    store.callID = call
                    let kind: String
                    switch connection {
                    case .resume: kind = store.shown?.kind ?? ""
                    case .start(let setup): kind = setup.kind
                    }
                    let hints = PracticeVocabulary(store.scenarioWords[kind] ?? "")
                    let listening = PracticeListening(terms: hints.terms, reportPace: store.reportPace)
                    try await voice.open(for: character, listening: listening) { [weak store] event in
                        guard let store, store.callID == call else { return }
                        store.receive(event)
                    }
                    guard !Task.isCancelled else {
                        // Permission can arrive after the owner has already hung up.
                        if store.callID == nil { voice.close() }
                        return
                    }
                }
                let session: Practice
                switch connection {
                case .resume(let id):
                    guard let latest = store.shown, latest.id == id else { throw PracticeError.mismatch }
                    guard !store.draftExpired else {
                        store.leaveSession()
                        return
                    }
                    session = latest
                case .start(var setup):
                    if store.retryStart?.setup != setup { store.retryStart = (setup, UUID().uuidString) }
                    setup.startId = store.retryStart?.id
                    session = try await store.read(.start(setup))
                    guard !Task.isCancelled else {
                        if store.phase != .invalid { await store.remove(session.id, onlyIfEmpty: true)?.value }
                        return
                    }
                    guard session.person == character.id, session.kind == setup.kind, session.endedAt == nil else {
                        throw PracticeError.mismatch
                    }
                }
                store.retryStart = nil
                if store.measuredSession != session.id { store.clearPace() }
                store.select(session)
                store.shown = nil
                store.practice = session
                store.phase = .live(mode)
                store.watchClock()
                if mode == .voice { store.speakLast(closing: false) }
            } catch {
                guard !Task.isCancelled else { return }
                store.notice = message(error)
                store.leaveSession()
            }
        }.value
    }

    private func select(_ item: Practice) {
        kindID = item.kind
        personID = item.person
        about = item.about
        minutes = item.minutes
    }

    // MARK: Listening and answering

    public func setMuted(_ on: Bool) {
        guard phase == .live(.voice), on != isMuted, on || canUnmute else { return }
        isMuted = on
        if on, !hearing.isEmpty {
            hearing = ""
            waitThenSend()
        }
        voice?.setMuted(on)
    }

    private func receive(_ event: PracticeVoiceEvent) {
        guard isVoice else { return }
        if case .lost(let reason) = event {
            beginEnding(reason)
            return
        }
        guard isOn, !isMuted else { return }
        lastSound = now()
        switch event {
        case .partial(let words):
            hearing = words.trimmingCharacters(in: .whitespacesAndNewlines)
            if hearing.isEmpty { waitThenSend() }
            else { keepListening() }
        case .phrase(let words, let cutIn, let marks), .goodbye(let words, let cutIn, let marks):
            hearing = ""
            keepListening()
            append(words, cutIn: cutIn, marks: reportPace ? marks : [])
            if case .phrase = event { waitThenSend() }
            else if reviewBeforeSending { openVoiceReview() }
            else { beginEnding(nil) }
        case .lost: break
        }
    }

    private func keepListening() {
        cancel(.pause)
        cancel(.answer)
        if isSpeaking {
            cancel(.speech)
            voice?.stopSpeaking()
        }
    }

    private func append(_ text: String, cutIn: Bool = false, marks: [SpeechMark] = []) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        if var earlier = turn {
            if !earlier.marks.isEmpty && !marks.isEmpty && earlier.marks.count + marks.count <= 6_000 {
                earlier.marks.append(contentsOf: marks)
            } else { earlier.marks = [] }
            earlier.words += " " + words
            earlier.cutIn = earlier.cutIn || cutIn
            turn = earlier
        } else {
            turn = Turn(words: words, cutIn: cutIn, marks: marks)
        }
    }

    private func waitThenSend() {
        guard turn != nil, !isSending, hearing.isEmpty else { return }
        launch(.pause) { store in
            let pause: Double = store.reportPace ? 6 : 1.2
            do { try await store.sleep(pause) }
            catch { return }
            guard !Task.isCancelled else { return }
            store.finishVoiceAnswer()
        }
    }

    var canFinishVoiceAnswer: Bool {
        phase == .live(.voice) && jobs[.pause] != nil && turn != nil && !isSending && hearing.isEmpty
    }

    func finishVoiceAnswer() {
        guard canFinishVoiceAnswer else { return }
        cancel(.pause)
        if reviewBeforeSending { openVoiceReview() }
        else { send() }
    }

    private func openVoiceReview() {
        guard phase == .live(.voice), review == .waiting, let turn, !turn.submitted else { return }
        review = .editing(turn)
        draft = turn.words
        self.turn = nil
        problem = nil
        setMuted(true)
    }

    public func cancelVoiceReview() {
        guard isReviewingVoice else { return }
        review = .waiting
        draft = ""
        problem = nil
    }

    public func continueInText() {
        guard phase == .live(.voice) else { return }
        let edited = isReviewingVoice ? draft : nil
        let reviewed: Turn? = if case .editing(let original) = review { original } else { nil }
        append(hearing)
        hearing = ""
        if let turn, recoverLongAnswer(turn) { return }
        stopVoice()
        phase = .live(.text)
        if turn?.submitted == true {
            if !isSending && problem == nil {
                problem = "Check your answer and try saving it again."
            }
        } else {
            draft = edited ?? turn?.words ?? ""
            // The words go out as the same answer, so what is known of how it was said stays with it.
            draftTurn = reviewed ?? turn
            turn = nil
            problem = nil
        }
        watchClock()
    }

    private func recoverLongAnswer(_ answer: Turn) -> Bool {
        guard answer.words.unicodeScalars.count > 6_000 else { return false }
        stopVoice()
        phase = .live(.text)
        draftTurn = answer
        draft = answer.words
        turn = nil
        problem = "Keep your answer to 6,000 characters or fewer."
        watchClock()
        return true
    }

    public func sendText() async {
        guard phase == .live(.text) || isReviewingVoice, !isSending, turn == nil else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.unicodeScalars.count <= 6_000 else {
            problem = "Keep your answer to 6,000 characters or fewer."
            return
        }
        draft = ""
        if case .editing(let original) = review {
            review = .waiting
            draftTurn = original
        }
        if var answer = draftTurn {
            draftTurn = nil
            if text != answer.words { answer.marks = [] }
            answer.words = text
            turn = answer
        } else {
            append(text)
        }
        await send()?.value
    }

    public func retryTurn() async {
        guard turn?.submitted == true, !isSending, hearing.isEmpty else { return }
        cancel(.pause)
        await send()?.value
    }

    @discardableResult
    private func send() -> Task<Void, Never>? {
        guard let practice, let turn, hearing.isEmpty, !isSending, !recoverLongAnswer(turn) else { return nil }
        self.turn?.submitted = true
        let after = practice.lines.count
        let request = PracticeRequest.say(practice.id, text: turn.words, after: after, cutIn: turn.cutIn, turnID: turn.id, revision: practice.revision)
        problem = nil
        return launch(.answer) { store in
            do {
                let next: Practice = try await store.read(request)
                guard !Task.isCancelled else { return }
                guard next.id == practice.id, next.lines.count == after + 2,
                      next.lines.starts(with: practice.lines), next.lines[after].you, next.lines[after].text == turn.words,
                      !next.lines[after + 1].you else { throw PracticeError.mismatch }
                if store.reportPace, !turn.marks.isEmpty,
                   PracticeVocabulary.key(turn.words) == PracticeVocabulary.key(turn.marks.map(\.words).joined(separator: " ")),
                   let pace = RehearsalTiming(turn.marks, overlap: turn.cutIn) {
                    store.measuredSession = next.id
                    store.measurements[after] = (after, turn.words, pace)
                }
                store.practice = next
                store.turn = nil
                store.lastSound = store.now()
                let closing = store.lastSound >= next.timeIsUpAt
                if closing && !store.isVoice && !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    store.problem = "Time is up. Send your draft or end the practice without it."
                } else if store.isEnding || (closing && !store.isVoice) {
                    await store.finishSession()?.value
                } else if store.isVoice {
                    store.speakLast(closing: closing)
                }
            } catch {
                if !Task.isCancelled { store.problem = message(error) }
            }
        }
    }

    private func speakLast(closing: Bool) {
        guard let voice, let practice, let character = person(practice.person),
              let last = practice.lines.last, !last.you else { return }
        launch(.speech) { store in
            do {
                try await voice.speak(last.text, as: character)
            } catch {
                guard !Task.isCancelled else { return }
                store.problem = message(error)
            }
            guard !Task.isCancelled else { return }
            store.lastSound = store.now()
            if closing { store.beginEnding(nil) }
        }
    }

    private func watchClock() {
        lastSound = now()
        quietCheck = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let interval = self?.nextCheck else { return }
                do { try await sleep(interval) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                await self.endIfExpired()
                await self.endIfQuiet()
            }
        }
    }

    private var nextCheck: TimeInterval? {
        guard isOn, let practice else { return nil }
        let remaining = practice.timeIsUpAt.timeIntervalSince(now())
        if remaining <= 0 { return 10 }
        return isVoice ? min(remaining, 10) : remaining
    }

    func endIfExpired() async {
        guard isOn, let practice, now() >= practice.timeIsUpAt, !isSending, !isSpeaking,
              turn == nil, hearing.isEmpty, draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        await end(because: "Your practice time is up.")
    }

    func endIfQuiet() async {
        guard phase == .live(.voice) else { return }
        if isSpeaking || isSending { lastSound = now() }
        if now().timeIntervalSince(lastSound) >= 300 {
            if isReviewingVoice {
                continueInText()
                return
            }
            await end(because: "Your practice ended because nobody spoke for five minutes.")
        }
    }

    // MARK: Hanging up

    var canSaveDraft: Bool {
        isOn && !isReadOnly && practice?.hasSpoken == true && (!isVoice || isMuted) &&
            !isSending && turn == nil && hearing.isEmpty && !hasUnsentDraft && !isReviewingVoice
    }

    func saveDraft() async {
        guard canSaveDraft, let practice else { return }
        leaveSession()
        shown = practice
        notice = "Draft saved on your Mac. The original timer keeps running. You can read it or practice again after time runs out."
        await load()
    }

    public func requireAIConsent() {
        if isConnecting {
            beginEnding("Choose which AI may read your words before practicing.")
        } else {
            continueInText()
        }
    }

    public func suspend() {
        if phase == .idle, opening != nil || shortcutRequest != nil { close() }
        guard isVoice else { return }
        beginEnding("The microphone closed because the practice was interrupted.")
    }

    public func end(because reason: String? = nil) async {
        await beginEnding(reason)?.value
    }

    @discardableResult
    private func beginEnding(_ reason: String?) -> Task<Void, Never>? {
        guard isActive else { return nil }
        if !isEnding {
            notice = reason
            if isConnecting {
                retryStart = nil
                cancel(.connect)
                leaveSession()
                return nil
            }
            if isVoice && reviewBeforeSending {
                if turn?.submitted == false { turn = nil }
            } else {
                append(hearing)
            }
            hearing = ""
            draft = ""
            stopVoice()
            phase = .ending
        }
        if let sending = jobs[.answer] { return sending }
        if turn != nil { return send() }
        return finishSession()
    }

    private func stopVoice() {
        quietCheck?.cancel()
        quietCheck = nil
        guard callID != nil else { return }
        callID = nil
        wordCheck = nil
        if isReviewingVoice { review = .waiting }
        cancel(.pause)
        cancel(.speech)
        lastSound = .distantPast
        isMuted = false
        voice?.close()
    }

    private func leaveSession() {
        stopVoice()
        cancel(.answer)
        phase = .idle
        hearing = ""
        turn = nil
        draftTurn = nil
        problem = nil
        practice = nil
        draft = ""
    }

    private func finishSession() -> Task<Void, Never>? {
        guard let practice, turn == nil else { return nil }
        leaveSession()
        // Another device may have added words since we saw the greeting.
        guard practice.hasSpoken else { return remove(practice.id, onlyIfEmpty: true) }
        shown = practice
        return requestFeedback()
    }

    /// Call only after the owner confirms that the unsaved words can be discarded.
    public func discardPendingAndReload() async {
        guard let practice, turn != nil, problem != nil, !isSending else { return }
        leaveSession()
        await open(practice.id)
        await load()
    }

    // MARK: History and coaching

    public func writeFeedback() async {
        await requestFeedback()?.value
    }

    private func requestFeedback() -> Task<Void, Never>? {
        guard phase == .idle, !isReadOnly, let shown, shown.hasSpoken, shown.feedback == nil,
              !isWritingFeedback, jobs[.remove(shown.id)] == nil else { return nil }
        feedbackProblem = nil
        return launch(.feedback) { store in
            do {
                let result: Practice = try await store.read(.finish(shown.id, revision: shown.revision))
                guard !Task.isCancelled else { return }
                guard result.id == shown.id, result.feedback != nil else { throw PracticeError.mismatch }
                store.shown = result
            } catch {
                guard !Task.isCancelled else { return }
                store.feedbackProblem = message(error)
                // Ending commits before coaching. A dropped reply can also hide a successful result.
                do {
                    let saved = try await store.detail(shown.id)
                    guard !Task.isCancelled, store.shown?.id == shown.id else { return }
                    store.shown = saved
                    if saved.feedback != nil { store.feedbackProblem = nil }
                } catch {
                    guard !Task.isCancelled else { return }
                    store.feedbackProblem = "Feedback couldn’t be confirmed. " + message(error)
                }
            }
            await store.load()
        }
    }

    var canPinDraft: Bool { shortcut != nil && canManageDraft }

    var isPinned: Bool {
        guard let shown else { return false }
        return pinned == PracticeShortcut.digest(shown.id)
    }

    func setPinned(_ on: Bool) {
        guard canPinDraft, let shown else { return }
        if on {
            pinned = shortcut?.select(shown.id)
        } else if isPinned {
            forgetPin()
        }
    }

    private func forgetPin() {
        shortcut?.forget()
        pinned = nil
    }

    var drafts: [PracticeSummary] {
        guard loadProblem == nil else { return [] }
        return room.practices.filter { $0.endedAt == nil && !$0.hasFeedback }
    }

    @discardableResult
    public func requestShortcut() -> Bool {
        guard phase == .idle, !isWritingFeedback else { return false }
        close()
        notice = nil
        choosingDraft = true
        shortcutRequest = UUID()
        return true
    }

    func revealShortcut() async {
        guard let request = shortcutRequest else { return }
        await load()
        guard request == shortcutRequest, phase == .idle, !Task.isCancelled else { return }
        shortcutRequest = nil
        guard !isLoading, loadProblem == nil, let pinned else { return }
        guard let item = drafts.first(where: { PracticeShortcut.digest($0.id) == pinned }) else {
            if (room.unavailable ?? 0) == 0 { forgetPin() }
            notice = "The saved draft is unavailable or finished. Choose another unfinished practice."
            return
        }
        await open(item.id, unfinishedOnly: true)
    }

    public func open(_ id: String, unfinishedOnly: Bool = false) async {
        guard phase == .idle, jobs[.remove(id)] == nil else { return }
        close()
        choosingDraft = unfinishedOnly
        opening = id
        notice = nil
        await launch(.details) { store in
            do {
                let item = try await store.detail(id)
                guard !Task.isCancelled else { return }
                if unfinishedOnly && (item.endedAt != nil || item.feedback != nil) {
                    if store.pinned == PracticeShortcut.digest(id) { store.forgetPin() }
                    store.notice = "That draft has finished. Choose another unfinished practice."
                    await store.load()
                } else {
                    store.choosingDraft = false
                    store.shown = item
                }
            } catch {
                guard !Task.isCancelled else { return }
                store.notice = message(error)
                if unfinishedOnly { await store.load() }
            }
            if !Task.isCancelled { store.opening = nil }
        }.value
    }

    public func close() {
        guard phase == .idle else { return }
        shortcutRequest = nil
        choosingDraft = false
        clearDetails()
    }

    private func clearDetails() {
        cancel(.details)
        cancel(.feedback)
        opening = nil
        shown = nil
        feedbackProblem = nil
    }

    var canAskAboutCards: Bool {
        room.readOnly == false && phase == .idle && shown == nil && !choosingDraft && !room.kinds.isEmpty
    }

    var canPrepareMeeting: Bool {
        room.readOnly == false && phase == .idle && shown == nil && !choosingDraft && !isWritingFeedback &&
            room.kinds.contains { $0.id == "hard_talk" }
    }

    func meetingOptions() async throws -> PracticePreparation {
        guard canPrepareMeeting else { throw PracticeError.mismatch }
        let options: PracticePreparation = try await read(.prep)
        try Task.checkCancellation()
        guard canPrepareMeeting else { throw PracticeError.mismatch }
        return options
    }

    func useMeeting(_ reviewed: String) -> Bool {
        let text = reviewed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canPrepareMeeting, !text.isEmpty, text.unicodeScalars.count <= 4_000 else { return false }
        kindID = "hard_talk"
        about = text
        return true
    }

    func askAboutCard(_ card: ObjectionCard, answer: String) async throws -> String {
        struct Reply: Decodable { let reply: String }
        guard canAskAboutCards else { throw PracticeError.cardUnavailable }
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard card.valid, !text.isEmpty, text.unicodeScalars.count <= 6_000 else { throw PracticeError.invalidAnswer }
        let result: Reply = try await read(.cardReply(objection: card.objection, context: card.context, answer: text))
        try Task.checkCancellation()
        let reply = result.reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canAskAboutCards, !reply.isEmpty else { throw PracticeError.cardUnavailable }
        return reply
    }

    func compare(_ question: PracticeRetry, answer: String) async throws -> PracticeComparison {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.unicodeScalars.count <= 6_000 else { throw PracticeError.invalidAnswer }
        guard phase == .idle, !isReadOnly, !isWritingFeedback, let shown, shown.retryChoices.contains(question) else {
            throw PracticeError.mismatch
        }
        let result: PracticeComparison = try await read(.compare(shown.id, line: question.line, text: text, revision: question.revision))
        try Task.checkCancellation()
        guard self.shown == shown, phase == .idle, !isReadOnly,
              result.matches(question, text: text, rubric: shown.rubric) else { throw PracticeError.mismatch }
        return result
    }

    public func repeatShown() {
        guard phase == .idle, !isReadOnly, !isWritingFeedback, let shown else { return }
        select(shown)
        close()
    }

    private func forgetPractice(_ id: String) {
        if shown?.id == id || opening == id { clearDetails() }
        if measuredSession == id { clearPace() }
        if pinned == PracticeShortcut.digest(id) { forgetPin() }
    }

    public func delete(_ id: String) async {
        guard phase == .idle else { return }
        await remove(id, onlyIfEmpty: false)?.value
    }

    private func remove(_ id: String, onlyIfEmpty: Bool) -> Task<Void, Never>? {
        guard phase != .invalid, !isReadOnly, jobs[.remove(id)] == nil else { return nil }
        if opening == id { close() }
        if shown?.id == id { cancel(.feedback) }
        let selection = shown?.id
        return launch(.remove(id)) { store in
            do {
                _ = try await store.fetch(onlyIfEmpty ? .discardEmpty(id) : .delete(id))
                guard !Task.isCancelled else { return }
                store.forgetPractice(id)
                store.room.practices.removeAll { $0.id == id }
            } catch {
                guard !Task.isCancelled else { return }
                if store.phase == .idle, store.shown?.id == selection { store.notice = message(error) }
            }
            await store.load()
        }
    }

    /// This instance stays bound to one computer. Switching creates a new store.
    public func invalidate() {
        guard phase != .invalid else { return }
        for task in jobs.values { task.cancel() }
        jobs.removeAll()
        leaveSession()
        retryStart = nil
        phase = .invalid
        clearListening()
        review = .automatic
        pinned = nil
        shortcutRequest = nil
        choosingDraft = false
        room = PracticeRoom()
        kindID = "interview"
        personID = "maple"
        about = ""
        minutes = 10
        opening = nil
        shown = nil
        feedbackProblem = nil
        loadProblem = nil
        notice = nil
    }
}

private enum PracticeError: LocalizedError {
    case permission, mismatch, noVoice, invalidAnswer, cardUnavailable

    var errorDescription: String? {
        switch self {
        case .cardUnavailable: "This card can’t use a live partner right now. Try an offline reply."
        case .invalidAnswer: "Write an answer of up to 6,000 characters."
        case .permission: "Check Practice access on your Mac and refresh before continuing."
        case .mismatch: "This practice changed. Open it again to see the latest words."
        case .noVoice: "The microphone is unavailable. Try practicing by text."
        }
    }
}

private func message(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? "The practice could not be updated. Try again."
}
