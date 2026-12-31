import Foundation
import HeronCore
import Observation

@MainActor
@Observable
final class LibraryStore {
    enum Review: String, Identifiable {
        case enable, disable
        var id: String { rawValue }
    }

    enum Phase: Equatable {
        case checking
        case available(LibraryStatus)
        case changing(LibraryCommand)
        case unknown(String)
    }

    enum Results: Equatable {
        case idle, searching, found(LibraryResults), scanUpdated, failed
    }

    typealias Send = @MainActor (LibraryRequest) async throws -> LibraryResponse

    private let send: Send
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var visible = true
    /// The last status that was read, also through a failure. What is typed is for this access only.
    @ObservationIgnored private var known: LibraryStatus?
    @ObservationIgnored private var statusTask: Task<Bool, Never>?
    @ObservationIgnored private(set) var operation: Task<Void, Never>?
    @ObservationIgnored private(set) var searchTask: Task<Void, Never>?
    @ObservationIgnored private(set) var draftTask: Task<Void, Never>?

    private(set) var phase: Phase = .checking
    private(set) var review: Review?
    private(set) var results: Results = .idle
    private(set) var drafting: String?
    private(set) var draftProblem: String?
    var query = "" { didSet { if query != oldValue { clearResults() } } }
    var source: LibrarySource = .all { didSet { if source != oldValue { clearResults() } } }

    init(send: @escaping Send) {
        self.send = send
    }

    convenience init(client: any CoreClientProtocol) {
        self.init { try await client.library($0) }
    }

    var status: LibraryStatus? {
        if case let .available(value) = phase { return value }
        return nil
    }

    private var scope: String? {
        guard let status, status.enabled else { return nil }
        return status.scopeRevision
    }

    var canSearch: Bool {
        scope != nil && review == nil && results != .searching && LibraryQuery(query) != nil
    }

    func leave() {
        visible = false
        invalidate()
    }

    private func invalidate() {
        revision &+= 1
        statusTask?.cancel()
        statusTask = nil
        known = nil
        reset()
        if operation == nil { phase = .checking }
    }

    func reconnect() async {
        guard !Task.isCancelled else { return }
        visible = true
        invalidate()
        let request = revision
        await operation?.value
        guard request == revision, !Task.isCancelled else { return }
        await load()
    }

    @discardableResult
    func load() async -> Bool {
        guard visible, operation == nil, !Task.isCancelled else { return false }
        if let statusTask { return await statusTask.value }
        if case .unknown = phase { phase = .checking }
        let request = revision
        let read = Task {
            defer { if request == revision { statusTask = nil } }
            guard !Task.isCancelled else { return false }
            do {
                guard case let .status(fresh) = try await send(.status) else { throw CoreError.notFound }
                guard request == revision, !Task.isCancelled else { return false }
                if known?.enabled != fresh.enabled || known?.scopeRevision != fresh.scopeRevision { reset() }
                known = fresh
                phase = .available(fresh)
                if case let .found(page) = results { show(page) }
                return true
            } catch {
                guard request == revision, !Task.isCancelled else { return false }
                clearResults()
                review = nil
                phase = .unknown("Heron couldn’t check search access. Results are hidden.")
                return false
            }
        }
        statusTask = read
        return await read.value
    }

    private func verify(_ expected: String) async -> Bool {
        if let pending = statusTask {
            guard await pending.value, !Task.isCancelled, scope == expected else { return false }
        }
        guard await load(), !Task.isCancelled else { return false }
        return scope == expected
    }

    func watchScan(interval: Duration? = nil) async {
        while visible, status?.state == .scanning {
            let delay = interval ?? .seconds(ProcessInfo.processInfo.isLowPowerModeEnabled ? 5 : 2)
            let tolerance: Duration? = interval == nil ? .milliseconds(250) : nil
            do { try await Task.sleep(for: delay, tolerance: tolerance) } catch { return }
            guard visible, status?.state == .scanning, !Task.isCancelled else { return }
            await load()
        }
    }

    func requestToggle(_ on: Bool) {
        guard let status, status.enabled != on else { return }
        cancelDraft()
        review = on ? .enable : .disable
    }

    func cancelReview() {
        review = nil
    }

    func confirm(_ choice: Review) {
        guard review == choice, let status, status.enabled == (choice == .disable) else { return }
        change(choice == .enable ? .enable : .disable)
    }

    func refresh() {
        guard review == nil, let status, status.enabled, status.state != .scanning, status.backgroundPaused != true else { return }
        change(.refresh)
    }

    func stop() {
        guard review == nil, status?.state == .scanning else { return }
        change(.stop)
    }

    private func change(_ command: LibraryCommand) {
        invalidate()
        let request = revision
        phase = .changing(command)
        operation = Task {
            defer { operation = nil }
            do {
                guard case let .status(fresh) = try await send(.change(command)) else { throw CoreError.notFound }
                guard request == revision else { phase = .checking; return }
                known = fresh
                phase = .available(fresh)
            } catch {
                guard request == revision else { phase = .checking; return }
                phase = .unknown("Heron couldn’t confirm the change. Check the current status before trying again.")
            }
        }
    }

    func search() {
        guard canSearch, let expected = scope, let text = LibraryQuery(query, scopeRevision: expected) else { return }
        let request = LibraryRequest.search(query: text, source: source)
        clearResults()
        results = .searching
        searchTask = Task {
            guard !Task.isCancelled else { return }
            do {
                guard case let .results(page) = try await send(request) else { throw CoreError.notFound }
                guard !Task.isCancelled else { return }
                let verified = await verify(expected)
                guard !Task.isCancelled else { return }
                guard verified, page.scopeRevision == expected else {
                    reset()
                    phase = .unknown("Search access changed. Check the current status before searching again.")
                    return
                }
                show(page)
            } catch {
                guard !Task.isCancelled else { return }
                results = .failed
                await load()
            }
        }
    }

    private func show(_ page: LibraryResults) {
        results = page.macScanInProgress == true && status?.state != .scanning ? .scanUpdated : .found(page)
    }

    func clearResults() {
        searchTask?.cancel()
        searchTask = nil
        results = .idle
        cancelDraft()
    }

    func cancelDraft() {
        draftTask?.cancel()
        draftTask = nil
        drafting = nil
        draftProblem = nil
    }

    private func reset() {
        clearResults()
        query = ""
        source = .all
        review = nil
    }

    func prepareDraft(for app: LibrarySourceStatus, using draft: @escaping @MainActor (String) -> Bool) {
        guard let expected = scope, review == nil, drafting == nil, status?.sources.contains(app) == true, app.canAskInChat,
              let query = LibraryQuery(query) else { return }
        drafting = app.id
        draftProblem = nil
        draftTask = Task {
            let verified = await verify(expected)
            guard !Task.isCancelled else { return }
            drafting = nil
            guard verified, review == nil, status?.sources.contains(where: {
                $0.id == app.id && $0.name == app.name && $0.canAskInChat
            }) == true else {
                draftProblem = "Check this app’s access before drafting a new chat."
                return
            }
            let text = "Search \(app.name) for “\(query.text)”. Show the matches and where to find them. Don’t change anything."
            if !draft(text) {
                draftProblem = "Finish your current chat or save its draft and attachments, then try again."
            }
        }
    }
}

extension LibrarySourceStatus {
    var canAskInChat: Bool {
        guard state == .onRequest, id.hasPrefix("app:"), id.count > 4,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.rangeOfCharacter(from: .controlCharacters) == nil, !name.contains("://") else { return false }
        return id.dropFirst(4).utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
}

extension AppModel {
    var libraryDraftIssue: String? {
        if showsSetup { return "Finish setup before reviewing a chat draft." }
        if recap.isOpen { return "Close the recap before reviewing a chat draft." }
        return nil
    }

    var newChatDraftIssue: String? {
        if link.isLocked { return "Unlock this Mac before starting a chat." }
        if let libraryDraftIssue { return libraryDraftIssue }
        if let issue = TourLink.page(.chat).unavailableReason(in: self) { return issue }
        if incoming.isTalking() || incoming.ringing != nil { return "Finish the call before starting a chat." }
        if chat.isRunning || chat.isStopping || chat.isHoldingEvents || chat.loadState == .loading
            || !chat.waiting.isEmpty || chat.textPending || chat.readingAttachments > 0 {
            return "Wait for the current chat action to finish."
        }
        if !chat.composer.isEmpty || !chat.attachments.isEmpty || chat.textPreview != nil || chat.chosenWork != nil {
            return "Send or clear your draft and attachments in Chat first."
        }
        if chat.currentSessionID == nil && chat.projectID != nil { return "Finish the project draft in Chat first." }
        return nil
    }

    func prepareLibraryDraft(_ message: String) -> Bool {
        guard newChatDraftIssue == nil else { return false }
        newConversation()
        chat.selectMainAgent()
        chat.composer = message
        return true
    }
}
