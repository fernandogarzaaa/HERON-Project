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

    public init(client: any CoreClientProtocol) { self.client = client }

    public var isOn: Bool { settings?.isOn ?? false }

    public func load() async {
        do { settings = try await client.proactivity(); error = nil } catch { self.error = describe(error) }
    }

    /// On starts with every source; one that isn't connected simply has nothing in it. Off keeps the sources, so
    /// turning it on again brings the owner's choice back.
    public func setOn(_ on: Bool) async {
        let kept = settings?.sources ?? []
        await save(level: on ? "suggest" : "off", sources: on && kept.isEmpty ? OfferSource.allCases : kept)
    }

    public func set(_ source: OfferSource, _ on: Bool) async {
        guard let settings else { return }
        let sources = OfferSource.allCases.filter { $0 == source ? on : settings.sources.contains($0) }
        await save(level: settings.level, sources: sources)
    }

    private func save(level: String, sources: [OfferSource]) async {
        do { settings = try await client.setProactivity(level: level, sources: sources); error = nil } catch { self.error = describe(error) }
    }

    /// The last check waited because the model is a subscription login, which the owner has not let Heron use unasked.
    public var needsSubscriptionConsent: Bool { isOn && settings?.lastStatus == "held_subscription" }

    /// What the last check did, in words. Nil when there is nothing useful to say.
    public var statusLine: String? {
        guard isOn else { return nil }
        switch settings?.lastStatus {
        case nil, "disabled": return "Heron makes its first check within a minute or so."
        case "suggestions_created": return "The last check found something for you."
        case "scanned_no_proposals", "no_new_evidence", "all_dropped", "cooldown": return "Nothing new is worth offering right now."
        case "capped": return "Enough offers are waiting. Answer some and Heron looks for more."
        case "paused": return "Heron is paused, so it isn't looking."
        case "held_subscription": return "Heron is waiting: your model is a subscription login, and it may not use that unasked."
        case "held_provider", "demo_mode": return "Heron needs a working model before it can look for work. Set one up in Settings, under Model."
        case "budget_exhausted": return "Heron used today's allowance for work it starts itself. It looks again tomorrow."
        case "risk_notice_not_accepted": return "Accept the risk notice first."
        case "model_error", "skipped_after_failures": return "The model didn't answer the last check. Heron tries again."
        default: return nil
        }
    }

    public static func title(_ source: OfferSource) -> String {
        switch source {
        case .mail: "Email"
        case .calendar: "Calendar"
        case .tasks: "Open tasks"
        case .code: "Unfinished code"
        case .sessions: "Unfinished AI sessions"
        case .activity: "What you do on this Mac"
        }
    }

    public static func explanation(_ source: OfferSource) -> String {
        switch source {
        case .mail: "New messages that expect an answer: sender, subject and the first lines."
        case .calendar: "Meetings about to start: title, time and place."
        case .tasks: "Your open tasks: title, notes and due date."
        case .code: "Branches in the working folder with work that was never pushed or committed: names and commit titles, no code."
        case .sessions: "Codex and Claude Code sessions that hit a usage limit, failed or were interrupted. Turn on session pick-up first, with heron inherit on in Terminal."
        case .activity: "The window you work in and routines you repeat, once you turn on watching below."
        }
    }
}
