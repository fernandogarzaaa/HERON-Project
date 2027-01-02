import Foundation
import Observation
import HeronCore

/// The Microsoft apps in Settings, Connections: several work and personal accounts side by side.
@MainActor
@Observable
public final class MicrosoftStore {
    public let client: any CoreClientProtocol
    public private(set) var list = MicrosoftList()
    public private(set) var hasLoaded = false
    public private(set) var loadError: String?
    /// How the last sign-in or change went wrong.
    public private(set) var problem: String?
    /// What Microsoft left out of a sign-in that worked.
    public private(set) var note: String?
    /// The browser is open and Heron waits for it.
    public private(set) var waiting = false
    /// What the owner can send their administrator: while the browser is open, and when that may be what stopped it.
    public private(set) var adminMessage: String?
    public private(set) var busy: Set<String> = []
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored var pollInterval: Duration = .seconds(2)
    /// The core forgets a sign-in after ten minutes.
    @ObservationIgnored var signInTimeout: Duration = .seconds(600)

    public init(client: any CoreClientProtocol) { self.client = client }

    public var isFull: Bool { list.accounts.count >= list.maxAccounts }

    public func titles(_ account: MicrosoftAccount) -> String {
        list.parts.filter { account.parts.contains($0.id) }.map(\.title).joined(separator: ", ")
    }

    /// What can be picked for this kind of account.
    public func parts(personal: Bool) -> [MicrosoftPart] { list.parts.filter { !personal || !$0.workOnly } }

    public func load() async {
        generation += 1
        let request = generation
        do {
            let updated = try await client.microsoftList()
            guard request == generation else { return }
            list = updated
            loadError = nil
        } catch {
            guard request == generation else { return }
            loadError = describe(error)
        }
        hasLoaded = true
    }

    public func setLook(_ account: MicrosoftAccount, _ on: Bool) async { await change(account, .switches(account: account.id, look: on, notice: nil)) }
    public func setNotice(_ account: MicrosoftAccount, _ on: Bool) async { await change(account, .switches(account: account.id, look: nil, notice: on)) }
    public func disconnect(_ account: MicrosoftAccount) async { await change(account, .disconnect(account.id)) }

    private func change(_ account: MicrosoftAccount, _ request: MicrosoftRequest) async {
        guard busy.insert(account.id).inserted else { return }
        defer { busy.remove(account.id) }
        do {
            let updated = try await client.microsoftList(request)
            generation += 1
            list = updated
            problem = nil
        } catch {
            problem = describe(error)
        }
    }

    /// Opens Microsoft's page for these parts and waits until the core says how it ended.
    @discardableResult
    public func signIn(parts: [String], account: String? = nil, personal: Bool = false, open: @escaping @MainActor (URL) -> Bool) -> Task<Void, Never> {
        cancel()
        let task = Task { await run(parts: parts, account: account, personal: personal, open: open) }
        signInTask = task
        return task
    }

    /// Stops waiting. Finishing in the browser anyway still connects the account, which shows at the next look.
    public func cancel() {
        signInTask?.cancel()
        signInTask = nil
        waiting = false
        adminMessage = nil
    }

    private func run(parts: [String], account: String?, personal: Bool, open: @MainActor (URL) -> Bool) async {
        guard !Task.isCancelled else { return }
        problem = nil
        note = nil
        waiting = true
        defer { if !Task.isCancelled { waiting = false } }
        let start: MicrosoftStart
        do { start = try await client.microsoftSignIn(parts: parts, account: account, personal: personal) } catch {
            if !Task.isCancelled { problem = describe(error) }
            return
        }
        guard !Task.isCancelled else { return }
        guard let url = URL(string: start.authorizationUrl), url.scheme == "https", open(url) else {
            problem = SourceCopy.browserWouldNotOpen
            return
        }
        adminMessage = start.adminMessage
        var waited = Duration.zero
        while waited < signInTimeout {
            do { try await Task.sleep(for: pollInterval) } catch { return }
            waited += pollInterval
            guard let now = try? await client.microsoftAttempt(start.attempt), now.status != "waiting" else { continue }
            guard !Task.isCancelled else { return }
            if now.needsAdmin != true { adminMessage = nil }
            if now.status == "done" {
                note = now.message.flatMap { $0.isEmpty ? nil : $0 }
            } else {
                problem = now.message ?? SourceCopy.signInTimedOut
            }
            await load()
            return
        }
        if !Task.isCancelled { problem = SourceCopy.signInTimedOut }
    }
}
