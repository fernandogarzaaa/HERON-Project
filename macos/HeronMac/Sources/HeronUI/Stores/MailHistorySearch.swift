import Foundation
import HeronCore
import Observation

struct MailHistoryQuery: Equatable, Sendable {
    static let maxLength = 160
    static let maxMatches = 50
    static let seconds = 30
    let text: String

    init?(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.unicodeScalars.count <= Self.maxLength,
              text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        self.text = text
    }
}

struct MailHistoryResults: Decodable, Sendable, Equatable {
    enum Stop: String, Decodable, Sendable { case finished, limit, timeout }

    struct Match: Decodable, Sendable, Equatable {
        let account: String
        let mailbox: String
        let sender: String
        let subject: String
        let received: Int?
    }

    let matches: [Match]
    let mailboxes: Int
    let skipped: Int
    let stop: Stop

    var partial: Bool { stop != .finished || skipped > 0 }
}

enum MailHistoryIssue: String, Error, Sendable {
    case disconnected, denied, noAccounts, notRunning, timeout, unreadable
}

protocol MailHistoryReading: LocalMailAccess {
    func searchHistory(_ query: MailHistoryQuery) async throws -> MailHistoryResults
}

extension SettingsStore {
    var canSearchMailHistory: Bool {
        localMail is any MailHistoryReading && localMailProblem == nil &&
        !isBusy(source: "mail_local") && pendingDisconnect?.id != "mail_local" &&
        settings?.connections.first(where: { $0.id == "mail_local" })?.connected == true
    }
}

@MainActor
@Observable
final class MailHistorySearch {
    enum Phase: Equatable {
        case editing, review(MailHistoryQuery), searching, results(MailHistoryResults), failed(MailHistoryIssue)
    }

    private(set) var phase: Phase = .editing
    @ObservationIgnored private(set) var operation: Task<Void, Never>?
    var draft = "" {
        didSet { if draft != oldValue { cancel() } }
    }

    func review() {
        guard phase != .searching, let query = MailHistoryQuery(draft) else { return }
        phase = .review(query)
    }

    func confirm(in store: SettingsStore) {
        guard case let .review(query) = phase else { return }
        guard store.canSearchMailHistory, let reader = store.localMail as? any MailHistoryReading else {
            phase = .failed(.disconnected)
            return
        }
        phase = .searching
        operation = Task {
            defer { if !Task.isCancelled { operation = nil } }
            do {
                try await verifyConnection(store)
                guard reader.isMailRunning() else { throw MailHistoryIssue.notRunning }
                let results = try await reader.searchHistory(query)
                try await verifyConnection(store)
                phase = .results(results)
            } catch {
                guard !Task.isCancelled else { return }
                phase = error is CancellationError ? .editing : .failed(error as? MailHistoryIssue ?? .unreadable)
            }
        }
    }

    private func verifyConnection(_ store: SettingsStore) async throws {
        try Task.checkCancellation()
        let current = try? await store.client.settings()
        try Task.checkCancellation()
        guard store.canSearchMailHistory,
              current?.connections.first(where: { $0.id == "mail_local" })?.connected == true else {
            throw MailHistoryIssue.disconnected
        }
    }

    func cancel() {
        operation?.cancel()
        operation = nil
        phase = .editing
    }

    func close() {
        cancel()
        draft = ""
    }
}
