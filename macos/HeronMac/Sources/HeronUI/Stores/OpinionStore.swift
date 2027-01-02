import Foundation
import Observation
import HeronCore

/// Second opinions: asking for one, with its price first, and following it until it ends.
@MainActor
@Observable
public final class OpinionStore {
    /// What the sheet shows. Nil: it is closed.
    public enum Step: Equatable { case asking(session: String?), showing(String) }

    public let client: any CoreClientProtocol
    public private(set) var step: Step?
    public private(set) var list: [OpinionSummary] = []
    public private(set) var listError: String?

    // Asking
    public var question = ""
    public private(set) var picks: [TeamPick] = []
    /// The one whose answer in the conversation is judged. It takes part already.
    public private(set) var given: TeamPick?
    public private(set) var rounds = 1
    public private(set) var plan: OpinionPlan?
    public private(set) var isStarting = false

    // Showing
    public private(set) var opinion: Opinion?
    public private(set) var isWorking = false
    public private(set) var error: String?

    @ObservationIgnored private let pause: Duration

    public init(client: any CoreClientProtocol, pause: Duration = .seconds(1.2)) {
        self.client = client
        self.pause = pause
    }

    public func load() async {
        do {
            list = try await client.opinions()
            listError = nil
        } catch {
            if !calledOff(error) { listError = describe(error) }
        }
    }

    public func close() {
        step = nil
        opinion = nil
        plan = nil
        error = nil
    }

    // MARK: Asking

    /// The conversation whose last answer is judged.
    public var session: String? { if case .asking(let session?) = step { session } else { nil } }
    /// How many AIs can be ticked. In a conversation the one that answered takes part already.
    public var allowed: ClosedRange<Int> { session == nil ? 2...4 : 1...3 }

    /// Opens the form, with the AIs Heron suggests.
    public func ask(about session: String? = nil, question asked: String = "") async {
        close()
        question = asked
        picks = []
        given = nil
        rounds = 1
        step = .asking(session: session)
        do {
            let first = try await client.planOpinion(OpinionAsk(question: "", members: [], session: session))
            guard step == .asking(session: session), picks.isEmpty else { return }
            plan = first
            given = first.voices.first(where: \.given)?.pick
            picks = first.voices.filter { !$0.given }.map(\.pick)
            if question.isEmpty { question = first.question }
        } catch {
            if step == .asking(session: session) { self.error = describe(error) }
        }
    }

    public func setPicked(_ pick: TeamPick, _ on: Bool) async {
        picks.removeAll { $0 == pick }
        if on { picks.append(pick) }
        await replan()
    }

    /// Drops picks that the form doesn't list, so nobody is asked unseen.
    public func keepPicks(among candidates: [TeamsStore.Candidate]) async {
        let usable = candidates.filter { $0.blocked == nil }.map(\.pick)
        guard !picks.allSatisfy(usable.contains) else { return }
        picks.removeAll { !usable.contains($0) }
        await replan()
    }

    public func setRounds(_ count: Int) async {
        rounds = count
        await replan()
    }

    private var draft: OpinionAsk {
        OpinionAsk(question: question.trimmingCharacters(in: .whitespacesAndNewlines), members: picks, session: session, rounds: rounds)
    }

    /// The price of what is ticked now. A longer question costs more, so the form calls this again as it changes.
    public func replan() async {
        guard case .asking = step else { return }
        plan = nil
        error = nil
        guard allowed.contains(picks.count) else { return }
        let asked = draft
        do {
            let answer = try await client.planOpinion(asked)
            if asked == draft { plan = answer }
        } catch {
            if asked == draft { self.error = describe(error) }
        }
    }

    public var canStart: Bool {
        allowed.contains(picks.count) && !draft.question.isEmpty && plan != nil && plan?.forecast.blocked == nil && !isStarting
    }

    public func start() async {
        guard canStart else { return }
        isStarting = true
        defer { isStarting = false }
        do {
            let started = try await client.startOpinion(draft)
            await load()
            // The sheet may have been closed while it started.
            guard case .asking = step else { return }
            opinion = started
            error = nil
            step = .showing(started.id)
        } catch {
            self.error = describe(error)
        }
    }

    // MARK: Showing

    public func show(_ id: String) {
        close()
        step = .showing(id)
    }

    /// Reads it until it ends or the sheet shows something else.
    public func follow(_ id: String) async {
        while step == .showing(id), !Task.isCancelled {
            do {
                let now = try await client.opinion(id: id)
                guard step == .showing(id) else { return }
                if opinion != now { opinion = now }
                if now.stage.isOver { return await load() }
                try await Task.sleep(for: pause)
            } catch is CancellationError {
                return
            } catch {
                if step == .showing(id) { self.error = describe(error) }
                return
            }
        }
    }

    public func stop() async {
        guard let id = opinion?.id else { return }
        await work { self.opinion = try await self.client.stopOpinion(id: id) }
        await load()
    }

    public func remove() async {
        guard let id = opinion?.id else { return }
        await work {
            try await self.client.removeOpinion(id: id)
            self.close()
        }
        await load()
    }

    /// Puts the comparison into its conversation and returns that conversation.
    public func toChat() async -> String? {
        guard let id = opinion?.id else { return nil }
        var chat: String?
        await work { chat = try await self.client.opinionToChat(id: id) }
        if chat != nil { close() }
        return chat
    }

    private func work(_ body: @MainActor () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        error = nil
        do { try await body() } catch { self.error = describe(error) }
    }
}
