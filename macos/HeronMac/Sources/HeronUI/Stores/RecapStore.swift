import Foundation
import Observation
import HeronCore

/// One thing that waits for the owner's answer, as it was when it was put in front of them.
public enum WaitingCard: Equatable, Sendable {
    case live(ApprovalRequest)
    case parked(ParkedApproval)
}

/// "While you were away" and the year in numbers. It tells the core when the owner is really using Heron, so the core
/// knows what they have missed, and it opens the recap when they come back.
@MainActor
@Observable
public final class RecapStore {
    /// Someone who has not touched the Mac for this long is not there, even with Heron in front.
    static let idleSeconds: TimeInterval = 120
    /// The core asks for the same before it calls a recap worth showing.
    static let awaySeconds: TimeInterval = 30 * 60

    public let client: any CoreClientProtocol
    /// What the owner has not read yet. Until it is closed the core is not told that they are here, so nothing is lost.
    public private(set) var recap: Recap?
    /// The recap covers the window.
    public private(set) var isOpen = false
    /// How many pieces of work have been told so far.
    public private(set) var told = 0

    public enum Answering: Equatable, Sendable { case reading, sending, answered }
    /// The card the owner is reading. It changes only when they ask for the next one: a card that changed by itself could take
    /// a click meant for the last one.
    public private(set) var card: WaitingCard?
    public private(set) var answering: Answering = .reading

    public private(set) var year: RecapYear?
    public private(set) var yearState: LoadState = .idle
    public private(set) var estimateError: String?
    public var showsYear = false

    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var lastHere: Date?
    @ObservationIgnored private var isAsking = false

    public init(client: any CoreClientProtocol, now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.client = client
        self.now = now
        self.calendar = RecapWords.gregorian(calendar)
    }

    // MARK: While you were away

    /// Called about once a minute, and when Heron comes to the front.
    /// - Parameters:
    ///   - active: Heron is the app in front.
    ///   - idle: seconds since the owner last touched this Mac.
    ///   - mayOpen: nothing else has the owner's attention, and they want the recap to open on its own.
    public func beat(active: Bool, idle: TimeInterval, mayOpen: Bool) async {
        guard active, idle < Self.idleSeconds, !isAsking, recap == nil else { return }
        isAsking = true
        defer { isAsking = false }
        do {
            // Ask before saying "here", which would make the core forget since when the owner was gone.
            if lastHere.map({ now().timeIntervalSince($0) >= Self.awaySeconds }) ?? true {
                let next = try JSONDecoder().decode(Recap.self, from: try await client.recap(.recap))
                if next.show {
                    recap = next
                    if mayOpen { open() }
                    return
                }
            }
            _ = try await client.recap(.seen(until: nil))
            lastHere = now()
        } catch {
            // The core may be starting. The next beat tries again.
        }
    }

    /// Opened by hand. It shows what is there, also after a short absence.
    public func openNow() async {
        guard !isOpen else { return }
        // More may have ended since the row on Today appeared.
        if let data = try? await client.recap(.recap), let next = try? JSONDecoder().decode(Recap.self, from: data) { recap = next }
        if recap != nil { open() }
    }

    private func open() {
        told = 0
        card = nil
        answering = .reading
        isOpen = true
    }

    /// The next piece of work has its moment.
    public func tellNext() { told = min(told + 1, recap?.items.count ?? 0) }
    public func tellAll() { told = recap?.items.count ?? 0 }
    public func replay() { told = 0 }
    public var isTelling: Bool { told < (recap?.items.count ?? 0) }

    // MARK: What waits

    /// Puts the first thing that waits in front of the owner. Only a button calls this.
    public func showNext(from approvals: ApprovalsStore) {
        guard answering != .sending else { return }
        card = approvals.live.first.map(WaitingCard.live) ?? approvals.parked.first.map(WaitingCard.parked)
        answering = .reading
    }

    /// Whether the card still waits, exactly as it is shown.
    public func stands(in approvals: ApprovalsStore) -> Bool {
        switch card {
        case .live(let request): approvals.live.contains(request)
        case .parked(let item): approvals.parked.contains(item)
        case nil: false
        }
    }

    /// Answers the card that is shown, once, and only while it still waits as shown.
    public func answer(live decision: ApprovalDecision, in approvals: ApprovalsStore) async {
        guard case .live(let request) = card, answering == .reading, stands(in: approvals) else { return }
        answering = .sending
        await approvals.answer(request, decision)
        answering = approvals.live.contains { $0.id == request.id } ? .reading : .answered
    }

    public func answer(parked action: ParkedAction, in approvals: ApprovalsStore) async {
        guard case .parked(let item) = card, answering == .reading, stands(in: approvals) else { return }
        answering = .sending
        await approvals.answerParked(item, action)
        answering = approvals.parked.contains { $0.id == item.id } ? .reading : .answered
    }

    /// Read. What ended after it was made comes in the next one.
    public func close() async {
        isOpen = false
        guard let read = recap else { return }
        recap = nil
        lastHere = now()
        _ = try? await client.recap(.seen(until: read.until))
    }

    // MARK: The year

    public var thisYear: Int { calendar.component(.year, from: now()) }
    /// In January the year worth looking back on is the last one.
    var latestYear: Int { calendar.component(.month, from: now()) == 1 ? thisYear - 1 : thisYear }

    public func loadYear(_ wanted: Int? = nil) async {
        let wanted = wanted ?? year?.year ?? latestYear
        if year?.year != wanted { yearState = .loading }
        do {
            year = try JSONDecoder().decode(RecapYear.self, from: try await client.recap(.year(wanted)))
            yearState = .loaded
        } catch {
            yearState = .after(error)
        }
    }

    public func estimate(_ minutes: Int, for agent: String) async {
        do {
            _ = try await client.recap(.estimate(agent: agent, minutes: minutes))
            estimateError = nil
            await loadYear()
        } catch {
            if !calledOff(error) { estimateError = describe(error) }
        }
    }
}

/// The recap's words and numbers.
enum RecapWords {
    static func headline(_ recap: Recap) -> String {
        switch (recap.finished, recap.failed) {
        case (0, 0): "Nothing ended while you were away"
        case (let done, 0): "\(jobs(done)) finished while you were away"
        case (0, let failed): "\(jobs(failed)) didn't work out while you were away"
        case (let done, let failed): "\(jobs(done)) finished and \(failed) didn't work out"
        }
    }

    static func jobs(_ n: Int) -> String { n == 1 ? "1 job" : "\(n) jobs" }

    /// "45 s", "12 min", "3 h 20 min".
    static func time(_ seconds: Int) -> String {
        if seconds < 60 { return "\(max(0, seconds)) s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// Hours for the year's picture, rounded down so that it never claims more than there was.
    static func hours(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        return minutes / 60 == 1 ? "1 hour" : "\(minutes / 60) hours"
    }

    /// What one piece of work came to, under its title.
    static func line(_ item: Recap.Item) -> String {
        var parts: [String] = item.ok ? [] : ["Didn't work out"]
        if item.notDone > 0 { parts.append(item.notDone == 1 ? "1 step not done" : "\(item.notDone) steps not done") }
        if item.workedSeconds > 0 { parts.append("Worked \(time(item.workedSeconds))") }
        return (parts + item.facts).joined(separator: " · ")
    }

    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    /// The month with the most jobs. nil when nothing was counted, or when only one month was.
    static func busiest(_ year: RecapYear) -> String? {
        guard year.months.filter({ $0 > 0 }).count > 1, let most = year.months.max(), let i = year.months.firstIndex(of: most), i < months.count else { return nil }
        return months[i]
    }

    /// Set when the counting began after January, so that empty months are not read as idle ones.
    /// The core counts Gregorian years and months, whatever calendar this Mac shows.
    static func gregorian(_ local: Calendar) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = local.timeZone
        return calendar
    }

    static func countingSince(_ year: RecapYear, calendar: Calendar = .current) -> String? {
        guard let since = year.since else { return nil }
        let month = gregorian(calendar).component(.month, from: Date(timeIntervalSince1970: TimeInterval(since)))
        return month > 1 ? "Counted since \(months[month - 1])" : nil
    }
}
