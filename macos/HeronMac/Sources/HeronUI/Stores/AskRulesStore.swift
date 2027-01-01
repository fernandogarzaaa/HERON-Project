import Foundation
import Observation
import HeronCore

/// The "Always ask" rules (heron-parity.md CUJ P-4): list, add and remove. A rule makes a matching call ask every
/// time, in every mode, and no "allow for this conversation" or "always" answer covers it. Removing one goes through a
/// confirmation, as removing a "never" does, because it lets that call follow the permission mode again.
@MainActor
@Observable
public final class AskRulesStore {
    public let client: any CoreClientProtocol
    public private(set) var rules: [AskRule] = []
    public private(set) var loadState: LoadState = .idle
    /// What the owner is typing, such as `shell:*git push*`.
    public var draft = ""
    /// The core's reason the last add or remove failed, shown under the field.
    public private(set) var error: String?
    public private(set) var isSaving = false
    /// The rule whose Remove was pressed; nothing changes until `confirmRemoval()`.
    public private(set) var pendingRemoval: AskRule?

    public init(client: any CoreClientProtocol) { self.client = client }

    public func load() async {
        loadState = .loading
        do {
            rules = try await client.askRules()
            loadState = .loaded
        } catch {
            loadState = .failed(describe(error))
        }
    }

    /// The draft, trimmed. Nothing is sent for an empty one.
    public var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// One change at a time: Return in the field does nothing until the last one is answered.
    public func add() async {
        guard !isSaving else { return }
        let rule = trimmedDraft
        guard !rule.isEmpty else {
            error = "Type a rule, such as shell:*git push*."
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            rules = try await client.addAskRule(rule: rule)
            // A rule typed meanwhile stays.
            if trimmedDraft == rule { draft = "" }
            error = nil
        } catch {
            self.error = describe(error)
        }
    }

    public func askToRemove(_ rule: AskRule) {
        pendingRemoval = rule
        error = nil
    }

    public func cancelRemoval() { pendingRemoval = nil }

    public func confirmRemoval() async {
        guard let rule = pendingRemoval else { return }
        pendingRemoval = nil
        isSaving = true
        defer { isSaving = false }
        do {
            rules = try await client.removeAskRule(rule: rule.rule)
            error = nil
        } catch CoreError.notFound {
            // Someone else removed it already: show the list as it is now.
            error = nil
            await load()
        } catch {
            self.error = describe(error)
        }
    }
}

/// The words around an ask rule. Public so tests check them directly.
public enum AskRuleCopy {
    public static let intro = "Heron asks before each of these, in every mode, even unrestricted. Only Allow once or Deny answers it. A never rule still wins."
    public static let example = "shell:*git push*"

    /// What removing the rule changes. The confirm sheet leads with it.
    public static func removalSentence(_ rule: AskRule) -> String {
        "Heron will stop asking every time for “\(rule.rule)”. Whether it asks then depends on your permission mode and your allow rules."
    }

    public static func whereItLives(_ rule: AskRule) -> String {
        rule.inFile ? "In config.toml" : "Held by Heron for now. It isn't in config.toml."
    }
}
