import Foundation
import Observation
import HeronCore

/// Heron's own code: the version, the folder a change starts from, and the changes under way.
@MainActor
@Observable
public final class OwnCodeStore {
    public private(set) var code: OwnCode?
    public private(set) var error: String?
    public private(set) var isSaving = false

    private let fetch: @Sendable (EvolutionRequest) async throws -> Data

    public init(fetch: @escaping @Sendable (EvolutionRequest) async throws -> Data) {
        self.fetch = fetch
    }

    public func load() async {
        guard !isSaving else { return }
        await send(.ownCode)
    }

    /// An empty path takes the folder away.
    public func use(folder: String) async { await save(.setOwnCode(folder: folder, openPullRequest: nil)) }

    public func setOpensPullRequest(_ on: Bool) async { await save(.setOwnCode(folder: nil, openPullRequest: on)) }

    private func save(_ request: EvolutionRequest) async {
        guard !isSaving else { return }
        isSaving = true
        await send(request)
        isSaving = false
    }

    /// What was shown stays when a request fails.
    private func send(_ request: EvolutionRequest) async {
        do {
            code = try OwnCode.read(await fetch(request))
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = describe(error)
        }
    }
}
