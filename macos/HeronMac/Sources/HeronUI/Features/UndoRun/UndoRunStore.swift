import Foundation
import Observation
import HeronCore

/// The key of the "Undo a run's file edits" switch, apart from `UndoRunStore` so the Features rows (which aren't on
/// the main actor) can name it.
public enum UndoRunSetting {
    /// The `UserDefaults` key. On unless the owner turned it off (heron-v1-features.md, F4: "on once done").
    public static let defaultsKey = "heron.feature.undo_files"
}

/// Where the owner can see, retire or remove what a tool changed.
public enum UndoRunTarget: Equatable, Sendable {
    case screen(Destination)
    case settings(SettingsTab)

    /// "Open Memory", "Open Settings › Heron".
    public var title: String {
        switch self {
        case .screen(let d): "Open \(d.title)"
        case .settings(let tab): "Open Settings › \(tab.title)"
        }
    }
}

/// What the app shows about one run's undo: the files restored so far, and the two lists (heron-v1-features.md, F4).
public struct UndoRunState: Equatable, Sendable {
    public var isWorking = false
    /// Everything restored for this run so far, across the first call and any "restore anyway" calls.
    public var undone: [String] = []
    public var skipped: [UndoSkipped] = []
    /// The file the undo stopped at, until the owner restores it anyway.
    public var conflict: UndoConflict?
    public var alsoChanged: [RunChange] = []
    public var cannotUndo: [RunChange] = []
    /// True once a call has answered, so the lists are known.
    public var hasResult = false
    public var errorMessage: String?

    public init() {}
}

/// The undo of one run's file edits, kept per run so the Runs screen can show each run's result (heron-v1-features.md, F4).
///
/// The core does the work: `POST /api/runs/{id}/undo-files` restores the run's files newest first, stops at the first file
/// that changed after the run, and lists what else the run changed or ran. This store shows that, and asks the owner
/// before a conflicting file is restored anyway.
@MainActor
@Observable
public final class UndoRunStore {
    public let client: any UndoRunClientProtocol
    /// Whether the switch is on. Off: no button, and nothing is asked of the core.
    public private(set) var enabled: Bool
    public private(set) var states: [String: UndoRunState] = [:]
    /// The run whose conflict the owner is being asked about, or nil.
    public var confirmingRunID: String?

    @ObservationIgnored private let defaults: UserDefaults

    public init(client: any UndoRunClientProtocol, defaults: UserDefaults = .standard) {
        defaults.register(defaults: [UndoRunSetting.defaultsKey: true])
        self.client = client
        self.defaults = defaults
        self.enabled = defaults.bool(forKey: UndoRunSetting.defaultsKey)
    }

    /// Reads the switch again. Returns true when it changed.
    @discardableResult
    public func refreshEnabled() -> Bool {
        let now = defaults.bool(forKey: UndoRunSetting.defaultsKey)
        guard now != enabled else { return false }
        enabled = now
        return true
    }

    public func state(for run: RunRecord) -> UndoRunState { states[run.runID] ?? UndoRunState() }

    /// The button shows on a run that has ended, while the switch is on. The core refuses a run that is still going.
    public func canUndo(_ run: RunRecord) -> Bool {
        enabled && run.isFinished && run.status != "running" && run.status != "waiting"
    }

    // MARK: Actions

    /// "Undo this run's file edits". If the core stops at a file that changed after the run, `confirmingRunID` is set so
    /// the screen asks before that file is restored anyway.
    public func undo(_ run: RunRecord) async {
        guard canUndo(run), !state(for: run).isWorking else { return }
        await perform(run, restoreAnyway: nil)
    }

    /// The owner said yes to the one conflicting file.
    public func restoreAnyway(_ run: RunRecord) async {
        confirmingRunID = nil
        let current = state(for: run)
        guard enabled, !current.isWorking, let conflict = current.conflict else { return }
        await perform(run, restoreAnyway: conflict.confirm)
    }

    /// The owner said no: the file stays as it is. The conflict stays listed, so they can change their mind.
    public func keepConflictingFile(_ run: RunRecord) {
        if confirmingRunID == run.runID { confirmingRunID = nil }
    }

    /// Asks again about a conflict the owner declined.
    public func reconsider(_ run: RunRecord) {
        guard state(for: run).conflict != nil else { return }
        confirmingRunID = run.runID
    }

    private func perform(_ run: RunRecord, restoreAnyway confirm: String?) async {
        var current = state(for: run)
        current.isWorking = true
        current.errorMessage = nil
        states[run.runID] = current
        do {
            let result = try await client.undoFiles(runID: run.runID, restoreAnyway: confirm)
            var merged = state(for: run)
            Self.merge(result, into: &merged)
            merged.isWorking = false
            states[run.runID] = merged
            if merged.conflict != nil { confirmingRunID = run.runID }
        } catch {
            var failed = state(for: run)
            failed.isWorking = false
            failed.errorMessage = describe(error)
            states[run.runID] = failed
        }
    }

    /// A "restore anyway" call restores the conflicting file and carries on, so its answer lists only what it did itself:
    /// the files restored before are gone from the core's list now and show up as "already undone". The state keeps what was
    /// restored, and takes the lists, the skips and the conflict from the newest answer.
    static func merge(_ result: UndoRunResult, into state: inout UndoRunState) {
        for path in result.undone where !state.undone.contains(path) { state.undone.append(path) }
        state.skipped = result.skipped.filter { !state.undone.contains($0.path) }
        state.conflict = result.conflict
        state.alsoChanged = result.alsoChanged
        state.cannotUndo = result.cannotUndo
        state.hasResult = true
    }

    // MARK: Words

    /// Where the owner retires or removes what a tool changed (heron-v1-features.md, F4). `nil` for a tool with no screen.
    ///
    /// The spec names Memory, Tasks and Schedules. The persona has its own tab in Settings, and a saved skill has no
    /// screen in the app, so that one is listed without a link.
    public static func target(forTool tool: String) -> UndoRunTarget? {
        switch tool {
        case "remember", "forget": .screen(.memory)
        case "task_add", "task_update": .screen(.tasks)
        case "schedule_add", "schedule_remove", "save_automation": .screen(.schedules)
        case "update_persona": .settings(.heron)
        default: nil
        }
    }

    /// A tool's name in the owner's words, for the lists.
    public static func toolPhrase(_ tool: String) -> String {
        switch tool {
        case "remember": "Saved a memory"
        case "forget": "Forgot a memory"
        case "task_add": "Added a task"
        case "task_update": "Changed a task"
        case "schedule_add": "Added a schedule"
        case "schedule_remove": "Removed a schedule"
        case "save_automation": "Saved an automation"
        case "save_skill": "Saved a skill"
        case "update_persona": "Changed the personality"
        case "shell": "Ran a command"
        case "browser_click": "Clicked in the browser"
        case "browser_type": "Typed in the browser"
        case "run_shortcut": "Ran a Shortcut"
        case "draft_email": "Drafted an email"
        default:
            tool.hasPrefix("mcp__") ? "Used a connected tool" : "Ran \(tool.replacingOccurrences(of: "_", with: " "))"
        }
    }

    /// The one line under the button once an undo has answered: "Restored 2 files." or why nothing was.
    public static func summary(_ state: UndoRunState) -> String {
        let n = state.undone.count
        let restored = n == 1 ? "Restored 1 file." : "Restored \(n) files."
        if let conflict = state.conflict {
            let lead = n == 0 ? "Nothing restored yet." : restored
            return "\(lead) Stopped at \(conflict.path): \(conflict.why). Older edits weren't touched."
        }
        if n == 0 { return state.skipped.isEmpty ? "This run saved no files that can be restored." : "Nothing to restore: the files were already undone or replaced." }
        return restored
    }
}
