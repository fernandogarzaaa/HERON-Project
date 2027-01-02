import Foundation
import Observation
import HeronCore

public extension ProviderStatus {
    /// Heron can start this app's own sign-in: Claude Code and Codex.
    var signsInHere: Bool { ProviderSignInStore.offered.contains(id) }
}

/// "Sign in" on a signed-out AI app. The app's own sign-in runs and opens its page in the browser. Heron shows how far
/// it is and passes on a code; the login itself stays with that app.
@MainActor
@Observable
public final class ProviderSignInStore {
    /// The same two as in the core (`cli_login::IN_SETTINGS`), which refuses every other.
    public nonisolated static let offered: Set<String> = ["claude-cli", "codex-cli"]

    let client: any CoreClientProtocol
    /// The app being signed in to. One at a time.
    public private(set) var providerID: String?
    /// How far it is. Nil until the core has started it.
    public private(set) var progress: ModelSignIn?
    public var code = ""
    /// Why the last sign-in of an app did not work, by its id.
    public private(set) var problems: [String: String] = [:]
    public var pollInterval: Duration = .seconds(1)
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private let sleep: (@Sendable (Duration) async throws -> Void)?
    @ObservationIgnored private let onChange: () async -> Void

    init(client: any CoreClientProtocol, sleep: (@Sendable (Duration) async throws -> Void)?, onChange: @escaping () async -> Void) {
        self.client = client
        self.sleep = sleep
        self.onChange = onChange
    }

    public var isOpen: Bool { providerID != nil }

    /// Starts the sign-in and follows it until it ends. Then the rows are read again.
    public func begin(_ id: String) async {
        guard !isOpen, Self.offered.contains(id) else { return }
        (providerID, progress, code, cancelled) = (id, nil, "", false)
        problems[id] = nil
        do { try await follow(id) } catch { if !cancelled, !calledOff(error) { problems[id] = describe(error) } }
        // The rows first, so "Signed out" doesn't show again for a moment after a good sign-in.
        await onChange()
        (providerID, progress, code) = (nil, nil, "")
    }

    private func follow(_ id: String) async throws {
        var state = try await client.startProviderSignIn(id), failures = 0
        while !state.isOver {
            if progress != state { progress = state }
            if cancelled { _ = try? await client.teams(.cancelProviderSignIn(id)) }
            if let sleep { try await sleep(pollInterval) } else { try await Task.sleep(for: pollInterval) }
            do {
                state = try await client.providerSignIn(id)
                failures = 0
            } catch CoreError.notFound {
                throw CoreError.failed("The sign-in stopped. Try again.")
            } catch {
                // The sign-in goes on in the core, so a check that fails is tried again.
                failures += 1
                if failures > 5 { throw error }
            }
        }
        if state.phase == "failed" { throw CoreError.failed(state.error ?? "The sign-in did not finish. Try again.") }
    }

    public var canSendCode: Bool { progress?.phase == "waiting" && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public func sendCode() async {
        guard let id = providerID, canSendCode else { return }
        do {
            _ = try await client.teams(.providerSignInCode(id, code.trimmingCharacters(in: .whitespacesAndNewlines)))
            code = ""
            problems[id] = nil
        } catch { problems[id] = describe(error) }
    }

    /// Pressed while the core is still starting it, the cancel goes out as soon as there is something to stop.
    public func cancel() async {
        guard let id = providerID else { return }
        cancelled = true
        _ = try? await client.teams(.cancelProviderSignIn(id))
    }

    /// An app that is signed in has no problem left to show.
    func noteProviders(_ providers: [ProviderStatus]) {
        for p in providers where p.loggedIn { problems[p.id] = nil }
    }
}
