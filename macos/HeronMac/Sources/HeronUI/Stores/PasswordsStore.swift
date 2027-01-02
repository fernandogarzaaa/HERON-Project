import CryptoKit
import Foundation
import Observation
import HeronCore

/// An export the owner dropped, remembered so that exactly that file can be deleted afterwards.
struct PasswordExportFile: Equatable, Sendable {
    /// As large as the core reads.
    static let largest = 32 * 1024 * 1024

    let url: URL
    private let digest: SHA256.Digest

    var name: String { url.lastPathComponent }

    static func open(_ dropped: URL) throws -> (file: PasswordExportFile, data: Data) {
        // A link would be deleted in place of the passwords it points to.
        let url = dropped.resolvingSymlinksInPath()
        let about = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard about.isRegularFile == true else { throw CoreError.failed("That is a folder. Drop the exported file itself.") }
        guard about.fileSize ?? 0 <= largest else { throw CoreError.failed("That file is too large to be a password export (the limit is 32 MB).") }
        let data = try Data(contentsOf: url)
        return (PasswordExportFile(url: url, digest: SHA256.hash(data: data)), data)
    }

    /// Deletes the file, not to the Trash. A file that changed since it was read is left alone.
    func delete() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard try SHA256.hash(data: Data(contentsOf: url)) == digest else {
            throw CoreError.failed("“\(name)” changed since Heron read it, so Heron left it alone. Delete it in Finder.")
        }
        try FileManager.default.removeItem(at: url)
    }
}

/// The Passwords page: the logins Heron can sign in with, adding one, and importing an export.
@MainActor
@Observable
public final class PasswordsStore {
    public let client: any CoreClientProtocol
    public private(set) var list = PasswordList()
    public private(set) var hasLoaded = false
    public private(set) var loadError: String?
    public private(set) var error: String?
    public private(set) var isBusy = false
    public var search = ""

    // Adding or changing a login
    public private(set) var isEditing = false
    /// The login being changed, or nil while adding one.
    public private(set) var editing: StoredLogin?
    public var site = ""
    public var username = ""
    public var password = ""
    public var label = ""
    public private(set) var formError: String?
    /// The login whose Remove was pressed; nothing changes until `confirmRemoval()`.
    public var pendingRemoval: StoredLogin?

    // Importing
    public private(set) var offer: PasswordImport?
    public private(set) var ticked: Set<Int> = []
    public private(set) var importError: String?
    /// What the last import did, such as "Saved 12 logins."
    public private(set) var importNote: String?
    /// The export, once the import is over. It still holds every password as plain text.
    private(set) var leftover: PasswordExportFile?
    private var file: PasswordExportFile?

    public init(client: any CoreClientProtocol) { self.client = client }

    public func load() async {
        do {
            list = try await client.passwordList()
            loadError = nil
        } catch {
            if !calledOff(error) { loadError = describe(error) }
        }
        hasLoaded = true
    }

    public var ours: [StoredLogin] { list.logins.filter(\.isInHeronsVault) }
    /// Logins linked to a Keychain or 1Password item, which Settings › Permissions manages.
    public var linkedCount: Int { list.logins.count - ours.count }

    /// A search in use stays on screen, also when removing a login makes the list short.
    public var showsSearch: Bool { ours.count > 8 || !search.isEmpty }

    public var shown: [StoredLogin] {
        let wanted = search.trimmingCharacters(in: .whitespaces)
        let sorted = ours.sorted { ($0.host, $0.vault.username ?? "") < ($1.host, $1.vault.username ?? "") }
        guard !wanted.isEmpty else { return sorted }
        return sorted.filter { login in
            [login.host, login.label, login.vault.username ?? ""].contains { $0.localizedCaseInsensitiveContains(wanted) }
        }
    }

    // MARK: One login

    public func startAdding() {
        endEditing()
        isEditing = true
    }

    public func startChanging(_ login: StoredLogin) {
        endEditing()
        editing = login
        site = login.host
        username = login.vault.username ?? ""
        label = login.label
        isEditing = true
    }

    /// Closes the form and forgets what was typed.
    public func endEditing() {
        isEditing = false
        editing = nil
        site = ""; username = ""; password = ""; label = ""
        formError = nil
    }

    public var canSave: Bool {
        !isBusy && !site.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (editing != nil || !password.isEmpty)
    }

    public func save() async {
        guard canSave else { return }
        let site = site.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        isBusy = true
        defer { isBusy = false }
        do {
            if let login = editing {
                // Only what changed is sent, so a name Heron made up is not taken for the owner's.
                list = try await client.changePassword(id: login.id, PasswordDraft(
                    label: label == login.label ? nil : label, site: site == login.host ? nil : site,
                    username: username == login.vault.username ? nil : username, password: password.isEmpty ? nil : password))
            } else {
                list = try await client.addPassword(PasswordDraft(label: label, site: site, username: username, password: password))
            }
            endEditing()
        } catch {
            formError = describe(error)
        }
    }

    public func confirmRemoval() async {
        guard let login = pendingRemoval else { return }
        pendingRemoval = nil
        isBusy = true
        defer { isBusy = false }
        do {
            list = try await client.removePassword(id: login.id)
            error = nil
        } catch CoreError.notFound {
            await load()
        } catch {
            self.error = describe(error)
        }
    }

    // MARK: Importing

    /// Reads an export and shows what is in it. Nothing is saved yet.
    public func take(_ urls: [URL]) async {
        guard offer == nil, !isBusy, let url = urls.first else { return }
        importNote = nil
        leftover = nil
        guard urls.count == 1 else {
            importError = "Drop one file at a time."
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let (file, data) = try await Task.detached { try PasswordExportFile.open(url) }.value
            let offer = try await client.readPasswordExport(data)
            self.file = file
            self.offer = offer
            // Replacing a saved password is the owner's choice, one by one.
            ticked = Set(offer.rows.filter { $0.state == "new" }.map(\.row))
            importError = nil
        } catch {
            importError = describe(error)
        }
    }

    public func setTicked(_ row: PasswordImport.Row, _ on: Bool) {
        guard row.canSave else { return }
        if on { ticked.insert(row.row) } else { ticked.remove(row.row) }
    }

    /// Ticks or unticks every row of one kind.
    public func setAll(_ state: String, _ on: Bool) {
        for row in offer?.rows ?? [] where row.state == state { setTicked(row, on) }
    }

    public func saveImport() async {
        guard let offer, !ticked.isEmpty, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            list = try await client.savePasswordImport(id: offer.id, rows: ticked.sorted())
            importNote = PasswordsCopy.saved(list.saved)
            endImport()
        } catch {
            importError = describe(error)
        }
    }

    public func cancelImport() async {
        guard let offer else { return }
        importNote = nil
        endImport()
        try? await client.cancelPasswordImport(id: offer.id)
    }

    private func endImport() {
        offer = nil
        ticked = []
        importError = nil
        leftover = file
        file = nil
    }

    public func deleteExport() async {
        guard let leftover else { return }
        do {
            try await Task.detached { try leftover.delete() }.value
            importNote = "Deleted “\(leftover.name)” for good. " + PasswordsCopy.copies
            importError = nil
            self.leftover = nil
        } catch {
            importError = describe(error)
        }
    }

    public func keepExport() {
        leftover = nil
        importNote = nil
        importError = nil
    }

    // MARK: The approval

    /// The line that names the account of a sign-in. It also says when Heron doesn't know it.
    public func accountLine(for request: ApprovalRequest) -> String? {
        guard hasLoaded, PasswordsCopy.signIn(request) != nil else { return nil }
        return account(for: request).map { "As \($0)" } ?? "Heron can't tell which account this login is for."
    }

    /// Which account a sign-in uses, for the approval on this Mac. The core never sends the username with the request.
    public func account(for request: ApprovalRequest) -> String? {
        guard let asked = PasswordsCopy.signIn(request), let login = ours.first(where: { $0.id == asked.login }),
              let username = login.vault.username, !username.isEmpty else { return nil }
        let short = PasswordsCopy.start(of: username)
        let same = ours.contains { $0.id != login.id && $0.host == login.host && PasswordsCopy.start(of: $0.vault.username ?? "") == short }
        return same ? username : short
    }
}

/// The words of the Passwords page. Public so tests check them directly.
public enum PasswordsCopy {
    public static let intro = "Heron can sign in to websites with these. It asks you first, unless you chose “Always allow”, and types a login only on the site it belongs to. The AI model never gets your passwords."
    public static let kept = "They are encrypted on this Mac, and the key is only in its Keychain. A backup or another Mac can't open them without that key, so keep your password manager too."
    public static let plain = "An export holds all your passwords as plain text. Heron offers to delete it after the import."
    public static let copies = "Backups and synced folders, such as Time Machine or iCloud Drive, may still have a copy."

    public static func leftover(_ name: String) -> String {
        "“\(name)” still holds your passwords as plain text. Anyone who opens it can read them. Deleting it skips the Trash and can't be undone."
    }

    public static func saved(_ saved: PasswordList.Saved?) -> String {
        guard let saved else { return "Saved." }
        func logins(_ n: Int) -> String { "\(n) \(n == 1 ? "login" : "logins")" }
        if saved.updated == 0 { return "Saved \(logins(saved.added))." }
        if saved.added == 0 { return "Updated \(logins(saved.updated))." }
        return "Saved \(logins(saved.added)) and updated \(saved.updated)."
    }

    public static func found(_ offer: PasswordImport) -> String {
        let new = offer.rows.filter { $0.state == "new" }.count
        let changed = offer.rows.filter { $0.state == "changed" }.count
        let saved = offer.rows.filter { $0.state == "saved" }.count
        let skipped = offer.rows.filter { $0.state == "skipped" }.count
        var parts = ["\(new) new"]
        if changed > 0 { parts.append("\(changed) with another password than the saved one") }
        if saved > 0 { parts.append("\(saved) already saved") }
        if skipped > 0 { parts.append("\(skipped) Heron can't use") }
        let others = offer.others > 0 ? " Heron left alone \(offer.others) other \(offer.others == 1 ? "item" : "items"), such as notes and cards." : ""
        return "From \(offer.source): \(parts.joined(separator: ", ")).\(others)"
    }

    /// The site and the login id a sign-in asks about, from the summary the core writes.
    public static func signIn(_ request: ApprovalRequest) -> (site: String, login: String)? {
        guard request.tool == "browser_sign_in", request.summary.hasPrefix("sign in to "),
              let middle = request.summary.range(of: " with saved login ") else { return nil }
        let site = request.summary[..<middle.lowerBound].dropFirst("sign in to ".count)
        return (String(site), String(request.summary[middle.upperBound...]))
    }

    /// The start of a username: enough to tell accounts apart, not the whole of it.
    static func start(of username: String) -> String {
        let name = username.prefix { $0 != "@" }
        let rest = username.dropFirst(name.count)
        return name.count > 3 ? "\(name.prefix(3))…\(rest)" : username
    }
}
