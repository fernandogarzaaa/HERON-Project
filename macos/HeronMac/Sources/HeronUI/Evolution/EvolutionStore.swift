import Foundation
import Observation
import HeronCore

/// Sensed limitations, evolution candidates, and the one Accept the owner gives on this Mac.
@MainActor
@Observable
public final class EvolutionStore {
    public private(set) var signals: [LimitationSignal] = []
    public private(set) var candidates: [EvolutionCandidate] = []
    public private(set) var history: [EvolutionCandidate] = []
    public private(set) var loadState: LoadState = .idle
    public private(set) var actionError: String?
    public private(set) var progress: String = ""
    public private(set) var notices: [EvolutionReadyNotice] = []

    public var readyCount: Int { candidates.filter { $0.status == "ReadyForReview" }.count }

    private let fetch: @Sendable (EvolutionRequest) async throws -> Data
    private let poster: (any NotificationPosting)?
    private var announced: Set<String> = []

    public init(fetch: @escaping @Sendable (EvolutionRequest) async throws -> Data, poster: (any NotificationPosting)? = nil) {
        self.fetch = fetch
        self.poster = poster
    }

    public convenience init(client: any CoreClientProtocol, poster: (any NotificationPosting)? = nil) {
        self.init(fetch: { try await client.evolution($0) }, poster: poster)
    }

    public func load() async {
        if loadState != .loaded { loadState = .loading }
        do {
            signals = try EvolutionWire.signals(await fetch(.signals))
            candidates = try EvolutionWire.candidates(await fetch(.candidates))
            history = try EvolutionWire.history(await fetch(.history))
            announceReady()
            loadState = .loaded
            actionError = nil
        } catch {
            loadState = .failed(describe(error))
        }
    }

    public func diagnose() async {
        progress = "Looking at what is missing…"
        do {
            _ = try await fetch(.diagnose)
            progress = ""
            await load()
        } catch {
            progress = ""
            actionError = describe(error)
        }
    }

    public func accept(_ candidate: EvolutionCandidate) async {
        guard candidate.isReady else { return }
        progress = "Checking the diff, then building…"
        actionError = nil
        do {
            _ = try await fetch(.accept(EvolutionAccept(candidate: candidate)))
            progress = "Heron is restarting with the upgrade."
            await load()
        } catch {
            progress = ""
            actionError = describe(error)
        }
    }

    public func reject(_ candidate: EvolutionCandidate) async {
        do {
            _ = try await fetch(.reject(candidate.id))
            await load()
        } catch {
            actionError = describe(error)
        }
    }

    private func announceReady() {
        var fresh: [EvolutionReadyNotice] = []
        for candidate in candidates {
            guard let notice = EvolutionReadyNotice.from(candidate: candidate), announced.insert(candidate.id).inserted else { continue }
            fresh.append(notice)
            poster?.post(title: notice.title, body: notice.body, identifier: notice.identifier)
        }
        if !fresh.isEmpty { notices = fresh }
    }
}
