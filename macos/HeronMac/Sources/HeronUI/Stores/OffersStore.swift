import Foundation
import Observation
import HeronCore

/// The switch behind the tasks Heron offers: on or off, from which sources, and what the last check found.
/// The offers themselves are in `InboxStore.suggestions`.
@MainActor
@Observable
public final class OffersStore {
    public let client: any CoreClientProtocol
    /// Nil until the core has answered, so nothing says "off" before that is known.
    public private(set) var settings: ProactivitySettings?
    public private(set) var error: String?
    public private(set) var saving = false
    private(set) var needsReload = false
    @ObservationIgnored private var revision = 0
    @ObservationIgnored var onSave: (@MainActor () async -> Void)?

    public init(client: any CoreClientProtocol) { self.client = client }

    public var isOn: Bool { settings?.isOn ?? false }

    func reconcileAwarenessRevision(_ current: String) async {
        guard !saving, let previous = settings, previous.settingsRevision != current else { return }
        settings = nil
        await load()
    }

    public func load() async {
        guard !saving else { return }
        revision += 1
        let request = revision
        do {
            let loaded = try await client.proactivity()
            guard request == revision else { return }
            settings = loaded
            needsReload = false
            error = nil
        } catch {
            guard request == revision, !calledOff(error) else { return }
            needsReload = true
            self.error = "Could not load suggestion settings. \(describe(error))"
        }
    }

    /// On starts with every source; one that isn't connected simply has nothing in it. Off keeps the sources, so
    /// turning it on again brings the owner's choice back.
    public func setOn(_ on: Bool) async {
        guard let settings, !saving, !needsReload, settings.isOn != on else { return }
        guard !on || !settings.sources.isEmpty else {
            error = "Choose a source to turn on suggestions."
            return
        }
        await save(level: on ? "suggest" : "off", sources: settings.sources)
    }

    public func set(_ source: OfferSource, _ on: Bool) async {
        guard let settings, !saving, !needsReload else { return }
        let selected = settings.selectedSources
        guard selected.contains(source) != on else { return }
        let sources = OfferSource.allCases.filter { $0 == source ? on : selected.contains($0) }
        let level = selected.isEmpty ? "suggest" : settings.level
        await save(level: sources.isEmpty ? "off" : level, sources: sources)
    }

    private func save(level: String, sources: [OfferSource]) async {
        saving = true
        defer { saving = false }
        revision += 1
        do {
            let saved = try await client.setProactivity(level: level, sources: sources, expectedRevision: settings?.settingsRevision)
            settings = saved
            error = saved.level == level && Set(saved.sources) == Set(sources) ? nil : "The saved suggestion settings differ from your choice. Review the sources."
            await onSave?()
        } catch {
            needsReload = true
            self.error = "Could not confirm the change. \(describe(error))"
        }
    }

    /// The last check waited because the model is a subscription login, which the owner has not let Heron use unasked.
    public var needsSubscriptionConsent: Bool { checksWithModel && settings?.lastStatus == "held_subscription" }

    private var checksWithModel: Bool {
        guard let settings, !needsReload else { return false }
        if settings.usesLegacyWork { return settings.awareness == true }
        return settings.selectedSources.contains { $0 != .sessions }
    }

    func summary(agentName: String, awareness: Bool?, sessionsEnabled: Bool?) -> String? {
        guard let settings, !needsReload else { return nil }
        if !settings.isOn {
            if settings.sources.isEmpty { return "Suggestions are off. Choose a source to start." }
            let saved = settings.sources.map { Self.title($0) }.formatted(.list(type: .and))
            return "Suggestions are off. Resume with \(saved), or turn on a single source to use only that one."
        }
        if settings.usesLegacyWork {
            let action = switch settings.level {
            case "takeover": "start work automatically"
            case "prepare": "prepare work automatically"
            default: "suggest work for approval"
            }
            let mode = "Legacy work lets \(agentName) \(action) using working-folder activity and open tasks."
            switch awareness {
            case .some(true): return "\(mode) Awareness is on."
            case .some(false): return "\(mode) Checks are paused because Awareness is off."
            case nil: return "\(mode) Awareness status is unknown."
            }
        }
        let active = settings.selectedSources.filter { $0 != .sessions || sessionsEnabled == true }
        var lines: [String] = []
        if !active.isEmpty {
            let names = active.map { Self.title($0) }.formatted(.list(type: .and))
            lines.append("\(agentName) can suggest work from \(names).")
        }
        if active.contains(.sessions) {
            lines.append(Self.sessionStatus(settings.lastSessionCheck))
        } else if settings.sources.contains(.sessions) {
            lines.append(sessionsEnabled == false ? "AI sessions are selected but access is off." : "AI sessions are selected but access is unconfirmed.")
        }
        return lines.joined(separator: " ")
    }

    /// What the last check did, in words. Nil when there is nothing useful to say.
    public var statusLine: String? {
        guard checksWithModel else { return nil }
        switch settings?.lastStatus {
        case nil, "disabled", "not_checked": return "Waiting for the first check."
        case "suggestions_created": return "The last check found something for you."
        case "scanned_no_proposals", "no_new_evidence", "all_dropped": return "The last check found no new suggestions."
        case "cooldown": return "Waiting for the next scheduled check."
        case "capped", "suggestion_backlog": return "Review the waiting offers before the next check."
        case "waiting_for_quiet": return "Waiting for a break in working-folder activity."
        case "paused": return "Checks are paused."
        case "held_subscription": return "Your subscription needs permission for background checks."
        case "held_provider", "demo_mode": return "Choose a working model in Settings under Model."
        case "budget_exhausted": return "Today's allowance for background checks is used up."
        case "risk_notice_not_accepted": return "Accept the risk notice first."
        case "model_error", "skipped_after_failures": return "The model didn't answer the last check."
        default: return nil
        }
    }

    private static func sessionStatus(_ check: ProactivitySettings.SessionCheck?) -> String {
        guard let check else { return "No local session check recorded yet." }
        let result = switch check.status {
        case "suggestions_created": "Suggestion created."
        case "scanned_no_proposals": "No new suggestions."
        case "capped": "Suggestion limit reached."
        case "risk_notice_not_accepted": "Review the safety notice."
        case "session_error": "Check failed. Review AI sessions."
        default: "Outcome unknown."
        }
        return "Local session check \(check.date.formatted(date: .abbreviated, time: .shortened)) · \(result)"
    }

    public static func title(_ source: OfferSource) -> String {
        switch source {
        case .mail: "Email"
        case .calendar: "Calendar"
        case .tasks: "Open tasks"
        case .code: "Unfinished code"
        case .sessions: "Unfinished AI sessions"
        }
    }

    public static func explanation(_ source: OfferSource) -> String {
        switch source {
        case .mail: "New messages that expect an answer: sender, subject and the first lines."
        case .calendar: "Meetings about to start: title, time and place."
        case .tasks: "Your open tasks: title, notes and due date."
        case .code: "Branches in the working folder with work that was never pushed or committed: names and commit titles, no code."
        case .sessions: "Unfinished sessions in other AI tools. Access and automatic continuation are controlled separately in Coding tools."
        }
    }
}
