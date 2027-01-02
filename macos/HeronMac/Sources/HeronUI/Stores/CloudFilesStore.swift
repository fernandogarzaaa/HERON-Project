import Foundation
import HeronCore
import Observation

@MainActor
@Observable
final class CloudFilesStore {
    enum Phase: Equatable {
        case setup, signingIn, ready(String), loading(String)
    }

    typealias Send = @MainActor (CloudFilesRequest) async throws -> CloudFilesResponse

    private let send: Send
    @ObservationIgnored private var session: String?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private(set) var operation: Task<Void, Never>?

    private(set) var provider: OAuthProviderID = .microsoft
    private(set) var phase: Phase = .setup
    private(set) var files: [CloudFile] = []
    private(set) var cursor: String?
    private(set) var incomplete = false
    private(set) var searched = false
    private(set) var openedWithoutKey = false
    private(set) var message: String?
    var consent = false
    var clientID = "" { didSet { if oldValue != clientID { consent = false } } }
    /// Google only. Sent once with the sign-in, then cleared.
    var clientSecret = ""
    var query = "" {
        didSet {
            if oldValue != query {
                if case .loading = phase { cancel() }
                clearResults()
            }
        }
    }

    init(send: @escaping Send) {
        self.send = send
    }

    var name: String { provider == .microsoft ? "OneDrive" : "Google Drive" }

    var canSearch: Bool {
        guard case .ready = phase else { return false }
        return !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && query.unicodeScalars.count <= 160
    }

    func choose(_ provider: OAuthProviderID) {
        guard provider != self.provider else { return }
        disconnect()
        clientID = ""
        clientSecret = ""
        self.provider = provider
    }

    func connect(_ opener: URLOpener) {
        guard phase == .setup, consent else { return }
        let begin = CloudFilesRequest.begin(provider: provider, clientID: clientID, clientSecret: clientSecret, consent: consent)
        consent = false
        clientSecret = ""
        phase = .signingIn
        message = nil
        revision += 1
        let started = revision
        operation = Task {
            guard revision == started, !Task.isCancelled else { return }
            do {
                guard case let .authorize(id, url) = try await send(begin), !id.isEmpty else { throw CloudFilesIssue.provider }
                guard revision == started else {
                    Task { [send] in _ = try? await send(.disconnect(session: id)) }
                    return
                }
                session = id
                guard accepts(url, authorizing: true), opener.openWithoutRecording(url) else {
                    disconnect()
                    message = SourceCopy.browserWouldNotOpen
                    return
                }
                for _ in 0..<600 {
                    guard revision == started, !Task.isCancelled else { return }
                    let reply = try await send(.status(session: id))
                    guard revision == started else { return }
                    switch reply {
                    case .waiting: try await Task.sleep(for: .seconds(1))
                    case let .ready(label, seconds):
                        guard (1...1800).contains(seconds) else { throw CloudFilesIssue.expired }
                        phase = .ready(label ?? "\(provider.displayName) account")
                        scheduleExpiry(session: id, seconds: seconds)
                        return
                    default: throw CloudFilesIssue.provider
                    }
                }
                throw CloudFilesIssue.expired
            } catch {
                guard revision == started else { return }
                fail(error as? CloudFilesIssue ?? .provider)
            }
        }
    }

    private func scheduleExpiry(session id: String, seconds: Int) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.session == id else { return }
            self.fail(.expired)
        }
    }

    func search() {
        guard canSearch, let session else { return }
        clearResults()
        read(.search(session: session, revision: revision + 1, query: query))
    }

    func more() {
        guard let session, let cursor else { return }
        read(.more(session: session, revision: revision + 1, cursor: cursor))
    }

    func open(_ file: CloudFile, using opener: URLOpener) {
        guard let session, files.contains(file) else { return }
        read(.open(session: session, revision: revision + 1, item: file.id), opener: opener)
    }

    private func read(_ request: CloudFilesRequest, opener: URLOpener? = nil) {
        guard case let .ready(label) = phase else { return }
        phase = .loading(label)
        openedWithoutKey = false
        revision += 1
        let started = revision
        message = nil
        operation = Task {
            guard revision == started, !Task.isCancelled else { return }
            do {
                let reply = try await send(request)
                guard revision == started else { return }
                phase = .ready(label)
                switch (request, reply) {
                case (.search, .page(let rows, let next, let partial)), (.more, .page(let rows, let next, let partial)):
                    files.append(contentsOf: rows)
                    cursor = next
                    incomplete = incomplete || partial
                    searched = true
                case (.open, .original(let url, let keyRemoved)):
                    guard accepts(url, authorizing: false) else { throw CloudFilesIssue.unavailable }
                    if opener?.openWithoutRecording(url) == true {
                        openedWithoutKey = keyRemoved && provider == .google
                    } else {
                        message = SourceCopy.browserWouldNotOpen
                    }
                default: throw CloudFilesIssue.provider
                }
            } catch {
                guard revision == started else { return }
                phase = .ready(label)
                fail(error as? CloudFilesIssue ?? .provider)
            }
        }
    }

    func cancel() {
        if phase == .signingIn { disconnect(); return }
        guard case let .loading(label) = phase, let session else { return }
        let cancelled = revision
        revision += 1
        operation?.cancel()
        phase = .ready(label)
        operation = Task { [send] in _ = try? await send(.cancel(session: session, revision: cancelled)) }
    }

    func disconnect() {
        revision += 1
        if phase != .setup { operation?.cancel() }
        expiry?.cancel()
        expiry = nil
        phase = .setup
        consent = false
        query = ""
        clearResults()
        if let session {
            self.session = nil
            let ended = revision
            operation = Task {
                guard (try? await send(.disconnect(session: session))) != .closed,
                      revision == ended else { return }
                message = "Heron cleared this view but couldn’t confirm disconnection. File access expires within 30 minutes."
            }
        }
    }

    private func clearResults() {
        files = []
        cursor = nil
        incomplete = false
        searched = false
        openedWithoutKey = false
        message = nil
    }

    private func fail(_ issue: CloudFilesIssue) {
        let signingIn = phase == .signingIn
        if signingIn || [.permission, .expired, .consent, .registration, .unfinishedAccount].contains(issue) {
            disconnect()
        }
        switch issue {
        case .registration: message = "Use a separate desktop client ID for file search, and for Google its client secret too. Check its registration and make sure your Mac can verify the existing account settings."
        case .unfinishedAccount: message = "One of your \(provider.displayName) accounts in Connections was not saved completely. Sign in to it again or remove it, then try again."
        case .consent: message = "Allow file search for this session to continue."
        case .expired: message = "This file session ended. Sign in again to search."
        case .permission: message = "File search needs read access. Check the permissions for this app with \(provider.displayName), then try again."
        case .provider: message = "Heron couldn’t complete that request. Check your connection and try again."
        case .throttled: message = "\(name) is busy. Wait a moment before trying again."
        case .invalidQuery: message = "Use up to 160 characters on one line."
        case .unavailable: message = "The original is unavailable or has no safe browser link. Try searching again."
        case .restartSearch:
            cursor = nil
            message = "This page expired. Search again to refresh the results."
        case .cancelled: message = signingIn ? "Sign-in was interrupted. Try again." : "Search cancelled."
        }
    }

    private func accepts(_ url: URL, authorizing: Bool) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              url.fragment == nil, let host = url.host?.lowercased(),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        let params = components.queryItems ?? []
        guard !params.contains(where: { ["resourcekey", "authkey"].contains($0.name.lowercased()) }) else { return false }
        if authorizing {
            let endpoint = provider == .microsoft
                ? ("login.microsoftonline.com", "/common/oauth2/v2.0/authorize", "openid email Files.Read")
                : ("accounts.google.com", "/o/oauth2/v2/auth", "openid email https://www.googleapis.com/auth/drive.metadata.readonly")
            let scopes = params.filter { $0.name == "scope" }
            return host == endpoint.0 && url.path == endpoint.1 && scopes.count == 1
                && scopes.first?.value?.replacingOccurrences(of: "+", with: " ") == endpoint.2
        }
        switch provider {
        case .google: return host == "drive.google.com" || host == "docs.google.com"
        case .microsoft:
            if host == "onedrive.live.com" { return true }
            return host.hasSuffix(".sharepoint.com") && host.split(separator: ".").count == 3
        }
    }
}
