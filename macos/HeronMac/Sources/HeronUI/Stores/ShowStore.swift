import Foundation
import Observation
import HeronCore

/// Show Heron once: the showing itself, the two checks, the practice run and the learned tasks.
@MainActor
@Observable
public final class ShowStore {
    public enum Phase: Sendable, Equatable { case off, recording, paused }

    /// Nil until the core has answered.
    public private(set) var state: ShowState?
    public private(set) var loadState: LoadState = .idle
    public private(set) var error: String?
    /// Something the owner should know that is not a failure, such as why a showing stopped.
    public private(set) var note: String?

    // The showing
    public var name = ""
    /// Some browsers don't say which window is private, so the owner can leave them all out.
    public var skipsBrowsers = false
    public private(set) var phase: Phase = .off
    public private(set) var elapsed = 0
    public private(set) var status: ShowTape.Status = .recording
    /// macOS permissions a showing still needs.
    public private(set) var missingSight = false
    public private(set) var missingHearing = false
    /// A tape the core did not take, kept in memory for another try.
    public private(set) var unsent: [ShownAction]?

    // The checks
    /// Lines the owner took out. They are deleted when the steps are written.
    public private(set) var dropped: Set<Int> = []
    /// The steps as the owner has them now.
    public var plan: ShownPlan?
    /// What the core is busy with.
    public private(set) var isWriting = false
    public private(set) var isBusy = false

    private let client: any CoreClientProtocol
    @ObservationIgnored private let probe: (any ShowProbe)?
    @ObservationIgnored private var clock: Task<Void, Never>?

    public init(client: any CoreClientProtocol, probe: (any ShowProbe)?) {
        self.client = client
        self.probe = probe
    }

    public var recording: ShownRecording? { state?.recording }
    public var learned: [LearnedTask] { state?.learned ?? [] }
    public var maxMinutes: Int { state?.maxMinutes ?? 10 }
    public var isShowing: Bool { phase != .off }
    /// The practice run was of exactly these steps, and it has ended.
    public var canSave: Bool { recording?.practice == .done && plan == recording?.plan }

    public func load() async {
        if state == nil { loadState = .loading }
        do {
            apply(try await client.showing())
            loadState = .loaded
        } catch {
            if state == nil { loadState = .after(error) } else if !calledOff(error) { self.error = describe(error) }
        }
    }

    private func apply(_ new: ShowState) {
        let old = state?.recording
        state = new
        if new.recording?.id != old?.id { dropped = [] }
        // The owner's own edits stay until the steps in the core change.
        if new.recording?.id != old?.id || new.recording?.plan != old?.plan { plan = new.recording?.plan }
    }

    // MARK: Showing

    public func start() async {
        guard phase == .off, unsent == nil, let probe else { return }
        error = nil
        note = nil
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { error = "Give the task a name first."; return }
        refreshPermissions()
        guard !missingSight, !missingHearing else { probe.requestAccess(); return }
        // The owner's own list of apps to leave out counts here too. Without it nothing is recorded.
        let exclude: [String]
        do { exclude = try await client.watching().exclude } catch { self.error = describe(error); return }
        guard phase == .off else { return }
        guard probe.start(limits: ShowLimits(exclude: exclude, skipsBrowsers: skipsBrowsers)) else { error = "macOS didn't let Heron listen. Check Input Monitoring in System Settings, then reopen Heron."; return }
        elapsed = 0
        status = .recording
        phase = .recording
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                await self.tick()
            }
        }
    }

    public func refreshPermissions() {
        missingSight = probe?.canSee == false
        missingHearing = probe?.canHear == false
    }

    public func togglePause() {
        guard isShowing else { return }
        phase = phase == .paused ? .recording : .paused
        probe?.pause(phase == .paused)
    }

    /// One second of a showing. Public so a test need not wait.
    public func tick() async {
        guard phase == .recording, let probe else { return }
        elapsed += 1
        let now = probe.progress()
        status = now.status
        if elapsed >= maxMinutes * 60 {
            await stop(note: "I stopped after \(maxMinutes) minutes. Check what I saw, or show it again in a shorter version.")
        } else if now.end == .away {
            await stop(note: "I stopped because the screen was locked or the Mac went to sleep.")
        } else if now.end == .full {
            await stop(note: "I stopped because that was a lot for one task. Check what I saw, or show a shorter part of it.")
        }
    }

    public func stop(note: String? = nil) async {
        guard isShowing, let probe else { return }
        phase = .off
        let actions = probe.stop()
        self.note = note
        // `stop` may be running inside the clock, so it is cancelled only after the last thing it has to do.
        defer { clock?.cancel(); clock = nil }
        guard !actions.isEmpty else { self.note = "I didn't see you do anything, so there is nothing to check."; return }
        unsent = actions
        // Not in the clock's task: cancelling that must not cancel the upload.
        await Task { await self.send() }.value
    }

    /// Hands the tape to the core, which cleans it again and keeps it for a day.
    public func send() async {
        guard let actions = unsent, !isBusy else { return }
        await busy {
            self.apply(try await self.client.showing(.record(name: self.name, actions: actions)))
            self.unsent = nil
            self.name = ""
        }
    }

    /// Throws away the showing, whichever stage it is at.
    public func discard() async {
        if isShowing { _ = probe?.stop(); phase = .off; clock?.cancel(); clock = nil; return }
        if unsent != nil { unsent = nil; return }
        await busy { self.apply(try await self.client.showing(.discard(revision: self.recording?.revision))) }
    }

    // MARK: Checking

    public func toggle(_ line: ShownLine) {
        if dropped.contains(line.n) { dropped.remove(line.n) } else { dropped.insert(line.n) }
    }

    public var kept: [Int] { (recording?.lines ?? []).map(\.n).filter { !dropped.contains($0) } }

    /// Sends the kept lines to the model. The others are deleted.
    public func writeSteps() async {
        guard !isWriting else { return }
        isWriting = true
        defer { isWriting = false }
        await busy { self.apply(try await self.client.showing(.steps(keep: self.kept, revision: self.recording?.revision))) }
    }

    public func remove(_ step: ShownStep) { plan?.steps.removeAll { $0.id == step.id } }

    public func addStep() { plan?.steps.append(ShownStep(text: "", how: .heron)) }

    /// The values the steps still use.
    public var usedInputs: [ShownInput] {
        guard let plan else { return [] }
        let words = plan.steps.map(\.text).joined(separator: "\n") + plan.rules
        return plan.inputs.filter { words.contains("[[\($0.name)]]") }
    }

    public func setInput(_ name: String, value: String? = nil, changes: Bool? = nil) {
        guard let i = plan?.inputs.firstIndex(where: { $0.name == name }) else { return }
        if let value { plan?.inputs[i].value = value }
        if let changes { plan?.inputs[i].changes = changes }
    }

    /// The value came from a window or a page, not from the owner's own typing or this page.
    public func wasRead(_ input: ShownInput) -> Bool {
        guard !input.value.isEmpty, let lines = recording?.lines else { return false }
        let holding = lines.filter { $0.text.contains(input.value) || $0.window.contains(input.value) }
        return !holding.isEmpty && !holding.contains { $0.text.hasPrefix("Typed") }
    }

    // MARK: Practice, saving and repeating

    /// Starts the practice run. The conversation it runs in, or nil with the reason in `error`.
    public func practise() async -> String? {
        guard let plan else { return nil }
        var session: String?
        await busy {
            session = try await self.client.startShown(.practise(plan, revision: self.recording?.revision))
            self.apply(try await self.client.showing())
        }
        return session
    }

    /// The owner says it worked.
    public func save() async -> Bool {
        await busy {
            let name = self.recording?.name ?? ""
            self.apply(try await self.client.showing(.save(revision: self.recording?.revision)))
            self.note = "Saved. Ask for “\(name)” in any conversation, or press Do it again here."
        }
        return recording == nil
    }

    public func run(_ task: LearnedTask, values: [String: String] = [:]) async -> String? {
        var session: String?
        await busy { session = try await self.client.startShown(.run(skill: task.skill, values: values)) }
        return session
    }

    public func forget(_ task: LearnedTask) async { await busy { self.apply(try await self.client.showing(.forget(skill: task.skill))) } }

    private func busy(_ work: @MainActor () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        error = nil
        do { try await work() } catch {
            self.error = describe(error)
            // The recording may have changed, here or on another screen.
            if let fresh = try? await client.showing() { apply(fresh) }
        }
    }

    // MARK: Words

    public static func title(_ how: ShownStep.How, agentName: String) -> String {
        switch how {
        case .connected: "A connected app"
        case .files: "Your files"
        case .browser: "Heron's browser"
        case .heron: agentName
        case .app: "You, in the app"
        case .you: "You"
        }
    }

    public var clockText: String { String(format: "%d:%02d", elapsed / 60, elapsed % 60) }

    public var statusText: String {
        if phase == .paused { return "Paused" }
        switch status {
        case .recording: return "Recording task"
        case .password: return "Not recording: password"
        case .terminal: return "Not recording: terminal"
        case .leftOut: return "Not recording this window"
        }
    }
}
