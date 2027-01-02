import Foundation
import Observation
import HeronCore

// MARK: Today

/// The Today screen's data and the sentences built from it. The summary sentence comes from counts in
/// `/api/today`, never from the model.
@MainActor
@Observable
public final class TodayStore {
    public let client: any CoreClientProtocol
    public private(set) var summary: TodaySummary?
    public private(set) var loadState: LoadState = .idle

    /// The first name from the Mac's full name; empty when unknown.
    public var userFirstName: String

    public init(client: any CoreClientProtocol, userFirstName: String? = nil) {
        self.client = client
        self.userFirstName = userFirstName ?? Self.systemFirstName()
    }

    public static func systemFirstName() -> String {
        NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
    }

    public func load() async {
        loadState = .loading
        do { summary = try await client.today(); loadState = .loaded } catch { loadState = .after(error) }
    }

    /// The prompt "Prep my day" sends (heron-mac-visual.md, D6).
    public static let prepPrompt = "Prep my day. Look at today's calendar, my open and overdue tasks, and anything waiting for me in the inbox. Then give me: the three things that matter most today and why, a suggested order for the day around my events, and anything I should prepare before a meeting. Keep it short. Where it would help, draft replies to emails that need one and add tasks for things I should do, but ask me before saving any of them. Never send, delete or schedule anything."

    /// "Prep · Tue 18 Nov".
    public static func prepTitle(now: Date) -> String { "Prep · " + format("EEE d MMM", now) }

    public func greeting(now: Date, calendar: Calendar = .current) -> String {
        let hour = calendar.component(.hour, from: now)
        let part = hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        return userFirstName.isEmpty ? "\(part)." : "\(part), \(userFirstName)."
    }

    /// "Tuesday 18 November. Three events, two tasks due, and one thing waiting for you."
    /// `waiting` is what the page itself lists: the summary may be older than that list, and doesn't count what is asked right now.
    public func subtitle(now: Date, waiting: Int? = nil) -> String {
        guard let s = summary else { return Self.format("EEEE d MMMM", now) + "." }
        return Self.format("EEEE d MMMM", now) + ". " + Self.summarySentence(events: s.events.count, dueTasks: s.dueTasks.count, waiting: waiting ?? s.waiting)
    }

    static func summarySentence(events: Int, dueTasks: Int, waiting: Int) -> String {
        var parts: [String] = []
        if events > 0 { parts.append("\(words(events)) event\(events == 1 ? "" : "s")") }
        if dueTasks > 0 { parts.append("\(words(dueTasks)) task\(dueTasks == 1 ? "" : "s") due") }
        if waiting > 0 { parts.append("\(words(waiting)) \(waiting == 1 ? "thing" : "things") waiting for you") }
        let joined: String
        switch parts.count {
        case 0: return "Nothing on the calendar, nothing due, and nothing waiting for you."
        case 1: joined = parts[0]
        case 2: joined = parts[0] + " and " + parts[1]
        default: joined = parts.dropLast().joined(separator: ", ") + ", and " + parts.last!
        }
        return joined.prefix(1).uppercased() + joined.dropFirst() + "."
    }

    private static func words(_ n: Int) -> String {
        let w = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return n < w.count ? w[n] : String(n)
    }

    static func format(_ pattern: String, _ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = pattern
        return f.string(from: date)
    }
}

// MARK: Inbox

/// One Inbox destination fed by three sources: parked approvals (the Approvals store), suggestions and
/// delivered items.
@MainActor
@Observable
public final class InboxStore {
    public enum Filter: String, CaseIterable, Sendable { case all = "All", waiting = "Waiting", delivered = "Delivered" }
    public enum Selection: Hashable, Sendable {
        case parked(Int), suggestion(Int), delivered(Int), live(String), followUp(String), habit(String)
    }

    public let client: any CoreClientProtocol
    public let approvals: ApprovalsStore
    public private(set) var items: [InboxItem] = []
    public private(set) var suggestions: [Suggestion] = []
    private(set) var habits: [HabitProposal] = []
    private var habitReadFailed = false
    var habitError: String? {
        if case .uncertain = habitResult { return "Couldn’t verify your choice. Check Schedules before trying again." }
        return habitReadFailed ? "Couldn’t refresh schedule suggestions." : nil
    }
    private(set) var answeringHabit: String?
    private var habitRead: UUID?
    private enum HabitResult { case saved(Int, String), dismissed, uncertain }
    private var habitResult: HabitResult?
    /// Why the last answer to a suggestion did not go through.
    public private(set) var answerError: String?
    /// Why "Mark all as read" did not go through.
    public private(set) var readError: String?
    public var filter: Filter = .all
    public var selection: Selection?
    public var byDecision = false
    public private(set) var loadState: LoadState = .idle

    public init(client: any CoreClientProtocol, approvals: ApprovalsStore) {
        self.client = client
        self.approvals = approvals
    }

    public var unreadCount: Int { items.filter { !$0.read }.count + suggestions.filter { $0.status == "new" }.count }
    private static func isOpen(_ s: Suggestion) -> Bool { ["new", "prepared", "waiting"].contains(s.status) }
    /// What Heron can still do. The rest of `suggestions` was started and waits for an approval.
    public var offers: [Suggestion] { suggestions.filter { !$0.isWaiting } }
    public var waitingWork: [Suggestion] { suggestions.filter(\.isWaiting) }
    public var showsWaiting: Bool { filter != .delivered }
    public var showsDelivered: Bool { filter != .waiting }
    public var isEmpty: Bool { approvals.waitingCount == 0 && suggestions.isEmpty && habits.isEmpty && items.isEmpty }

    /// Everything was read, and there is nothing in it.
    public var hasNothing: Bool { isEmpty && !loadState.isLoading && loadState.failureText == nil }

    public func load() async {
        loadState = .loading
        async let suggestionsFromHabits: Void = loadHabits()
        await approvals.load()
        do {
            items = try await client.inbox()
            suggestions = try await client.suggestions().filter(Self.isOpen)
            loadState = .loaded
        } catch { loadState = .after(error) }
        await suggestionsFromHabits
    }

    var habitBusy: Bool { habitRead != nil || answeringHabit != nil }
    var savedHabitScheduleID: Int? {
        if case .saved(let id, _) = habitResult { return id }
        return nil
    }

    var habitDismissed: Bool {
        if case .dismissed = habitResult { return true }
        return false
    }

    func isSavedHabit(_ job: ScheduleItem) -> Bool {
        guard case .saved(let id, let prompt) = habitResult else { return false }
        return !job.enabled && job.page == nil && job.id == id && job.prompt == prompt
    }

    func loadHabits() async {
        guard answeringHabit == nil else { return }
        habitResult = nil
        habitReadFailed = false
        await refreshHabits()
    }

    func refreshHabits(removing answered: String? = nil) async {
        let request = UUID()
        habitRead = request
        do {
            let open = try await client.habits()
            guard request == habitRead else { return }
            habitReadFailed = false
            habits = open.filter { $0.id != answered }
        } catch {
            guard request == habitRead else { return }
            habits = []
            habitReadFailed = true
        }
        habitRead = nil
        if case .habit(let id) = selection, !habits.contains(where: { $0.id == id }) { selection = nil }
    }

    func answerHabit(_ proposal: HabitProposal, _ answer: HabitAnswer) async {
        guard !habitBusy, showsDelivered, selection == .habit(proposal.id), habits.contains(proposal) else { return }
        answeringHabit = proposal.id
        defer { answeringHabit = nil }
        habitReadFailed = false
        habitResult = nil
        do {
            if let id = try await client.answerHabit(proposal, answer) {
                habitResult = .saved(id, proposal.prompt)
            } else {
                habitResult = .dismissed
            }
            habits.removeAll { $0.id == proposal.id }
            if selection == .habit(proposal.id) { selection = nil }
            await refreshHabits(removing: proposal.id)
        } catch {
            habitResult = .uncertain
            await refreshHabits()
        }
    }

    public func markAllRead() async {
        do {
            try await client.markInboxRead()
            items = items.map { var i = $0; i.read = true; return i }
            readError = nil
        } catch { readError = "Nothing was marked as read. \(describe(error))" }
    }

    /// Accepting returns the tainted conversation the core opened for the suggestion, or nil. A suggestion whose
    /// answer did not go through stays in the list, with the reason; one that is gone or already answered leaves it.
    @discardableResult
    public func answer(_ s: Suggestion, _ answer: SuggestionAnswer) async -> String? {
        do {
            let session = try await client.answerSuggestion(id: s.id, answer: answer)
            answerError = nil
            // A "don't suggest this again" may take others down with it.
            if answer == .neverSource || answer == .neverKind { await loadSuggestions() }
            suggestions.removeAll { $0.id == s.id }
            return session
        } catch {
            answerError = describe(error)
            await loadSuggestions()
            return nil
        }
    }

    /// The suggestions alone: a new one was announced, or an answer changed more than one.
    public func loadSuggestions() async {
        guard let all = try? await client.suggestions() else { return }
        suggestions = all.filter(Self.isOpen)
    }
}

// MARK: Memory

@MainActor
@Observable
public final class MemoryStore {
    public enum Filter: String, CaseIterable, Sendable {
        case all = "All", toCheck = "To check", aboutMe = "About me", people = "People", projects = "Projects", preferences = "Preferences"
    }

    public let client: any CoreClientProtocol
    public private(set) var memories: [Memory] = []
    public var filter: Filter = .all
    public var query = ""
    public private(set) var loadState: LoadState = .idle
    /// The memory just forgotten, so the view can offer Undo for 5 seconds.
    public private(set) var lastForgotten: Memory?
    @ObservationIgnored private var memoryLoad = 0
    /// Counts failed Undos, so each one gives the owner another few seconds to press it again.
    public private(set) var failedUndos = 0
    /// Why the last change failed, shown on the Memory screen until the next one succeeds.
    public private(set) var actionError: String?

    public init(client: any CoreClientProtocol) { self.client = client }

    public func load() async {
        loadState = .loading
        memoryLoad += 1
        let generation = memoryLoad
        memories.removeAll { $0.hasExpired }
        do {
            let rows = try await client.memories(query: query.isEmpty ? nil : query)
            guard generation == memoryLoad else { return }
            memories = rows.filter { !$0.hasExpired }
            loadState = .loaded
        } catch {
            guard generation == memoryLoad else { return }
            loadState = .after(error)
        }
    }

    public var visible: [Memory] {
        memories.filter { m in
            guard !m.hasExpired else { return false }
            return switch filter {
            case .all: true
            case .toCheck: !m.confirmed
            case .aboutMe: m.kind == "fact"
            case .people: m.kind == "person"
            case .projects: m.kind == "project"
            case .preferences: m.kind == "preference"
            }
        }
    }
    public var toCheck: [Memory] { visible.filter { !$0.confirmed } }
    public var confirmed: [Memory] { visible.filter { $0.confirmed } }
    public var unconfirmedCount: Int { memories.filter { !$0.confirmed }.count }
    public var isFirstUse: Bool { memories.isEmpty && query.isEmpty && loadState == .loaded }
    public var noResults: Bool { visible.isEmpty && !query.isEmpty && loadState == .loaded }

    public func confirm(_ m: Memory) async {
        do {
            try await client.confirmMemory(id: m.id, content: m.content)
            await load()
            actionError = nil
        } catch { actionError = "That memory isn't confirmed yet. \(describe(error))" }
    }

    public func forget(_ m: Memory) async {
        do {
            try await client.deleteMemory(id: m.id)
            memories.removeAll { $0.id == m.id }
            lastForgotten = m
            actionError = nil
            await load()
        } catch { actionError = "That memory is still saved. \(describe(error))" }
    }

    public func applied(_ action: MemoryChange, to memory: Memory) async {
        if action == .forget {
            memories.removeAll { $0.id == memory.id }
            lastForgotten = memory
        }
        actionError = nil
        await load()
    }

    public func undoForget() async {
        guard let m = lastForgotten else { return }
        do {
            try await client.restoreMemory(id: m.id)
            if lastForgotten?.id == m.id { lastForgotten = nil }
            actionError = nil
        } catch {
            failedUndos += 1
            actionError = "Couldn't restore that memory. \(describe(error))"
        }
        await load()
    }

    public func clearUndo() { lastForgotten = nil }

    func canSaveEdit(_ original: Memory) -> Bool {
        loadState == .loaded && visible.contains { $0.canApplyEdit(from: original) }
    }

    /// New wording through `POST /api/memories/{id}/revise`: the old wording is kept as history, and a memory
    /// still waiting for the owner keeps waiting, with its source. A failure is kept in `actionError`.
    @discardableResult
    public func edit(_ m: Memory, content: String) async -> Bool {
        guard canSaveEdit(m) else {
            actionError = "This memory changed. Review it before saving."
            return false
        }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3 else {
            actionError = "Enter at least three characters."
            return false
        }
        actionError = nil
        guard text != m.content else { return true }
        do {
            _ = try await client.reviseMemory(id: m.id, content: text)
            await load()
            return true
        } catch {
            actionError = "Couldn't save the edit. \(describe(error))"
            return false
        }
    }

    /// The core puts back the row it just deleted, with its dates, uses and history. One it no longer has (the core
    /// restarted) is saved again with its source and standing, so a fact still waiting for the owner keeps waiting.


    public func add(_ content: String, kind: String = "fact") async {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3 else { return }
        do {
            _ = try await client.addMemory(content: text, kind: kind)
            actionError = nil
        } catch { actionError = "Couldn't save that memory. \(describe(error))" }
        await load()
    }

    public func clearSearch() async { query = ""; await load() }
}

// MARK: Tasks

public enum DueTag: Equatable, Sendable {
    case overdue, today, weekday(String), none

    /// `due` is the core's `YYYY-MM-DD` (or longer) string.
    public static func make(due: String?, now: Date, calendar: Calendar = .current) -> DueTag {
        guard let due, due.count >= 10 else { return .none }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = calendar.timeZone
        guard let day = f.date(from: String(due.prefix(10))) else { return .none }
        let a = calendar.startOfDay(for: day), b = calendar.startOfDay(for: now)
        if a < b { return .overdue }
        if a == b { return .today }
        let out = DateFormatter()
        out.locale = Locale(identifier: "en_US_POSIX")
        out.dateFormat = "EEE"
        out.timeZone = calendar.timeZone
        return .weekday(out.string(from: day))
    }

    public var title: String {
        switch self {
        case .overdue: "Overdue"
        case .today: "Today"
        case .weekday(let d): d
        case .none: "No date"
        }
    }
}

@MainActor
@Observable
public final class TasksStore {
    public let client: any CoreClientProtocol
    public private(set) var tasks: [TaskItem] = []
    public private(set) var loadState: LoadState = .idle
    /// Why the last change failed, shown on the Tasks screen until the next one succeeds.
    public private(set) var actionError: String?
    public var newTitle = ""
    @ObservationIgnored private let now: () -> Date

    public init(client: any CoreClientProtocol, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.now = now
    }

    public var yours: [TaskItem] { tasks.filter { $0.status == "open" && $0.owner != "heron" } }
    public var heronDoing: [TaskItem] { tasks.filter { $0.status == "open" && $0.owner == "heron" } }
    /// Done in the last 7 days. A task with no completion time (the core doesn't send one yet) counts.
    public var doneThisWeek: [TaskItem] {
        tasks.filter { $0.status == "done" && ($0.completedAt.map { now().timeIntervalSince($0) < 7 * 86_400 } ?? true) }
    }
    public var openCount: Int { yours.count }

    public func load() async {
        loadState = .loading
        do { tasks = try await client.tasks(); loadState = .loaded } catch { loadState = .after(error) }
    }

    /// Titles on their way to the core, so a second Return doesn't add the same task again.
    @ObservationIgnored private var adding: Set<String> = []

    public func add(due: String? = nil) async {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, adding.insert(title).inserted else { return }
        defer { adding.remove(title) }
        do {
            _ = try await client.addTask(title: title, due: due)
            // Something typed meanwhile stays.
            if newTitle.trimmingCharacters(in: .whitespacesAndNewlines) == title { newTitle = "" }
            actionError = nil
        } catch { actionError = "That task wasn't added. \(describe(error))" }
        await load()
    }

    /// False when the core did not save the change.
    @discardableResult
    public func toggle(_ task: TaskItem) async -> Bool {
        do {
            try await client.setTaskDone(id: task.id, done: task.status != "done")
            actionError = nil
        } catch { actionError = "“\(task.title)” didn't change. \(describe(error))" }
        let saved = actionError == nil
        await load()
        return saved
    }
}

// MARK: Schedules

@MainActor
@Observable
public final class SchedulesStore {
    public let client: any CoreClientProtocol
    public private(set) var schedules: [ScheduleItem] = []
    /// Why the last Run now, Pause or Turn on failed, shown on the Schedules screen until the next one succeeds.
    public private(set) var actionError: String?
    public private(set) var loadState: LoadState = .idle

    public init(client: any CoreClientProtocol) { self.client = client }

    public var active: [ScheduleItem] { schedules.filter { $0.enabled && $0.page == nil } }
    public var held: [ScheduleItem] { schedules.filter { !$0.enabled && $0.page == nil } }
    /// Watched web pages, on or off: a finished one still shows what it saw.
    public var pages: [ScheduleItem] { schedules.filter { $0.page != nil } }

    public func load() async {
        loadState = .loading
        do { schedules = try await client.schedules(); loadState = .loaded } catch { loadState = .after(error) }
    }

    /// Recent runs per schedule, newest first, for Schedules › History.
    private var runs: [Int: [ScheduleRun]] = [:]
    private var historyErrors: [Int: String] = [:]
    /// The latest read of each schedule's runs that has not been answered yet.
    private var historyReads: [Int: UUID] = [:]
    public func historyError(for scheduleID: Int) -> String? { historyErrors[scheduleID] }
    public func isLoadingHistory(_ scheduleID: Int) -> Bool { historyReads[scheduleID] != nil }
    /// The schedule whose History is open.
    public var historyOpenID: Int?
    public static let historyLimit = 10

    public func history(for scheduleID: Int) -> [ScheduleRun] { runs[scheduleID] ?? [] }

    public func loadHistory(scheduleID: Int) async {
        let read = UUID()
        historyReads[scheduleID] = read
        do {
            let found = try await client.scheduleRuns(id: scheduleID, limit: Self.historyLimit)
            guard historyReads[scheduleID] == read else { return }
            runs[scheduleID] = found
            historyErrors[scheduleID] = nil
        } catch {
            guard historyReads[scheduleID] == read else { return }
            runs[scheduleID] = []
            if !calledOff(error) { historyErrors[scheduleID] = describe(error) }
        }
        historyReads[scheduleID] = nil
    }

    public func toggleHistory(_ s: ScheduleItem) async {
        if historyOpenID == s.id { historyOpenID = nil; return }
        historyOpenID = s.id
        await loadHistory(scheduleID: s.id)
    }

    /// The schedule whose dry run is open, and its report once it is in.
    public private(set) var dryRunOpenID: Int?
    public private(set) var dryRun: ScheduleDryRun?
    public private(set) var dryRunError: String?

    public func toggleDryRun(_ s: ScheduleItem) async {
        dryRun = nil
        dryRunError = nil
        if dryRunOpenID == s.id { dryRunOpenID = nil; return }
        dryRunOpenID = s.id
        do {
            let report = try await client.dryRunSchedule(id: s.id)
            // A slow answer for a panel that was closed, or moved to another schedule, is dropped.
            if dryRunOpenID == s.id { dryRun = report }
        } catch {
            if dryRunOpenID == s.id { dryRunError = describe(error) }
        }
    }

    /// The report in a sentence or two, for the top of the panel.
    public static func dryRunSummary(_ r: ScheduleDryRun) -> String {
        var parts: [String] = []
        if let at = r.endsAt, let why = r.ends { parts.append("Goes no further than \u{201C}\(at)\u{201D}. \(why)") }
        if r.wouldAsk > 0 { parts.append("\(r.wouldAsk) step\(r.wouldAsk == 1 ? " waits" : "s wait") for your approval.") }
        if r.wouldRefuse > 0 { parts.append("\(r.wouldRefuse) step\(r.wouldRefuse == 1 ? " is" : "s are") not allowed.") }
        if parts.isEmpty { parts.append("Every step could go ahead without asking you.") }
        if r.usesModel { parts.append("A real run also calls the AI model.") }
        return parts.joined(separator: " ")
    }

    public func runNow(_ s: ScheduleItem) async {
        do {
            try await client.runSchedule(id: s.id)
            actionError = nil
        } catch { actionError = "“\(s.name)” didn't start. \(describe(error))" }
        await load()
    }

    public func setEnabled(_ s: ScheduleItem, _ enabled: Bool) async {
        do {
            try await client.setScheduleEnabled(id: s.id, enabled: enabled)
            actionError = nil
        } catch { actionError = "“\(s.name)” is still \(enabled ? "off" : "on"). \(describe(error))" }
        await load()
    }

    public func remove(_ s: ScheduleItem) async {
        do {
            try await client.deleteSchedule(id: s.id)
            actionError = nil
        } catch { actionError = "“\(s.name)” is still there. \(describe(error))" }
        await load()
    }
}

// MARK: Runs

@MainActor
@Observable
public final class RunsStore {
    public let client: any CoreClientProtocol
    public private(set) var runs: [RunSummary] = []
    public var selectedID: String?
    public private(set) var loadState: LoadState = .idle
    private struct UndoAnswer { var message: String; var confirm: String? }
    /// What the last undo of each run came to. An answer is only ever shown with its own run.
    private var undoAnswers: [String: UndoAnswer] = [:]
    public var undoMessage: String? { selectedID.flatMap { undoAnswers[$0]?.message } }
    /// The confirmation a conflict returned, quoted back to restore that one file anyway.
    public var undoConfirm: String? { selectedID.flatMap { undoAnswers[$0]?.confirm } }
    /// What the selected run did to each file, from `GET /api/runs/{id}/diff`.
    public private(set) var diffs: [RunFileDiff] = []
    /// The run `diffs` belongs to, so a slow answer for an earlier selection is never shown.
    public private(set) var diffRunID: String?
    public private(set) var diffFailure: String?

    public init(client: any CoreClientProtocol) { self.client = client }

    public var selected: RunSummary? { runs.first { $0.id == selectedID } }
    /// What is being worked on now, the newest first. A run that waits for the owner's answer is under what needs them.
    public var running: [RunSummary] { runs.filter { $0.status == "running" }.sorted { $0.started > $1.started } }

    public func load() async {
        loadState = .loading
        do {
            runs = try await client.runs()
            loadState = .loaded
        } catch {
            loadState = .after(error)
        }
    }

    /// Load the selected run's file diffs. A run with no file edits, or a core without the route, shows none.
    public func loadDiff() async {
        guard let run = selected, !run.files.isEmpty else {
            diffs = []; diffRunID = selectedID; diffFailure = nil
            return
        }
        let id = run.id
        do {
            let loaded = try await client.runDiff(id: id)
            guard selectedID == id else { return }
            diffs = loaded; diffRunID = id; diffFailure = nil
        } catch {
            guard selectedID == id, !calledOff(error) else { return }
            diffs = []; diffRunID = id; diffFailure = describe(error)
        }
    }

    /// "+3 −1", or what kind of change it was when no lines are shown.
    public static func diffStat(_ d: RunFileDiff) -> String {
        switch d.status {
        case "unchanged": return "No change"
        case "created" where d.lines.isEmpty: return "Created"
        case "deleted" where d.lines.isEmpty: return "Deleted"
        default: return d.lines.isEmpty ? "Changed" : "+\(d.added) −\(d.removed)"
        }
    }

    /// Put the selected run's files back through `POST /api/runs/{id}/undo-files`.
    public func undo(restoreAnyway: Bool) async {
        guard let id = selectedID else { return }
        do {
            let result = try await client.undoRunFiles(id: id, restoreAnyway: restoreAnyway ? undoConfirm : nil)
            if let why = result.conflict {
                undoAnswers[id] = UndoAnswer(message: why, confirm: result.confirm)
            } else {
                undoAnswers[id] = UndoAnswer(message: result.undone.isEmpty ? "Nothing to put back." : "Restored \(result.undone.count) file\(result.undone.count == 1 ? "" : "s").")
            }
            await load()
            await loadDiff()
        } catch {
            undoAnswers[id] = UndoAnswer(message: describe(error), confirm: undoAnswers[id]?.confirm)
        }
    }
}

// MARK: Activity

@MainActor
@Observable
public final class ActivityStore {
    public enum Filter: String, CaseIterable, Sendable { case all = "All", runs = "Runs", changes = "Changes", refused = "Refused", network = "Network" }

    public let client: any CoreClientProtocol
    public private(set) var log = AuditLog(entries: [], intact: true)
    /// Whether the log was found unchanged. Nil until it has been read, and after a read that failed.
    public private(set) var logIntact: Bool?
    /// Every outbound connection the core recorded, newest first. Empty on a core that doesn't serve `/api/egress`.
    public private(set) var egress: [EgressEntry] = []
    private var egressError: String?
    private var runsError: String?
    /// Why what the filter shows could not be read. Nil on All when only the runs above the timeline are missing.
    public var failure: String? {
        switch filter {
        case .network: egressError
        case .runs: runsError
        case .all, .changes, .refused: loadState.failureText
        }
    }
    /// Conversations nobody typed in, newest first: scheduled runs, automations and work Heron started itself.
    public private(set) var runs: [SessionSummary] = []
    public var filter: Filter = .all
    public private(set) var loadState: LoadState = .idle
    /// Bumps when something the audit log records has happened, so the screen reloads.
    public private(set) var generation = 0

    public init(client: any CoreClientProtocol) { self.client = client }

    /// A tool, an approval, or the end of a run can add a row. Other events leave the timeline as it is.
    public func observe(_ event: CoreEvent) {
        let reloads: Bool = switch event.kind {
        case .toolEnd, .approval, .approvalResolved, .approvalParked, .done, .cancelled, .runEnd, .resync:
            true
        case .session, .text, .toolStart, .usage, .model, .notice, .allowed, .notification, .presence, .speak, .ringAsk, .ring, .ringEnd, .lookRequest, .agentVoice, .teamSaid, .learned, .verdict, .error, .feedbackTick, .contextPressure, .sessionHandoff, .teamTurn, .teamMessage, .teamTasks, .artifactChanged, .officeChanged, .focusChanged, .memoryChanged, .visitChanged, .unrestrictedChanged, .browserWaiting, .waiting, .messageTaken:
            false
        }
        if reloads { generation += 1 }
    }

    public var entries: [AuditEntry] {
        log.entries.filter { e in
            switch filter {
            case .all: true
            case .changes: e.isChange && !e.isRefused
            case .refused: e.isRefused
            case .runs, .network: false
            }
        }
    }

    /// The runs above the timeline: the newest few under All, every one under Runs.
    public var visibleRuns: [SessionSummary] {
        switch filter {
        case .all: Array(runs.prefix(5))
        case .runs: runs
        case .changes, .refused, .network: []
        }
    }

    /// The Network filter shows connections instead of actions, and Runs shows conversations.
    public var isEmpty: Bool {
        switch filter {
        case .network: egress.isEmpty
        case .runs: runs.isEmpty
        case .all: log.entries.isEmpty && runs.isEmpty
        case .changes, .refused: log.entries.isEmpty
        }
    }

    public static func runKind(_ s: SessionSummary, agentName: String) -> String {
        switch s.origin {
        case "schedule": "Scheduled"
        case "automation": "Automation"
        default: "Started by \(agentName)"
        }
    }

    /// The run's name without the mark the core puts in front of it; the kind beside it says the same in words.
    public static func runTitle(_ s: SessionSummary) -> String {
        let name = s.title.drop { "⏰⚙✦\u{FE0F} ".contains($0) }
        return name.isEmpty ? "Untitled run" : String(name)
    }

    public func load() async {
        loadState = .loading
        do { log = try await client.audit(); logIntact = log.intact; loadState = .loaded } catch { logIntact = nil; loadState = .after(error) }
        // The network list is extra: an older core without the route still shows the timeline.
        do {
            egress = try await client.egress()
            egressError = nil
        } catch CoreError.notFound {
            egress = []
            egressError = nil
        } catch { if !calledOff(error) { egressError = describe(error) } }
        do {
            runs = try await client.sessions(includeScheduled: true).filter(\.isHeronsOwnRun).sorted { $0.updatedAt > $1.updatedAt }
            runsError = nil
        } catch { if !calledOff(error) { runsError = describe(error) } }
    }

    /// "api.github.com · 17.8 KB" or "paste.example.net · blocked".
    public static func egressDetail(_ e: EgressEntry) -> String {
        if e.isDenied { return "\(e.host) · blocked" }
        guard e.bytes > 0 else { return e.host }
        return "\(e.host) · \(ByteCountFormatter.string(fromByteCount: Int64(e.bytes), countStyle: .file))"
    }

    /// "From the desktop app", "From a schedule"…
    public static func egressSource(_ e: EgressEntry) -> String {
        switch e.surface {
        case "desktop": "From the app"
        case "telegram": "From Telegram"
        case "daemon": "From a schedule or automation"
        case "mcp": "From an MCP client"
        case "": "From Heron"
        default: "From \(e.surface)"
        }
    }

    /// "Wrote ~/Work/drafts/northwind-reply.md".
    public static func sentence(_ e: AuditEntry) -> String {
        let verb: String = switch e.tool {
        case "write_file": "Wrote"
        case "read_file": "Read"
        case "list_dir": "Listed"
        case "search_files", "find_files": "Searched"
        case "shell": "Ran"
        case "send_email": "Sent an email:"
        case "draft_email": "Opened an email draft"
        case "web_search": "Searched the web for"
        case "create_artifact": "Made an artifact:"
        case "update_artifact": "Changed an artifact:"
        case "read_artifact": "Read an artifact:"
        case "read_project": "Looked through the project"
        case "request_evolution": "Asked to evolve"
        default: "Used \(e.tool):"
        }
        let args = readableArgs(tool: e.tool, e.args)
        return args.isEmpty ? verb : "\(verb) \(args)"
    }

    /// The logged arguments as a short phrase for the Activity row. The entry itself keeps the full text.
    static func readableArgs(tool: String, _ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let map = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return short(trimmed, 180)
        }
        let keys: [String]
        switch tool {
        case "shell": keys = ["command", "cmd"]
        case "read_file", "write_file", "edit_file", "list_dir": keys = ["path", "file", "dir"]
        case "search_files", "find_files", "web_search": keys = ["query", "pattern", "path"]
        case "web_fetch", "browser_open": keys = ["url"]
        case "send_email", "draft_email": keys = ["subject", "to"]
        default: keys = ["command", "path", "query", "url", "title", "name", "subject", "to", "text"]
        }
        for key in keys {
            if let value = (map[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return short(value, 140)
            }
        }
        let pairs = map.keys.sorted().compactMap { key -> String? in
            switch map[key] {
            case let value as String where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                return "\(key): \(short(value, 60))"
            case let value as NSNumber:
                return "\(key): \(value)"
            default:
                return nil
            }
        }.prefix(3)
        return pairs.isEmpty ? short(trimmed, 180) : short(pairs.joined(separator: ", "), 140)
    }

    /// An Activity result in plain words: internal wrapper tags are not shown, and outside content stays marked as untrusted.
    static func readableResult(_ raw: String, tainted: Bool) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let wrapped = trimmed.contains("<untrusted_content")
        var text = trimmed.replacingOccurrences(of: "</?untrusted_content\b[^>]*>", with: " ", options: [.regularExpression, .caseInsensitive])
        if text.contains("[offloaded tool output]") {
            let rest = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter {
                !$0.isEmpty && !$0.hasPrefix("[offloaded tool output]") && !$0.hasPrefix("handle:") && !$0.hasPrefix("Use read_offloaded")
            }
            text = rest.isEmpty ? "Large output saved locally." : "Large output saved locally: \(short(rest.joined(separator: " "), 140))"
        }
        let cleaned = short(text, 180)
        if wrapped || (tainted && trimmed.contains("untrusted_content")) {
            return cleaned.isEmpty ? "From outside content (untrusted)" : "From outside content (untrusted): \(cleaned)"
        }
        return cleaned
    }

    private static func short(_ text: String, _ limit: Int) -> String {
        let oneLine = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return oneLine.count <= limit ? oneLine : String(oneLine.prefix(limit)) + "…"
    }

    /// Who allowed it: allowed by mode, allowed by grant, approved or refused.
    public static func decisionLabel(_ e: AuditEntry) -> String {
        switch e.decision {
        case "allowed": "Allowed by mode"
        case "approved-always": "Allowed by grant"
        case "allowed-always": "Always allowed"
        case "approved", "approved-once", "approved-later": "Approved"
        case "approved-for-conversation": "Approved for the conversation"
        case "refused", "denied": "Refused"
        default: e.decision.capitalized
        }
    }
}
