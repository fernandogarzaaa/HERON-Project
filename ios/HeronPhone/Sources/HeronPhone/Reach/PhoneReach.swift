import Foundation
import Observation

/// Whether iOS lets the app use something.
public enum Access: Equatable, Sendable { case yes, no, notAsked }

/// What this phone knows. Behind a protocol, so the rules are tested without anybody's data.
@MainActor
public protocol PhoneData: AnyObject {
    func access(_ kind: ReachKind) -> Access
    /// Brings up what iOS asks, if it still has to. True when the app may.
    func allow(_ kind: ReachKind) async -> Bool
    func events(from: Date, to: Date) async throws -> [Entry]
    func reminders() async throws -> [Entry]
    /// The part of town and nothing finer.
    func here() async throws -> Spot
    func find(_ place: String) async throws -> [Spot]
    /// Where it was added, for the owner to find it.
    func add(event: Addition) throws -> String
    func add(reminder: Addition) throws -> String
    /// Opens the contacts. Nil when the owner picks nobody.
    func pick() async -> Person?
}

/// Answers what agents ask of this phone, and holds the owner's switches. A switch counts for one computer.
@MainActor
@Observable
public final class PhoneReach {
    /// What is on screen for the owner to answer.
    public enum Question: Equatable, Sendable {
        /// Whether a kind may be used at all. `readers` are the companies it would go to.
        case use(ReachKind, readers: String)
        /// iOS asks after this.
        case next(ReachKind)
        /// Who somebody is.
        case person(String)
        /// A job at a place, to check and save.
        case job(PlaceJob)
    }
    public enum Reply: Sendable {
        case yes, no, save(PlaceJob)
        /// The app went out of sight before the owner answered. That is no "no".
        case gone
    }

    public private(set) var question: Question?
    /// Changes with each switch, so the screens read them again.
    private var changes = 0

    @ObservationIgnored let data: any PhoneData
    public let places: PlaceJobs
    @ObservationIgnored private let settings: UserDefaults
    @ObservationIgnored private var reply: CheckedContinuation<Reply, Never>?
    /// Questions wait for each other, so none replaces one the owner is reading.
    @ObservationIgnored private var last: Task<Void, Never>?
    /// The questions somebody still waits for, and the one being answered.
    @ObservationIgnored private var pending: Set<String> = []
    @ObservationIgnored private var now: String?

    public init(data: any PhoneData, places: PlaceJobs, settings: UserDefaults = .standard) { (self.data, self.places, self.settings) = (data, places, settings) }

    // MARK: Switches

    private func on(_ computer: String) -> Set<String> { Set(settings.stringArray(forKey: PlaceJobs.switchKey(computer)) ?? []) }
    private func offered(_ computer: String) -> Set<String> { Set(settings.stringArray(forKey: "reach-offered-\(computer)") ?? []) }

    /// Whether the owner switched it on for this computer. iOS may still be in the way: see `isBlocked`.
    public func isOn(_ kind: ReachKind, for computer: String) -> Bool {
        _ = changes
        return on(computer).contains(kind.rawValue)
    }

    /// Switched on here, and refused by iOS. For places also when iOS allowed Always once and doesn't any more.
    func switchAccess(_ kind: ReachKind, for computer: String) -> Access? {
        guard isOn(kind, for: computer) else { return nil }
        let access = data.access(kind)
        if kind == .places, access != .yes, !places.jobs(for: computer).isEmpty { return .no }
        return access
    }

    public func isBlocked(_ kind: ReachKind, for computer: String) -> Bool {
        switchAccess(kind, for: computer) == .no
    }

    private func set(_ kind: ReachKind, _ value: Bool, for computer: String) {
        var now = on(computer)
        if value { now.insert(kind.rawValue) } else { now.remove(kind.rawValue) }
        settings.set(now.sorted(), forKey: PlaceJobs.switchKey(computer))
        settings.set(offered(computer).union([kind.rawValue]).sorted(), forKey: "reach-offered-\(computer)")
        changes += 1
    }

    /// Asks the owner, then iOS. True when it may be used from now on.
    @discardableResult
    public func turnOn(_ kind: ReachKind, for computer: String, readers: [String]) async -> Bool {
        switch await ask(.use(kind, readers: Self.list(readers))) {
        case .yes, .save: break
        case .no:
            set(kind, false, for: computer)
            return false
        case .gone: return false
        }
        if kind.next != nil, data.access(kind) == .notAsked { _ = await ask(.next(kind)) }
        let may = await data.allow(kind)
        // Kept on when iOS says no, so the page can say what is in the way.
        set(kind, true, for: computer)
        return may
    }

    /// Off at once. Switching places off forgets them.
    public func turnOff(_ kind: ReachKind, for computer: String) {
        set(kind, false, for: computer)
        if kind == .places { places.forget(computer: computer) }
    }

    /// Nothing of a computer that is no longer paired stays.
    func forget(_ computer: String) {
        settings.removeObject(forKey: PlaceJobs.switchKey(computer))
        settings.removeObject(forKey: "reach-offered-\(computer)")
        places.forget(computer: computer)
        changes += 1
    }

    /// The same computer, paired again under a new id: what the owner allowed it, and its jobs, stay with it.
    func move(from old: String, to new: String) {
        for (was, now) in [(PlaceJobs.switchKey(old), PlaceJobs.switchKey(new)), ("reach-offered-\(old)", "reach-offered-\(new)")] {
            if let kept = settings.stringArray(forKey: was) { settings.set(kept, forKey: now) }
            settings.removeObject(forKey: was)
        }
        places.move(from: old, to: new)
        changes += 1
    }

    static func list(_ readers: [String]) -> String { readers.formatted(.list(type: .and)) }

    // MARK: On screen

    private func ask(_ new: Question) async -> Reply {
        await withCheckedContinuation { waiting in
            reply?.resume(returning: .gone)
            (reply, question) = (waiting, new)
        }
    }

    public func answer(_ said: Reply) {
        let waiting = reply
        (reply, question) = (nil, nil)
        waiting?.resume(returning: said)
    }

    /// The app goes out of sight or to another computer: whatever is on screen counts as no answer.
    func hangUp() {
        pending = []
        answer(.gone)
    }

    /// Nobody waits for this answer any more: nothing is asked, read or added for it.
    func takeBack(_ id: String) {
        guard pending.remove(id) != nil, now == id else { return }
        answer(.gone)
    }

    // MARK: What agents ask

    /// Answer a question from `computer`. Nothing is read before the switch, and iOS, say yes.
    func take(_ asked: PhoneAsk, from computer: String, readers: [String], mayTalk: Bool, say: @escaping (PhoneAnswer) async -> Void) {
        let before = last, queued = !pending.isEmpty
        pending.insert(asked.id)
        last = Task { [weak self] in
            if queued { await say(.asking(asked.id)) }
            await before?.value
            guard let self, self.pending.contains(asked.id) else { return }
            self.now = asked.id
            defer {
                self.now = nil
                self.pending.remove(asked.id)
            }
            do {
                let text = try await self.look(asked, computer, readers, mayTalk) { await say(.asking(asked.id)) }
                // Taken back or switched off meanwhile: it stays here.
                guard self.pending.contains(asked.id), let kind = asked.kind, self.isOn(kind, for: computer) else { throw PhoneAnswer.Why.off }
                await say(.done(asked.id, text))
            } catch { await say(.no(asked.id, error as? PhoneAnswer.Why ?? .failed)) }
        }
    }

    private func look(_ asked: PhoneAsk, _ computer: String, _ readers: [String], _ mayTalk: Bool, wait: () async -> Void) async throws -> String {
        guard let kind = asked.kind else { throw PhoneAnswer.Why.failed }
        guard mayTalk else { throw PhoneAnswer.Why.off }
        if !isOn(kind, for: computer) {
            // Offered once, when it is first needed. After that only the owner brings it up, in Settings.
            guard !offered(computer).contains(kind.rawValue) else { throw PhoneAnswer.Why.off }
            await wait()
            guard await turnOn(kind, for: computer, readers: readers) else { throw isOn(kind, for: computer) ? PhoneAnswer.Why.blocked : .off }
        }
        if kind != .places, data.access(kind) != .yes {
            await wait()
            guard await data.allow(kind) else { throw PhoneAnswer.Why.blocked }
        }
        guard pending.contains(asked.id) else { throw PhoneAnswer.Why.off }
        switch asked.what {
        case "calendar": return try await events(asked)
        case "reminders": return ReachWords.list(try await data.reminders(), none: "There are no open reminders.")
        case "place": return ReachWords.here(try await data.here())
        case "person":
            await wait()
            guard case .yes = await ask(.person(asked.name ?? "")), let person = await data.pick() else { throw PhoneAnswer.Why.off }
            return ReachWords.person(person)
        case "add_event":
            guard let start = PhoneTime(asked.from) else { throw PhoneAnswer.Why.failed }
            return try data.add(event: Addition(title: asked.title ?? "", notes: asked.notes, start: start, end: PhoneTime(asked.to), place: asked.place))
        case "add_reminder":
            var new = Addition(title: asked.title ?? "", notes: asked.notes, start: PhoneTime(asked.from))
            if let when = asked.when { new.ring = .init(spot: try await spot(asked.place ?? "", computer), leaving: when == "leaving") }
            // Finding the place took a moment.
            guard pending.contains(asked.id) else { throw PhoneAnswer.Why.off }
            return try data.add(reminder: new)
        case "place_job": return try await propose(asked, computer, wait: wait)
        default: throw PhoneAnswer.Why.failed
        }
    }

    private func events(_ asked: PhoneAsk) async throws -> String {
        let day = Calendar.current
        let from = day.startOfDay(for: PhoneTime(asked.from)?.date ?? .now)
        let lastDay = day.startOfDay(for: PhoneTime(asked.to)?.date ?? day.date(byAdding: .day, value: 7, to: from) ?? from)
        guard lastDay >= from, let longest = day.date(byAdding: .day, value: 62, to: from), let to = day.date(byAdding: .day, value: 1, to: min(lastDay, longest)) else { throw PhoneAnswer.Why.failed }
        return ReachWords.list(try await data.events(from: from, to: to), none: "The calendar on the iPhone is empty for those days.")
    }

    /// One of the owner's own places by its name, or the first that Apple Maps finds.
    private func spot(_ words: String, _ computer: String) async throws -> Spot {
        if let own = places.jobs(for: computer).first(where: { $0.spot.name.localizedCaseInsensitiveCompare(words) == .orderedSame }) { return own.spot }
        guard let found = try await data.find(words).first else { throw PhoneAnswer.Why.unknown }
        return found
    }

    private func propose(_ asked: PhoneAsk, _ computer: String, wait: () async -> Void) async throws -> String {
        // A place that isn't found opens too: the owner can look for it there.
        let found = try? await spot(asked.place ?? "", computer)
        let draft = PlaceJob(computer: computer, agent: asked.agent ?? "heron", spot: found ?? Spot(name: asked.place ?? "", address: "", latitude: 0, longitude: 0), leaving: asked.when == "leaving", words: asked.title ?? "", outside: asked.outside ?? false)
        await wait()
        guard pending.contains(asked.id) else { throw PhoneAnswer.Why.off }
        guard case .save(let job) = await ask(.job(draft)) else { return "The owner looked at it and did not save it. Nothing will start." }
        switch await places.save(job) {
        case .yes: return "The owner saved it. It starts on \(job.leaving ? "leaving" : "arriving at") the place, with the words the owner saved."
        case .notYet: return "The owner saved it, but it can't start yet: iOS doesn't let the app notice places while it is closed. Tell the owner to open the iPhone's Settings, then this app, and set Location to Always with Precise Location on. It works by itself after that."
        case .no, .notKept: throw PhoneAnswer.Why.failed
        }
    }
}
