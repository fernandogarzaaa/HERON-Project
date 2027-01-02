import Foundation
import Observation
import HeronCore

/// The lake on Today: what the core says it looks like, the owner's choices about it, and Focus together.
@MainActor
@Observable
public final class LakeStore {
    public let client: any CoreClientProtocol
    /// nil until the core has answered once. The lake is then the plain one of the hour.
    public private(set) var day: LakeDay?
    /// Why a change the owner made was not saved.
    public private(set) var failure: String?
    /// How many focuses ended while this app looked on. Heron catches a fish for each.
    public private(set) var finished = 0

    /// The focus timer, as the core says it.
    @ObservationIgnored var onTimer: (LakeDay.Focus.Session) -> Void = { _ in }
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var alarm: Task<Void, Never>?
    /// How many pages that show the day are open.
    @ObservationIgnored private var watching = 0
    @ObservationIgnored private var soon: Task<Void, Never>?

    public init(client: any CoreClientProtocol, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.now = now
    }

    /// Runs while Today or the office is open.
    public func watch() async {
        watching += 1
        defer {
            watching -= 1
            if watching == 0 {
                soon?.cancel()
                soon = nil
            }
        }
        while !Task.isCancelled {
            await load()
            try? await Task.sleep(for: .seconds(300))
        }
        guard watching == 1 else { return }
        alarm?.cancel()
        alarm = nil
    }

    /// Heron began or ended something: look again soon, about once a second at most.
    public func handle(_ event: CoreEvent) {
        if case .focusChanged = event.kind {
            Task { await load() }
            return
        }
        guard watching > 0, soon == nil else { return }
        switch event.kind {
        case .session, .toolStart, .approvalResolved, .done, .cancelled, .error, .runEnd, .resync: break
        default: return
        }
        soon = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.soon = nil
            await self.load()
        }
    }

    /// A lake that can't be read stays as it is: it is decoration, and the rest of the page says when Heron is not answering.
    public func load() async {
        if let next = try? await client.lake(.now) { show(next) }
    }

    /// Changes something, and shows the lake as it is then.
    public func send(_ request: LakeRequest) async {
        failure = nil
        do { show(try await client.lake(request)) } catch { failure = describe(error) }
    }

    /// What the owner did with the timer elsewhere in the app. False: the core hasn't heard it.
    func share(_ timer: LakeDay.Focus.Session) async -> Bool {
        guard let next = try? await client.lake(.timer(timer)) else { return false }
        show(next)
        return true
    }

    private func show(_ next: LakeDay) {
        if let timer = next.focus.session { onTimer(timer) }
        let time = now().timeIntervalSince1970
        // One that was stopped early was not over yet.
        if let until = day?.focus.until, until <= time, next.focus.until == nil { finished += 1 }
        if next != day { day = next }
        alarm?.cancel()
        alarm = nil
        guard let until = next.focus.until else { return }
        alarm = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, until - time + 1)))
            guard !Task.isCancelled else { return }
            await self?.load()
        }
    }
}

/// What the page says about Focus together.
enum FocusWords {
    static let lengths = [15, 25, 50, 90]

    static func left(until: Double, now: Date, agentName: String) -> String {
        let seconds = until - now.timeIntervalSince1970
        return "\(agentName) is reading beside you while you work. " + (seconds > 60 ? "\(Int((seconds / 60).rounded(.up))) minutes left." : "Less than a minute left.")
    }

    static func resting(_ focus: LakeDay.Focus, agentName: String) -> String {
        let run = focus.days == 1 ? "one day" : "\(focus.days) days"
        let so = focus.today > 0 ? "Done for today: \(run)." : focus.days > 0 ? "So far: \(run)." : "\(agentName) reads quietly beside you while you work."
        guard let next = focus.next else { return so }
        return so + " “\(next.name)” comes after \(next.days) days. They add up, and a day off costs nothing."
    }
}
