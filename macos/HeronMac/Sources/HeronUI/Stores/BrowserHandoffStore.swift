import Foundation
import Observation
import HeronCore

/// "Heron needs you in the browser": a run met a CAPTCHA, a two-factor code, a passkey or a sign-in, gave the owner
/// the window, and is waiting. The card shows the site and the reason. "Hand back to Heron" lets the run continue.
/// Handing back approves nothing and clears no taint; every later action asks as it would have.
@MainActor
@Observable
public final class BrowserHandoffStore {
    public let client: any CoreClientProtocol
    public private(set) var waiting: BrowserWaiting?
    public private(set) var isHandingBack = false
    /// Why the last hand-back failed, shown on the card.
    public private(set) var error: String?

    public init(client: any CoreClientProtocol) { self.client = client }

    /// What the core said in its `browser_waiting` event.
    public func apply(_ waiting: BrowserWaiting?) {
        self.waiting = waiting
        if waiting == nil { error = nil }
    }

    /// After a reconnect: ask the core, since an event may have been missed.
    public func refresh() async {
        if let now = try? await client.browserWaiting() { waiting = now } else { waiting = nil }
    }

    public func handBack() async {
        isHandingBack = true
        defer { isHandingBack = false }
        do {
            try await client.handBrowserBack()
            waiting = nil
            error = nil
        } catch {
            self.error = describe(error)
        }
    }
}

/// The words on the card. Public so tests check them directly.
public enum BrowserHandoffCopy {
    public static let title = "Heron needs you in the browser"
    public static let handBack = "Hand back to Heron"

    public static func body(_ w: BrowserWaiting) -> String {
        let site = w.site.isEmpty ? "A page" : w.site
        return "\(site) needs \(w.reason.label). Finish it in the browser window, then hand it back. Heron doesn't solve or type these, and handing back approves nothing."
    }
}

/// Settings › Permissions › Saved logins: the logins Heron may type, each bound to one https site and one Keychain
/// or 1Password item. The secret is never shown or sent here; Heron reads it on this Mac when a fill is approved.
@MainActor
@Observable
public final class SavedLoginsStore {
    public let client: any CoreClientProtocol
    public private(set) var logins: [SavedLogin] = []
    public private(set) var loadState: LoadState = .idle
    public private(set) var error: String?
    public private(set) var isSaving = false
    /// The login whose Remove was pressed; nothing changes until `confirmRemoval()`.
    public private(set) var pendingRemoval: SavedLogin?
    /// What "Forget site" last did, such as "Forgot github.com (3 cookies)."
    public private(set) var forgetNote: String?

    // The add form.
    public var draftID = ""
    public var draftLabel = ""
    public var draftSite = "https://"
    public var draftUsesOnePassword = false
    public var draftItem = ""
    public var draftAccount = ""
    public var forgetSite = "https://"

    public init(client: any CoreClientProtocol) { self.client = client }

    public func load() async {
        loadState = .loading
        do {
            logins = try await client.savedLogins()
            loadState = .loaded
        } catch {
            loadState = .failed(describe(error))
        }
    }

    /// The draft as a login, or the reason it isn't one yet. The core checks again.
    public func draft() -> Result<SavedLogin, SavedLoginDraftError> {
        let id = draftID.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = draftLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = draftItem.trimmingCharacters(in: .whitespacesAndNewlines)
        let extra = draftAccount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.allSatisfy({ $0.isLowercase || $0.isNumber || $0 == "-" || $0 == "_" }), id.count <= 48, !id.hasPrefix("-") else { return .failure(.id) }
        guard !label.isEmpty else { return .failure(.label) }
        guard let url = URL(string: draftSite.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https", let host = url.host, !host.isEmpty else { return .failure(.site) }
        guard !item.isEmpty, !item.hasPrefix("-") else { return .failure(.item) }
        let origin = url.port.map { "https://\(host.lowercased()):\($0)" } ?? "https://\(host.lowercased())"
        let vault: SavedLoginVault = draftUsesOnePassword ? .onePassword(item: item, vault: extra.isEmpty ? nil : extra) : .keychain(service: item, account: extra.isEmpty ? nil : extra)
        return .success(SavedLogin(id: id, label: label, site: origin, vault: vault))
    }

    public func add() async {
        let login: SavedLogin
        switch draft() {
        case .success(let l): login = l
        case .failure(let why):
            error = why.message
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            logins = try await client.saveLogin(login)
            draftID = ""; draftLabel = ""; draftSite = "https://"; draftItem = ""; draftAccount = ""
            error = nil
        } catch {
            self.error = describe(error)
        }
    }

    public func askToRemove(_ login: SavedLogin) {
        pendingRemoval = login
        error = nil
    }

    public func cancelRemoval() { pendingRemoval = nil }

    public func confirmRemoval() async {
        guard let login = pendingRemoval else { return }
        pendingRemoval = nil
        isSaving = true
        defer { isSaving = false }
        do {
            logins = try await client.deleteLogin(id: login.id)
            error = nil
        } catch CoreError.notFound {
            error = nil
            await load()
        } catch {
            self.error = describe(error)
        }
    }

    /// Clear one site's cookies and data in Heron's browser, so the next visit is signed out.
    public func forget() async {
        let site = forgetSite.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: site), let host = url.host, !host.isEmpty, ["http", "https"].contains(url.scheme ?? "") else {
            forgetNote = "Type the site's address, such as https://github.com."
            return
        }
        do {
            let removed = try await client.forgetBrowserSite(site)
            forgetNote = "Forgot \(host) in Heron's browser (\(removed) \(removed == 1 ? "cookie" : "cookies"))."
            forgetSite = "https://"
        } catch {
            forgetNote = describe(error)
        }
    }
}

public enum SavedLoginDraftError: Error, Equatable, Sendable {
    case id, label, site, item

    public var message: String {
        switch self {
        case .id: "Give it a short id in lowercase letters, digits, - or _, such as work-github."
        case .label: "Give it a name you'll recognise on the approval."
        case .site: "Type the https:// site it's for, such as https://github.com."
        case .item: "Name the Keychain item or 1Password item that holds it."
        }
    }
}

/// The words around saved logins. Public so tests check them directly.
public enum SavedLoginCopy {
    public static let intro = "Heron types one of these only on its site, over https, after you approve it at this Mac. It reads the secret from the Keychain or 1Password on this Mac and never shows it."

    public static func row(_ login: SavedLogin) -> String {
        "\(login.site.replacingOccurrences(of: "https://", with: "")) · \(login.vault.source): \(login.vault.item)"
    }

    public static func removalSentence(_ login: SavedLogin) -> String {
        "Heron will stop offering “\(login.label)” on \(login.site.replacingOccurrences(of: "https://", with: "")). The secret stays in \(login.vault.source)."
    }
}
