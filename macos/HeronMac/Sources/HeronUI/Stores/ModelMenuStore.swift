import Foundation
import Observation
import HeronCore

/// Whose models a menu lists.
public enum ModelQuestion: Sendable, Equatable {
    /// The provider and key saved in Settings.
    case settings
    /// An address, with the key being typed. An empty key means the one saved for that address.
    case key(provider: String, baseURL: String, key: String)
    /// A model account, asked with its own key.
    case account(String)
    /// The names Heron knows for a command-line app, which can't list its own.
    case known([String])

    /// The same place with another key keeps its list while the new one loads.
    fileprivate var place: String {
        switch self {
        case .settings: "settings"
        case let .key(_, baseURL, _): "key " + baseURL
        case let .account(id): "account " + id
        case let .known(names): "known " + names.joined(separator: " ")
        }
    }

    fileprivate var typedKey: String {
        if case let .key(_, _, key) = self { key } else { "" }
    }
}

/// The list behind one `ModelMenu`: loaded when there is a key to ask with, and again with its refresh button.
@MainActor
@Observable
public final class ModelMenuStore {
    private let client: any CoreClientProtocol
    public private(set) var question: ModelQuestion?
    /// Newest first, as the core sorts them.
    public private(set) var models: [String] = []
    public private(set) var error: String?
    public private(set) var isLoading = false
    /// Goes up with each question, so a slow answer to an earlier one is dropped.
    @ObservationIgnored private var asked = 0

    public init(client: any CoreClientProtocol) { self.client = client }

    public var canRefresh: Bool {
        if case .known = question { return false }
        return question != nil && !isLoading
    }

    /// Follows what is typed or picked. `loads` is false where the owner has to ask for the list first.
    public func follow(_ next: ModelQuestion?, loads: Bool = true, pause: Duration = .milliseconds(700)) async {
        if next != question {
            asked += 1
            isLoading = false
            error = nil
            if next?.place != question?.place || !(next?.typedKey ?? "").isEmpty { models = [] }
            question = next
        }
        guard let next else { return }
        if case let .known(names) = next { models = names; return }
        guard loads, models.isEmpty else { return }
        if !next.typedKey.isEmpty {
            // Half a key is not worth asking with.
            guard next.typedKey.count >= 20 else { return }
            do { try await Task.sleep(for: pause) } catch { return }
            guard question == next else { return }
        }
        await refresh()
    }

    /// Asks the provider again. A list that can't be read leaves the one before it.
    public func refresh() async {
        guard canRefresh, let question else { return }
        asked += 1
        let mine = asked
        isLoading = true
        do {
            let found = try await list(question)
            guard mine == asked else { return }
            models = found
            error = found.isEmpty ? "No models came back." : nil
        } catch {
            guard mine == asked else { return }
            if !calledOff(error) { self.error = describe(error) }
        }
        isLoading = false
    }

    /// The list came with another answer.
    func put(_ models: [String]) {
        asked += 1
        isLoading = false
        error = nil
        self.models = models
    }

    private func list(_ question: ModelQuestion) async throws -> [String] {
        switch question {
        case .settings: return try await client.offeredModels()
        case let .key(provider, baseURL, key): return try await client.offeredModels(provider: provider, baseURL: baseURL, key: key)
        case let .known(names): return names
        case let .account(id):
            let answer = try await client.checkModelAccount(id: id)
            guard answer.ready else { throw CoreError.failed(answer.sentence) }
            return answer.models
        }
    }
}
