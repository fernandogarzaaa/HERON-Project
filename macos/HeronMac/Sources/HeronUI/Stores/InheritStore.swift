import Foundation
import Observation
import HeronCore

/// The AI sessions page: sessions other tools left unfinished on this Mac, and what Heron may do with them.
@MainActor
@Observable
public final class InheritStore {
    public let client: any CoreClientProtocol
    /// Nil until the core has answered, so nothing says "off" before that is known.
    public private(set) var found: InheritedSessions?
    public private(set) var loadState: LoadState = .idle
    /// A switch or a Continue that failed.
    public private(set) var error: String?
    /// The consent sheet is open. Nothing is turned on until it is answered.
    public var isAsking = false
    /// The session being continued. One at a time.
    public private(set) var continuing: String?

    public init(client: any CoreClientProtocol) { self.client = client }

    public var isOn: Bool { found?.enabled ?? false }
    public var sessions: [InheritedSession] { found?.sessions ?? [] }
    /// The tools on this Mac whose sessions Heron can read.
    public var readableTools: [String] { (found?.tools ?? []).filter { $0.present && $0.readable }.map(\.name) }
    /// The tools on this Mac that Heron can only see.
    public var unreadableTools: [String] { (found?.tools ?? []).filter { $0.present && !$0.readable }.map(\.name) }

    public func load() async {
        if found == nil { loadState = .loading }
        do {
            found = try await client.inheritedSessions()
            loadState = .loaded
        } catch {
            // What was read before stays on the page, with the reason it isn't newer.
            if found == nil { loadState = .failed(describe(error)) } else { self.error = describe(error) }
        }
    }

    /// Turning it on asks first. Turning it off does not.
    public func setOn(_ on: Bool) async {
        if on { isAsking = true } else { await save(enabled: false) }
    }

    public func confirm() async {
        isAsking = false
        await save(enabled: true)
    }

    public func setAsksFirst(_ asks: Bool) async { await save(onLimit: asks ? .ask : .auto) }

    private func save(enabled: Bool? = nil, onLimit: InheritedSessions.OnLimit? = nil) async {
        error = nil
        do { try await client.setInherit(enabled: enabled, onLimit: onLimit) } catch { self.error = describe(error); return }
        await load()
    }

    /// The conversation that goes on with the session. Nil when it could not start, with the reason in `error`.
    public func resume(_ session: InheritedSession, account: String? = nil) async -> String? {
        guard continuing == nil else { return nil }
        continuing = session.key
        defer { continuing = nil }
        error = nil
        do { return try await client.continueInherited(key: session.key, account: account).sessionId } catch {
            self.error = describe(error)
            return nil
        }
    }

    // MARK: Words

    /// Why a session stopped, in one line.
    public static func reason(_ session: InheritedSession, now: Date = Date()) -> String {
        switch session.stop.why {
        case "limited":
            guard let resets = session.resets else { return "Reached its usage limit" }
            return resets > now ? "Reached its usage limit, which resets \(Fmt.format("EEE d MMM, HH:mm", resets))" : "Reached its usage limit, which has reset since"
        case "failed":
            let detail = (session.stop.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "Stopped on an error" : "Stopped on an error: \(detail)"
        default: return "Stopped in the middle"
        }
    }

    /// Where the work is: the project folder's name, and the branch.
    public static func place(_ session: InheritedSession) -> String {
        let folder = (session.folder as NSString).lastPathComponent
        return [folder, session.branch].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    public static let consent = [
        "Heron reads the sessions that Codex and Claude Code keep on this Mac. It looks only in those tools' own folders, not in the rest of your files.",
        "When you continue a session, its text goes to the AI provider that takes over, which can be a different company from the one you started with.",
        "When an account reaches its usage limit, Heron moves the work to another of your model accounts by itself. You can have it ask first.",
        "Heron treats text from these sessions as outside content, so it asks before it changes or sends anything."
    ]
}
