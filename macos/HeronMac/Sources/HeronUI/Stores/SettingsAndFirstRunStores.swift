import Foundation
import Observation
import HeronCore

// MARK: Persona

/// The agent's name and personality (`GET` and `POST /api/persona`). Shown in Settings › Name and character and in
/// the third first-run step.
@MainActor
@Observable
public final class PersonaStore {
    public let client: any CoreClientProtocol
    public private(set) var persona: Persona?
    public var draftName = ""
    public var draftText = ""
    public private(set) var loadState: LoadState = .idle
    public private(set) var saved = false
    @ObservationIgnored var onNameChange: ((String) -> Void)?

    public init(client: any CoreClientProtocol) { self.client = client }

    public var name: String { persona?.name ?? "Heron" }
    public var maxCharacters: Int { persona?.maxCharacters ?? 2000 }
    public var charactersLeft: Int { maxCharacters - draftText.unicodeScalars.count }
    public var isDirty: Bool { draftName != (persona?.name ?? "") || draftText != (persona?.text ?? "") }
    public var nameProblem: String? { Persona.nameProblem(draftName) }
    public var canSave: Bool { !loadState.isLoading && isDirty && nameProblem == nil && charactersLeft >= 0 }

    func receive(_ value: Persona, afterSave: Bool = false) {
        let previous = persona
        if afterSave || draftName == (previous?.name ?? "") { draftName = value.name }
        if afterSave || draftText == (previous?.text ?? "") { draftText = value.text }
        persona = value
        saved = afterSave
        loadState = .loaded
        if previous?.name != value.name { onNameChange?(value.name) }
    }

    func updateMainName(_ name: String) {
        guard let previous = persona?.name, previous != name else { return }
        if draftName == previous { draftName = name }
        persona?.name = name
        saved = false
    }

    public func load() async {
        guard !loadState.isLoading else { return }
        loadState = .loading
        let previousName = persona?.name
        do {
            var value = try await client.persona()
            if let newer = persona?.name, newer != previousName { value.name = newer }
            receive(value)
        } catch { loadState = .after(error) }
    }

    @discardableResult
    public func save() async -> Bool {
        guard canSave else { return false }
        saved = false
        loadState = .loading
        let requested = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName = requested == persona?.name ? nil : requested
        let newText = draftText == persona?.text ? nil : draftText
        do {
            let value = try await client.setPersona(name: newName, text: newText)
            if let newName, newName != value.name { throw CoreError.failed("That name wasn't saved. Try a different name.") }
            receive(value, afterSave: true)
            return true
        } catch { loadState = .failed(describe(error)); return false }
    }
}

// MARK: Settings

/// A sign-in that is waiting for the browser (Settings › Connectors).
public struct SigningIn: Equatable, Sendable {
    public var provider: OAuthProviderID
    /// The account being signed in again. Nil for "Add another account".
    public var accountID: String?
    /// The core's handle for the sign-in, once `start` has answered.
    public var attempt: String?

    public init(provider: OAuthProviderID, accountID: String? = nil, attempt: String? = nil) {
        self.provider = provider
        self.accountID = accountID
        self.attempt = attempt
    }
}

/// What the Disconnect confirm sheet is about: a source, or one account of Google or Microsoft.
public enum PendingDisconnect: Equatable, Identifiable, Sendable {
    case source(ConnectionInfo)
    case account(OAuthProviderID, OAuthAccount)

    /// A source's id, or an account's key (`"<provider>:<id>"`): what the busy set and the error map use for it.
    public var id: String {
        switch self {
        case .source(let row): return row.id
        case .account(let provider, let account): return provider.accountKey(account.id)
        }
    }
}

public extension OAuthProviderID {
    /// The key the store's busy set, error map and notices use for one account: `"google:<id>"`.
    func accountKey(_ accountID: String) -> String { "\(rawValue):\(accountID)" }
}

public enum SettingsTab: String, CaseIterable, Sendable, Identifiable {
    case general, heron, appearance, model, permissions, connections, phone, usage, voice, agentLink, virtualMachine, headsUps
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .general: "General"
        case .heron: "Name and character"
        case .appearance: "Look"
        case .model: "AI accounts"
        case .permissions: "Permissions"
        case .connections: "Connectors"
        case .phone: "iPhone"
        case .usage: "Usage and limits"
        case .voice: "Voice"
        case .agentLink: "Agent Link"
        case .virtualMachine: "Virtual machine"
        case .headsUps: "Heads-ups"
        }
    }
    public var symbol: String {
        switch self {
        case .general: "gearshape"
        case .heron: "person.crop.circle"
        case .appearance: "paintpalette"
        case .model: "cpu"
        case .permissions: "hand.raised"
        case .connections: "link"
        case .phone: "iphone"
        case .usage: "chart.bar"
        case .voice: "waveform"
        case .agentLink: "eye"
        case .virtualMachine: "desktopcomputer"
        case .headsUps: "bell"
        }
    }
}

@MainActor
@Observable
public final class SettingsStore {
    public let client: any CoreClientProtocol
    let library: LibraryStore
    public private(set) var state: CoreState?
    public private(set) var settings: CoreSettings? {
        didSet {
            for (id, refresh) in localRefreshes where refresh.post == nil && reportedConnection(id)?.connected != true {
                localRefreshes[id] = nil
            }
            for row in settings?.connections ?? [] where row.connectionReported &&
                sourceErrors[row.id] == SourceCopy.connectedButCouldNotRefresh {
                sourceErrors[row.id] = nil
            }
            if case .source(let row) = pendingDisconnect, !canDisconnect(row) {
                pendingDisconnect = nil
            }
        }
    }
    @ObservationIgnored private var memoryRead = 0
    private(set) var savingMemory = false
    private(set) var memoryIssue: String?
    private var memoryValue: Bool?
    var automaticMemory: Bool? {
        loadState == .loaded && !savingMemory ? memoryValue : nil
    }
    public private(set) var providers: [ProviderStatus] = []
    public private(set) var grants: [Grant] = []
    /// Every "never" rule (`GET /api/nevers`), listed in Settings › Permissions.
    public private(set) var nevers: [NeverRule] = []
    /// The rule the user asked to remove; the confirm sheet shows while it is set.
    public private(set) var pendingNeverRemoval: NeverRule?
    /// What went wrong loading the list or removing a rule, shown inline in the "Never" section.
    public private(set) var neverError: String?
    public private(set) var isRemovingNever = false
    /// Sources whose connect or disconnect request is in flight (`ConnectionInfo.id`), for the per-row spinner.
    /// An account's key is `"<provider>:<id>"` (`OAuthProviderID.accountKey`).
    public private(set) var busySources: Set<String> = []
    /// The last connect or disconnect failure per source, in the core's own words, shown inline on that row or its sheet.
    /// A provider's own line (a failed sign-in) is keyed by the provider (`google`); an account row's by its account key.
    public private(set) var sourceErrors: [String: String] = [:]
    /// What the user asked to disconnect, a source or one account; the confirm sheet shows while it is set.
    public private(set) var pendingDisconnect: PendingDisconnect?
    /// Google and Microsoft (`GET /api/oauth`): each provider with its accounts. One sign-in connects Email and Calendar, read-only.
    private var cachedOAuthProviders: [OAuthProviderStatus] = []
    private(set) var oauthStatusUnavailable = false
    private var unconfirmedSync: String?
    public var oauthProviders: [OAuthProviderStatus] { oauthStatusUnavailable ? [] : cachedOAuthProviders }
    @MainActor private final class LocalRefresh {
        var post: Task<Void, Never>?
    }
    @ObservationIgnored private var localRefreshes: [String: LocalRefresh] = [:]
    @ObservationIgnored private var sourceRevision = 0
    @ObservationIgnored private var accountRevision = 0
    /// The one sign-in that is waiting for the browser, across every provider. Nil when none is.
    public private(set) var signingIn: SigningIn?
    /// Accounts (keyed `"<provider>:<id>"`) that just signed in and are being read for the first time.
    public private(set) var syncingAccounts: Set<String> = []
    /// What the last sign-in of an account said when it worked ("Signed in again as…"), keyed by account key.
    public private(set) var accountNotices: [String: String] = [:]
    /// True after "Use your Mac's Calendar" was refused: the row then offers System Settings.
    public private(set) var localCalendarDenied = false
    public let localCalendar: any LocalCalendarAccess
    /// Why "Use your Mac's Mail" last failed, so the row offers the right System Settings pane.
    public private(set) var localMailProblem: LocalMailProblem?
    public let localMail: any LocalMailAccess
    /// How often the sign-in is checked, and how long Heron waits (the core's sign-in expires after ten minutes).
    public var pollInterval: Duration = .seconds(2)
    public var signInTimeout: Duration = .seconds(600)
    /// nil means the real `Task.sleep`, called inline in `signIn`. Not a stored default closure `{ try await Task.sleep(for: $0) }`:
    /// calling that aborts the macOS 26 runtime ("freed pointer was not the last allocation") when it returns.
    @ObservationIgnored private let sleep: (@Sendable (Duration) async throws -> Void)?
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    public private(set) var usage: UsageReport?
    /// Why the token saver could not be switched, shown under its toggle in Settings › Usage and limits.
    public private(set) var axiomError: String?
    /// Why the spending limits could not be saved, shown beside their button in Settings › Usage and limits.
    public private(set) var spendingError: String?
    /// Paid requests the owner still has to look up on the provider's bill.
    public private(set) var unconfirmedCosts: [UnconfirmedCost] = []
    public private(set) var unconfirmedCostError: String?
    public private(set) var isSettlingCost = false
    /// Whether the Rust toolchain a sandboxed command reaches is still the one the owner trusted (`GET /api/toolchain`).
    public private(set) var toolchain: ToolchainStatus?
    /// Why the toolchain could not be read or trusted, in the core's words, shown inline in Settings › Permissions › Sandbox.
    public private(set) var toolchainError: String?
    public private(set) var isTrustingToolchain = false
    /// Why the last egress or port change was refused, shown inline beside the lists.
    public private(set) var sandboxError: String?
    public private(set) var isChangingSandbox = false
    /// What is typed for the lists of hosts and ports and not added yet.
    public var hostDraft = ""
    public var portDraft = ""
    public private(set) var loadState: LoadState = .idle
    public private(set) var error: String?
    /// The macOS login item (`GET /api/service`). False until the settings screen asks.
    public private(set) var launchAtLogin = false
    /// Why installing or removing the login item failed, shown under the toggle.
    public private(set) var launchError: String?
    /// Why unrestricted mode wasn't turned on, shown under its switch.
    public private(set) var unrestrictedError: String?
    /// Asks the Mac to confirm its owner. Replaced in tests, which have nobody to ask.
    @ObservationIgnored public var confirmOwner: @Sendable (String) async -> OwnerCheck = { await OwnerCheck.ask($0) }
    /// Settings › Voice (`GET /api/voices` and the speech keys of `GET /api/settings`). The listing is nil until the core
    /// has answered; the picker then falls back on `VoiceCatalog`.
    public internal(set) var voiceListing: VoiceListing?
    /// Heron's own voice, as the core has it.
    public internal(set) var voice: AgentVoice = .kokoroDefault
    public private(set) var readRepliesAloud = false
    @ObservationIgnored var speechRevision = 0
    @ObservationIgnored var savingSpeechPreference = false
    /// The espeak-ng the owner confirmed, as an absolute path. Empty is off.
    public internal(set) var espeakPath = ""
    /// An espeak-ng that Find located and the owner has not confirmed yet.
    public internal(set) var espeakCandidate: String?
    public internal(set) var espeakNote: String?
    public internal(set) var voiceError: String?
    /// Find looks at these absolute paths and nowhere else. It never searches `PATH`, which another program could change.
    @ObservationIgnored public var espeakLocations = ["/opt/homebrew/bin/espeak-ng", "/usr/local/bin/espeak-ng", "/opt/local/bin/espeak-ng"]
    @ObservationIgnored public var isExecutableFile: @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }

    /// Settings › AI accounts: installing a CLI that is not on this Mac.
    @ObservationIgnored public private(set) var installer: InstallStore!

    /// Settings › AI accounts and the first-run guide: signing in to Claude Code or Codex.
    @ObservationIgnored public private(set) var signIn: ProviderSignInStore!

    /// Settings › Voice: the voices that can be downloaded.
    @ObservationIgnored public private(set) var voicePacks: VoicePackStore!

    public init(client: any CoreClientProtocol, localCalendar: any LocalCalendarAccess = SystemCalendarAccess(),
                localMail: any LocalMailAccess = SystemMailAccess(),
                sleep: (@Sendable (Duration) async throws -> Void)? = nil) {
        self.client = client
        self.library = LibraryStore(client: client)
        self.localCalendar = localCalendar
        self.localMail = localMail
        self.sleep = sleep
        self.installer = InstallStore(client: client, sleep: sleep, onChange: { [weak self] in await self?.reloadProviders() })
        self.signIn = ProviderSignInStore(client: client, sleep: sleep, onChange: { [weak self] in await self?.reloadProviders() })
        self.voicePacks = VoicePackStore(client: client, sleep: sleep, onChange: { [weak self] in await self?.loadVoice() })
    }

    // MARK: Working folder

    /// The folder just picked, until the owner confirms or cancels it.
    public private(set) var folderChoice: String?
    /// A saved folder the core works in from its next start.
    public private(set) var folderWaiting: String?
    public private(set) var folderError: String?
    /// The folder the core did not take, so choosing again starts there.
    public private(set) var folderRefused: String?
    @ObservationIgnored var homeFolder = FileManager.default.homeDirectoryForCurrentUser
    /// The folder the running core works in.
    public var workspace: String? { settings?.workspace ?? state?.workspace }

    public func pickFolder(_ folder: URL) {
        (folderChoice, folderError, folderRefused) = (nil, nil, nil)
        let path = Self.folderPath(folder.path), home = Self.folderPath(homeFolder.path)
        if path == "/" || path == home || home.hasPrefix(path + "/") {
            folderError = "That folder holds everything of yours. Choose a folder inside it."
            return
        }
        guard path != Self.folderPath(folderWaiting ?? workspace ?? "") else { return }
        folderChoice = path
    }

    public func cancelFolder() { folderChoice = nil }

    /// Saves the picked folder. The core works in it once it has started again. The dialog passes the folder it showed,
    /// because closing it takes the choice back.
    @discardableResult
    public func confirmFolder(_ shown: String? = nil) async -> Bool {
        guard let folder = shown ?? folderChoice else { return false }
        folderChoice = nil
        do {
            try await client.setWorkspace(folder)
            folderError = nil
            folderWaiting = folder == Self.folderPath(workspace ?? "") ? nil : folder
            return true
        } catch {
            (folderError, folderRefused) = (describe(error), folder)
            return false
        }
    }

    /// Reads which folder the core works in now, after it may have started again.
    public func checkFolder() async {
        guard let waiting = folderWaiting else { return }
        await reloadSettings()
        if let workspace, Self.folderPath(workspace) == waiting { folderWaiting = nil }
    }

    private static func folderPath(_ path: String) -> String {
        path.isEmpty ? "" : URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: Conversation expiry

    /// What Settings › General offers for `conversations_expire_after_days`. The core accepts exactly these.
    public static let expiryChoices: [(days: Int, label: String)] = [(0, "Never"), (7, "After 7 days"), (30, "After 30 days"), (90, "After 90 days")]
    public var conversationExpiryDays: Int { settings?.conversationsExpireAfterDays ?? 0 }
    public private(set) var expiryError: String?
    /// A time that deletes more than now, until the owner says yes.
    public var expiryAsk: Int?

    public func chooseConversationExpiry(days: Int) async {
        let now = conversationExpiryDays
        if days > 0, now == 0 || days < now { expiryAsk = days } else { await setConversationExpiry(days: days) }
    }

    /// Posts the choice, then reads the setting back so the picker shows what the core kept.
    public func setConversationExpiry(days: Int) async {
        do {
            try await client.setConversationsExpireAfterDays(days)
            expiryError = nil
        } catch {
            expiryError = describe(error)
        }
        await readSettings()
    }

    public func refreshLaunchAtLogin() async {
        if let on = try? await client.backgroundService() { launchAtLogin = on }
    }

    public func setLaunchAtLogin(_ on: Bool) async {
        do {
            try await client.setBackgroundService(on)
            launchAtLogin = on
            launchError = nil
        } catch {
            launchError = describe(error)
        }
    }

    public var sandboxOn: Bool { state?.sandboxOn ?? false }
    public var mode: PermissionMode { settings?.mode ?? state?.mode ?? .ask }
    public var ruleNotices: [RuleNotice] { settings?.ruleNotices ?? [] }
    public var unrestricted: Bool { settings?.unrestricted ?? state?.unrestricted ?? false }
    public var unrestrictedMode: UnrestrictedMode? { settings?.unrestrictedMode ?? state?.unrestrictedMode }

    @ObservationIgnored private var latestUnrestricted: (revision: Int, active: Bool, window: UnrestrictedMode?) = (0, false, nil)

    func updateUnrestricted(_ active: Bool, window: UnrestrictedMode?) {
        latestUnrestricted = (latestUnrestricted.revision + 1, active, window)
        applyUnrestricted()
    }

    private func applyUnrestricted() {
        let (_, active, window) = latestUnrestricted
        if let current = settings, current.unrestricted != active || current.unrestrictedMode != window {
            settings?.unrestricted = active
            settings?.unrestrictedMode = window
        }
        if let current = state, current.unrestricted != active || current.unrestrictedMode != window {
            state?.unrestricted = active
            state?.unrestrictedMode = window
        }
    }

    func beginSpeechRead() -> Int? {
        guard !savingSpeechPreference else { return nil }
        speechRevision += 1
        return speechRevision
    }

    func applySpeechRead(_ fresh: CoreSettings, at revision: Int?) {
        let reported = revision == speechRevision && !fresh.unreported.contains(.readRepliesAloud)
        updateSpeechPreference(reported ? fresh.readRepliesAloud : readRepliesAloud)
    }

    func updateSpeechPreference(_ enabled: Bool) {
        readRepliesAloud = enabled
        if let settings, !settings.unreported.contains(.readRepliesAloud), settings.readRepliesAloud != enabled {
            self.settings?.readRepliesAloud = enabled
        }
    }

    private func beginSourceRead() -> Int {
        sourceRevision &+= 1
        return sourceRevision
    }

    private func applySettings(_ fresh: CoreSettings, sourceRead: Int) {
        var current = fresh
        if sourceRead != sourceRevision {
            current.connections = settings?.connections ?? []
            if let settings { current.workFolders = settings.workFolders }
        }
        settings = current
    }

    @discardableResult
    private func readSettings(clearSourcesOnFailure: Bool = false) async -> Bool {
        let sourceRead = beginSourceRead()
        let memoryStamp = beginMemoryRead()
        let revision = latestUnrestricted.revision
        let speechRead = beginSpeechRead()
        guard let fresh = try? await client.settings() else {
            if clearSourcesOnFailure, sourceRead == sourceRevision { settings?.connections = [] }
            acceptMemory(nil, at: memoryStamp)
            return false
        }
        applySettings(fresh, sourceRead: sourceRead)
        applySpeechRead(fresh, at: speechRead)
        if revision != latestUnrestricted.revision { applyUnrestricted() }
        acceptMemory(fresh.autoMemory, at: memoryStamp)
        return true
    }

    /// Reads the settings again after something outside this page changed them.
    public func reloadSettings() async {
        if settings != nil { await readSettings() }
    }

    /// Turns unrestricted mode on, once the Mac has confirmed its owner.
    private func beginMemoryRead() -> Int? {
        guard !savingMemory else { return nil }
        memoryRead += 1
        return memoryRead
    }

    private func acceptMemory(_ value: Bool?, at read: Int?) {
        guard read == memoryRead else {
            settings?.autoMemory = memoryValue
            return
        }
        memoryValue = value
        memoryIssue = value == nil ? "Couldn’t confirm whether conversation memory is on." : nil
    }

    func setAutomaticMemory(_ enabled: Bool) async {
        guard let current = automaticMemory, current != enabled else { return }
        savingMemory = true
        memoryRead += 1
        memoryIssue = nil
        defer { savingMemory = false }
        do {
            try await client.setAutomaticMemory(enabled)
            let confirmed = try await client.settings().autoMemory
            memoryValue = confirmed
            if confirmed != enabled {
                memoryIssue = "The change wasn’t confirmed. Check the current setting before trying again."
            }
        } catch {
            memoryValue = nil
            memoryIssue = "Couldn’t verify the change. Check conversation memory again."
        }
        settings?.autoMemory = memoryValue
    }

    public func turnOnUnrestricted() async {
        unrestrictedError = nil
        switch await confirmOwner(UnrestrictedCopy.reason) {
        case .cancelled: return
        case .failed(let why): unrestrictedError = why
        case .confirmed:
            do { try await client.setUnrestricted(true) } catch { unrestrictedError = describe(error) }
            await reloadSettings()
        }
    }

    public func load() async {
        loadState = .loading
        let sourceRead = beginSourceRead()
        let accountRead = beginAccountRead()
        if library.status != nil { await library.reconnect() }
        let memoryStamp = beginMemoryRead()
        let revision = latestUnrestricted.revision
        let speechRead = beginSpeechRead()
        // Tasks, not `async let`: with these the Swift runtime of macOS 15 stops the app while it frees them.
        let s = Task { [client] in try await client.state() }
        let st = Task { [client] in try await client.settings() }
        let p = Task { [client] in try await client.providers() }
        let g = Task { [client] in try await client.grants() }
        let u = Task { [client] in try await client.usage() }
        let (newState, newSettings, newProviders, newGrants, newUsage) = await (s.result, st.result, p.result, g.result, u.result)
        // Each part that was read is shown, and the first one that wasn't says why.
        var problem: String?
        switch newState { case .success(let value): state = value; case .failure(let error): problem = problem ?? describe(error) }
        switch newSettings {
        case .success(let fresh):
            applySettings(fresh, sourceRead: sourceRead)
            applySpeechRead(fresh, at: speechRead)
            acceptMemory(settings?.autoMemory, at: memoryStamp)
        case .failure(let error):
            if sourceRead == sourceRevision { settings?.connections = [] }
            problem = problem ?? describe(error)
        }
        switch newProviders { case .success(let value): providers = value; case .failure(let error): problem = problem ?? describe(error) }
        switch newGrants { case .success(let value): grants = value; case .failure(let error): problem = problem ?? describe(error) }
        switch newUsage { case .success(let value): usage = value; case .failure(let error): problem = problem ?? describe(error) }
        if revision != latestUnrestricted.revision { applyUnrestricted() }
        loadState = problem.map { .failed($0) } ?? .loaded
        await readOAuthAccounts(at: accountRead)
        // Its own request: a core that can't list "never" rules still lets the rest of Settings load.
        do { nevers = try await client.nevers(); neverError = nil } catch { if !calledOff(error) { neverError = describe(error) } }
        await loadToolchain()
    }

    // MARK: Token saver (Settings › Usage and limits)

    /// The toggle shows what the core answered with, so a refused change leaves it where it was.
    public func setAxiom(_ enabled: Bool) async {
        do {
            usage = try await client.setAxiom(enabled)
            axiomError = nil
        } catch {
            axiomError = describe(error)
        }
    }

    // MARK: Spending limits (Settings › Usage and limits)

    func saveSpending(_ draft: SpendingDraft) async {
        do {
            usage = try await client.setSpending(try draft.change())
            spendingError = nil
        } catch let problem as SpendingDraft.Problem {
            spendingError = problem.sentence
        } catch {
            spendingError = describe(error)
        }
    }

    func loadUnconfirmedCosts() async {
        do {
            unconfirmedCosts = try await client.unconfirmedCosts()
            unconfirmedCostError = nil
        } catch CoreError.notFound {
            // An older core doesn't keep this list.
            unconfirmedCosts = []
        } catch {
            if !calledOff(error) { unconfirmedCostError = describe(error) }
        }
    }

    func settle(_ cost: UnconfirmedCost, charged: Bool) async {
        guard !isSettlingCost, unconfirmedCosts.contains(cost) else { return }
        isSettlingCost = true
        defer { isSettlingCost = false }
        var problem: String?
        do { try await client.settle(cost, charged: charged) } catch { problem = describe(error) }
        await loadUnconfirmedCosts()
        if let problem { unconfirmedCostError = problem }
        if let fresh = try? await client.usage() { usage = fresh }
    }

    // MARK: Sandbox (egress, denied ports, toolchain)

    /// Its own request, like the "never" list: a core without the route still lets the rest of Settings load.
    public func loadToolchain() async {
        do { toolchain = try await client.toolchain(); toolchainError = nil } catch { if !calledOff(error) { toolchainError = describe(error) } }
    }

    /// "Trust the Rust toolchain as it is now". Sends the `since` the screen showed. If the core refuses because the toolchain
    /// changed again, the page shows its sentence and the newer change.
    public func trustToolchain() async {
        guard let shown = toolchain, shown.state == .changed, !isTrustingToolchain else { return }
        isTrustingToolchain = true
        defer { isTrustingToolchain = false }
        toolchainError = nil
        do {
            toolchain = try await client.trustToolchain(since: shown.since)
        } catch {
            toolchainError = describe(error)
            if let fresh = try? await client.toolchain() { toolchain = fresh }
        }
    }

    public func setEgress(_ mode: String) async {
        guard let current = settings, current.egress != mode else { return }
        await applySandbox(egress: mode)
    }

    /// Adds one host (`github.com`, or `*.github.com`) to the list. The core checks the name; its sentence shows if it refuses.
    @discardableResult
    public func addEgressHost(_ text: String) async -> Bool {
        let host = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let current = settings, !host.isEmpty else { return false }
        if current.egressAllow.contains(where: { $0.caseInsensitiveCompare(host) == .orderedSame }) {
            sandboxError = "\(host) is already on the list."
            return false
        }
        return await applySandbox(hosts: current.egressAllow + [host])
    }

    public func addDraftedHost() async {
        let sent = hostDraft
        if await addEgressHost(sent), hostDraft == sent { hostDraft = "" }
    }

    public func removeEgressHost(_ host: String) async {
        guard let current = settings else { return }
        await applySandbox(hosts: current.egressAllow.filter { $0 != host })
    }

    // MARK: Work folders, and commands outside the sandbox

    /// Adds a folder where Heron may work besides the working folder. The core's sentence shows if it refuses.
    @discardableResult
    public func addWorkFolder(_ path: String) async -> Bool {
        guard let current = settings else { return false }
        if current.workFolders.contains(path) {
            sandboxError = "\(path) is already on the list."
            return false
        }
        return await replaceWorkFolders(current.workFolders + [path])
    }

    public func removeWorkFolder(_ path: String) async {
        guard let current = settings else { return }
        _ = await replaceWorkFolders(current.workFolders.filter { $0 != path })
    }

    private func replaceWorkFolders(_ folders: [String]) async -> Bool {
        await changeSandbox { client in
            try await client.setWorkFolders(folders)
            settings?.workFolders = folders
        }
    }

    public func setAskOutsideSandbox(_ on: Bool) async {
        await changeSandbox { try await $0.setAskOutsideSandbox(on) }
    }

    @discardableResult
    private func changeSandbox(_ change: (any CoreClientProtocol) async throws -> Void) async -> Bool {
        guard !isChangingSandbox else { return false }
        isChangingSandbox = true
        defer { isChangingSandbox = false }
        sandboxError = nil
        do { try await change(client) } catch {
            sandboxError = describe(error)
            return false
        }
        await reloadSettings()
        return true
    }

    @discardableResult
    public func addDeniedPort(_ text: String) async -> Bool {
        guard let current = settings else { return false }
        guard let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), (1...65535).contains(port) else {
            sandboxError = "Enter a port from 1 to 65535."
            return false
        }
        if current.denyLocalPorts.contains(port) {
            sandboxError = "Port \(port) is already on the list."
            return false
        }
        return await applySandbox(denyPorts: current.denyLocalPorts + [port])
    }

    public func addDraftedPort() async {
        let sent = portDraft
        if await addDeniedPort(sent), portDraft == sent { portDraft = "" }
    }

    public func removeDeniedPort(_ port: Int) async {
        guard let current = settings else { return }
        await applySandbox(denyPorts: current.denyLocalPorts.filter { $0 != port })
    }

    /// Sends the sandbox values together, changing only the ones given, then reads the settings again so the page shows
    /// what the core holds. If that read fails, the page keeps the values the core just accepted.
    @discardableResult
    private func applySandbox(egress: String? = nil, hosts: [String]? = nil, denyPorts: [Int]? = nil) async -> Bool {
        guard let current = settings, !isChangingSandbox else { return false }
        isChangingSandbox = true
        defer { isChangingSandbox = false }
        sandboxError = nil
        let sent = (egress: egress ?? current.egress, hosts: hosts ?? current.egressAllow, denyPorts: denyPorts ?? current.denyLocalPorts)
        do {
            try await client.setSandbox(egress: sent.egress, hosts: sent.hosts, denyPorts: sent.denyPorts, maxRepeats: current.maxRepeats)
        } catch {
            sandboxError = describe(error)
            return false
        }
        if !(await readSettings()) {
            settings?.egress = sent.egress
            settings?.egressAllow = sent.hosts
            settings?.denyLocalPorts = sent.denyPorts
        }
        return true
    }

    public func revoke(_ grant: Grant) async {
        do { try await client.revokeGrant(rule: grant.rule); grants.removeAll { $0.rule == grant.rule }; error = nil } catch { self.error = describe(error) }
    }

    // MARK: "Never" rules (heron-v1.md item 35h)

    /// Remove asks first: this opens the confirm sheet and changes nothing yet.
    public func askToRemoveNever(_ rule: NeverRule) {
        guard !isRemovingNever else { return }
        pendingNeverRemoval = rule
    }

    public func cancelNeverRemoval() { pendingNeverRemoval = nil }

    /// The confirmed removal: `DELETE /api/nevers`, then the list is read again so the page shows what the core holds.
    /// A failure stays on the page as `neverError`, whether the delete or the refresh failed.
    public func confirmNeverRemoval() async {
        guard let rule = pendingNeverRemoval, !isRemovingNever else { return }
        pendingNeverRemoval = nil
        isRemovingNever = true
        defer { isRemovingNever = false }
        neverError = nil
        var message: String?
        do { try await client.removeNever(rule: rule.rule) } catch { message = describe(error) }
        do { nevers = try await client.nevers() } catch { message = message ?? describe(error) }
        neverError = message
    }

    // MARK: Connections (Settings › Connectors, and the first-run sources step)

    func reportedConnection(_ id: String) -> ConnectionInfo? {
        settings?.connections.first { $0.id == id && $0.connectionReported }
    }

    public func isBusy(source id: String) -> Bool { busySources.contains(id) }

    public func clearSourceError(_ id: String) { sourceErrors[id] = nil }

    private func beginAccountRead() -> Int {
        accountRevision &+= 1
        return accountRevision
    }

    private func readOAuthAccounts(at revision: Int, afterSync account: (OAuthProviderID, String)? = nil) async {
        guard accountRevision == revision, !Task.isCancelled else { return }
        if let (provider, id) = account,
           let p = cachedOAuthProviders.firstIndex(where: { $0.provider == provider }),
           let a = cachedOAuthProviders[p].accounts.firstIndex(where: { $0.id == id }) {
            cachedOAuthProviders[p].accounts[a].mailProgress = nil
        }
        let providers = try? await client.oauthProviders()
        guard accountRevision == revision, !Task.isCancelled else { return }
        if let key = unconfirmedSync, sourceErrors[key] == SourceCopy.accountStatusUnknown {
            sourceErrors[key] = nil
        }
        unconfirmedSync = nil
        oauthStatusUnavailable = providers == nil
        if let providers {
            cachedOAuthProviders = providers
        } else if let (provider, id) = account {
            let key = provider.accountKey(id)
            if sourceErrors[key] == nil {
                sourceErrors[key] = SourceCopy.accountStatusUnknown
                unconfirmedSync = key
            }
        }
        if case let .account(provider, previous) = pendingDisconnect,
           oauthStatusUnavailable || !canDisconnect(previous, of: provider) {
            pendingDisconnect = nil
        }
        if case let .source(row) = pendingDisconnect, !canDisconnect(row) {
            pendingDisconnect = nil
        }
    }

    /// Reads the Connections rows again, without the rest of Settings.
    @discardableResult
    public func reloadConnections() async -> Bool {
        await reloadConnections(afterSync: nil)
    }

    @discardableResult
    private func reloadConnections(afterSync account: (OAuthProviderID, String)?) async -> Bool {
        let accountRead = beginAccountRead()
        let refreshed = await readSettings(clearSourcesOnFailure: true)
        await readOAuthAccounts(at: accountRead, afterSync: account)
        return refreshed
    }

    /// After a connect succeeded: the rows are read again. If that read fails the list would still say "Not connected" with
    /// no word of why, so the row says what happened instead.
    private func refreshAfterConnect(_ id: String) async {
        if await !reloadConnections() { sourceErrors[id] = SourceCopy.connectedButCouldNotRefresh }
    }

    // MARK: Sign in with Google or Microsoft

    /// The provider's state, or "unknown, so try it" when the core didn't list it: no accounts, a configured client, five at most.
    func hasOAuthStatus(_ provider: OAuthProviderID) -> Bool {
        oauthProviders.contains { $0.provider == provider }
    }

    public func provider(_ provider: OAuthProviderID) -> OAuthProviderStatus {
        cachedOAuthProviders.first { $0.provider == provider }
            ?? OAuthProviderStatus(provider: provider, clientConfigured: true, readOnly: true, connected: false,
                                   maxAccounts: defaultMaxOAuthAccounts, upgradePending: false, accounts: [])
    }

    /// The provider's accounts, in the order the core lists them.
    public func accounts(_ provider: OAuthProviderID) -> [OAuthAccount] { self.provider(provider).accounts }

    /// The provider holds as many accounts as the core allows: "Add another account" is off.
    public func isAtCap(_ provider: OAuthProviderID) -> Bool {
        let status = self.provider(provider)
        return status.accounts.count >= status.maxAccounts
    }

    /// The hint for a block the provider never redirects back from: shown while waiting, and again after the timeout.
    public func showsBlockedHint(_ provider: OAuthProviderID) -> Bool {
        signingIn?.provider == provider || sourceErrors[provider.rawValue] == SourceCopy.signInTimedOut
    }

    public func clearAccountNotice(_ key: String) { accountNotices[key] = nil }

    /// "Sign in with Google", "Add another Google account" (`accountID` nil) or "Sign in again" (`accountID` of a signed-out
    /// account): asks the core to start the sign-in, opens the consent page it returns in the system browser through `open`,
    /// then polls the sign-in until the core says how it ended, and until the account's first read is over.
    /// Returns the running task so a caller (or a test) can wait for it. Only one sign-in runs at a time.
    @discardableResult
    public func beginSignIn(_ provider: OAuthProviderID, accountID: String? = nil, open: @escaping @MainActor (URL) -> Bool) -> Task<Void, Never> {
        guard hasOAuthStatus(provider) else { return Task {} }
        cancelSignIn()
        let task = Task { await signIn(provider, accountID: accountID, open: open) }
        signInTask = task
        return task
    }

    /// Saves (or with nil removes) the owner's own Google or Microsoft app, then reads the accounts again. True when the core took it.
    public func setSignInApp(_ provider: OAuthProviderID, _ app: (clientID: String, clientSecret: String)?) async -> Bool {
        sourceErrors[Self.signInAppKey(provider)] = nil
        do {
            if let app {
                try await client.saveSignInApp(provider, clientID: app.clientID, clientSecret: app.clientSecret)
            } else {
                try await client.removeSignInApp(provider)
            }
        } catch {
            sourceErrors[Self.signInAppKey(provider)] = describe(error)
            return false
        }
        sourceErrors[provider.rawValue] = nil
        await reloadConnections()
        return true
    }

    static func signInAppKey(_ provider: OAuthProviderID) -> String { provider.rawValue + "-app" }

    /// "Cancel" while waiting. It stops polling and clears the waiting state, and asks the core for nothing: the core's sign-in
    /// record expires by itself after ten minutes. If the user finishes in the browser anyway, the account is added, and shows
    /// up the next time the page loads.
    public func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        signingIn = nil
    }

    private func signIn(_ provider: OAuthProviderID, accountID: String?, open: @MainActor (URL) -> Bool) async {
        guard !Task.isCancelled, hasOAuthStatus(provider) else { return }
        let line = provider.rawValue
        sourceErrors[line] = nil
        for key in accountNotices.keys where key.hasPrefix(line + ":") { accountNotices[key] = nil }
        if let accountID { sourceErrors[provider.accountKey(accountID)] = nil }
        guard self.provider(provider).clientConfigured else { sourceErrors[line] = SourceCopy.signInNotSetUp(provider); return }
        signingIn = SigningIn(provider: provider, accountID: accountID, attempt: nil)
        // A sign-in that was cancelled has been replaced or cleared by whoever cancelled it: it never clears the new one.
        defer { if !Task.isCancelled { signingIn = nil } }
        let start: SignInStart
        do { start = try await client.startOAuth(provider: provider, accountID: accountID) } catch { sourceErrors[line] = describe(error); return }
        if Task.isCancelled { return }
        signingIn?.attempt = start.attempt
        guard open(start.url) else { sourceErrors[line] = SourceCopy.browserWouldNotOpen; return }

        var waited = Duration.zero
        var latest: SignInStatus?
        while !Task.isCancelled {
            do { if let sleep { try await sleep(pollInterval) } else { try await Task.sleep(for: pollInterval) } } catch { return }
            waited += pollInterval
            if let status = try? await client.signInStatus(attempt: start.attempt), status.status != .waiting {
                latest = status
                break
            }
            if waited >= signInTimeout { sourceErrors[line] = SourceCopy.signInTimedOut; return }
        }
        guard var result = latest, !Task.isCancelled else { return }
        signingIn = nil

        switch result.status {
        case .waiting:
            return
        case .failed:
            sourceErrors[line] = result.message ?? SourceCopy.signInFailedFallback
            return
        case .expired:
            // The core forgot the sign-in: it may have ended after the last poll, so read the accounts again.
            sourceErrors[line] = SourceCopy.signInTimedOut
            await reloadConnections()
            return
        case .added, .renewed:
            break
        }

        // The account is signed in: its row appears now, and its first read of mail and calendar runs in the core.
        await reloadConnections()
        guard let id = result.accountID else { return }
        let key = provider.accountKey(id)
        let address = result.label ?? accounts(provider).first { $0.id == id }?.label ?? SourceCopy.genericAccountName(provider)
        if result.status == .renewed {
            accountNotices[key] = accountID == nil ? SourceCopy.alreadyInHeron(address) : SourceCopy.signedInAgain(address)
        }
        guard result.firstSync == .running else {
            if result.firstSync == .failed { sourceErrors[key] = SourceCopy.firstSyncFailed(result.firstSyncMessage ?? SourceCopy.signInFailedFallback) }
            return
        }
        syncingAccounts.insert(key)
        defer { syncingAccounts.remove(key) }
        // The app doesn't start the read: it keeps asking until the core says the read is over (or forgets the sign-in).
        waited = .zero
        while result.firstSync == .running, !Task.isCancelled {
            do { if let sleep { try await sleep(pollInterval) } else { try await Task.sleep(for: pollInterval) } } catch { return }
            waited += pollInterval
            if waited >= signInTimeout { break }
            guard let next = try? await client.signInStatus(attempt: start.attempt) else { continue }
            if next.status == .expired { break }
            result = next
        }
        if Task.isCancelled { return }
        if result.firstSync == .failed {
            sourceErrors[key] = SourceCopy.firstSyncFailed(result.firstSyncMessage ?? SourceCopy.signInFailedFallback)
        }
        await reloadConnections(afterSync: (provider, id))
    }

    /// Disconnect one account: asks first, like every source. A signed-out account can be disconnected too.
    public func refreshAccount(_ account: OAuthAccount, of provider: OAuthProviderID) async {
        let key = provider.accountKey(account.id)
        guard hasOAuthStatus(provider), accounts(provider).contains(where: { $0.id == account.id && $0.connected && !$0.needsSignIn }),
              !busySources.contains(key), syncingAccounts.insert(key).inserted else { return }
        defer { syncingAccounts.remove(key) }
        sourceErrors[key] = nil
        do {
            try await client.refreshOAuth(provider: provider, accountID: account.id)
        } catch {
            if !Task.isCancelled { sourceErrors[key] = describe(error) }
        }
        await reloadConnections(afterSync: (provider, account.id))
    }

    func watchAccountRefresh(_ account: OAuthAccount, of provider: OAuthProviderID) async {
        let key = provider.accountKey(account.id)
        while syncingAccounts.contains(key) && !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            let revision = accountRevision
            guard syncingAccounts.contains(key),
                  let latest = try? await client.oauthProviders(),
                  !Task.isCancelled, revision == accountRevision, syncingAccounts.contains(key),
                  let p = oauthProviders.firstIndex(where: { $0.provider == provider }),
                  let a = oauthProviders[p].accounts.firstIndex(where: { $0.id == account.id }),
                  let row = latest.first(where: { $0.provider == provider })?.accounts.first(where: { $0.id == account.id }) else { return }
            cachedOAuthProviders[p].accounts[a].mailProgress = row.mailProgress
        }
    }

    func accountAwaitingStatus(_ provider: OAuthProviderID) -> OAuthAccount? {
        guard let key = unconfirmedSync else { return nil }
        return accounts(provider).first { provider.accountKey($0.id) == key }
    }

    private func canDisconnect(_ account: OAuthAccount, of provider: OAuthProviderID) -> Bool {
        guard hasOAuthStatus(provider) || unconfirmedSync == provider.accountKey(account.id) else { return false }
        return accounts(provider).contains { $0.id == account.id && $0.label == account.label }
    }

    public func askToDisconnect(_ account: OAuthAccount, of provider: OAuthProviderID) {
        guard canDisconnect(account, of: provider), !busySources.contains(provider.accountKey(account.id)) else { return }
        pendingDisconnect = .account(provider, account)
    }

    // MARK: The Mac's Calendar app

    /// "Use your Mac's Calendar": asks macOS for read access if needed, reads the events and sends them to the core.
    @discardableResult
    public func connectLocalCalendar() async -> Bool {
        let id = "calendar_local"
        guard !busySources.contains(id) else { return false }
        busySources.insert(id)
        sourceErrors[id] = nil
        localCalendarDenied = false
        defer { busySources.remove(id) }
        await supersedeLocalRefresh(id)
        var access = localCalendar.authorization()
        if access == .notDetermined { access = await localCalendar.requestAccess() }
        guard access == .granted else {
            localCalendarDenied = true
            sourceErrors[id] = SourceCopy.calendarAccessDenied
            return false
        }
        do {
            try await client.connectSource(.localCalendar(events: try await localCalendar.events()))
        } catch is CancellationError {
            sourceErrors[id] = SourceCopy.cancelledBeforeFinishing
            return false
        } catch {
            sourceErrors[id] = describe(error)
            return false
        }
        await refreshAfterConnect(id)
        return true
    }

    /// Events change after the first sync, so a connected Mac Calendar is read again when the app starts. Silent:
    /// it never prompts, and a failure leaves what the core already holds.
    public func refreshLocalCalendarIfConnected() async {
        await refreshLocalIfConnected("calendar_local") { revision in
            guard localCalendar.authorization() == .granted else { return nil }
            return .localCalendar(events: try await localCalendar.events(), refreshRevision: revision)
        }
    }

    // MARK: The Mac's Mail app

    /// "Use your Mac's Mail": asks Mail for the recent inbox messages (macOS asks for Automation permission the first
    /// time, and Mail is opened if it isn't) and sends them to the core. The wait happens off the main thread.
    /// Mailboxes Mail would not read at the last look. What Heron has of them is kept.
    public private(set) var localMailSkipped = 0
    /// `evenIfPartial`: the owner chose to go on without the mailboxes Mail can't read.
    @discardableResult
    public func connectLocalMail(evenIfPartial: Bool = false) async -> Bool {
        let id = "mail_local"
        guard !busySources.contains(id) else { return false }
        busySources.insert(id)
        sourceErrors[id] = nil
        localMailProblem = nil
        defer { busySources.remove(id) }
        await supersedeLocalRefresh(id)
        var found = 0
        do {
            let read = try await localMail.recent()
            localMailSkipped = read.skipped
            // The core replaces what it has with what it gets, so a partial answer would drop the mailboxes missing from it.
            if read.skipped > 0, !evenIfPartial, reportedConnection(id)?.connected == true {
                sourceErrors[id] = SourceCopy.mailSkipped(read.skipped)
                return false
            }
            found = read.messages.count
            try await client.connectSource(.localMail(messages: read.messages))
        } catch is CancellationError {
            sourceErrors[id] = SourceCopy.cancelledBeforeFinishing
            return false
        } catch let problem as MailAccessError {
            switch problem {
            case .notAuthorized: localMailProblem = .automationDenied; sourceErrors[id] = SourceCopy.mailAccessDenied
            case .noAccounts: localMailProblem = .noAccounts; sourceErrors[id] = SourceCopy.mailHasNoAccounts
            case .notRunning: sourceErrors[id] = SourceCopy.mailWouldNotOpen
            case .failed(let message): sourceErrors[id] = String(message.prefix(SourceCopy.maxErrorCharacters))
            }
            return false
        } catch {
            sourceErrors[id] = describe(error)
            return false
        }
        await refreshAfterConnect(id)
        // Connected, but nothing came back: say so, so a quiet "0 messages" isn't mistaken for a failure to connect.
        if found == 0, sourceErrors[id] == nil { sourceErrors[id] = SourceCopy.mailWasEmpty }
        return true
    }

    /// Mail changes, so a connected Mac Mail is read again when the app starts, on the Mac Calendar's cadence. Silent:
    /// it only reads a Mail that is already open (Apple Events would open it), never prompts, and a failure leaves
    /// what the core already holds.
    public func refreshLocalMailIfConnected() async {
        await refreshLocalIfConnected("mail_local") { revision in
            guard localMail.isMailRunning() else { return nil }
            let read = try await localMail.recent()
            localMailSkipped = read.skipped
            guard read.skipped == 0 else { return nil }
            return .localMail(messages: read.messages, refreshRevision: revision)
        }
    }

    private func refreshLocalIfConnected(_ id: String, read: @MainActor (String?) async throws -> SourceConnection?) async {
        guard !busySources.contains(id), localRefreshes[id] == nil else { return }
        let refresh = LocalRefresh()
        localRefreshes[id] = refresh
        defer {
            if localRefreshes[id] === refresh { localRefreshes[id] = nil }
        }
        if settings == nil { await reloadConnections() }
        let revision = reportedConnection(id)?.localRefreshRevision
        @MainActor func current() -> Bool {
            guard let row = reportedConnection(id), row.connected, row.localRefreshRevision == revision else { return false }
            return !Task.isCancelled && localRefreshes[id] === refresh && !busySources.contains(id) &&
                pendingDisconnect?.id != id
        }

        guard current(), let snapshot = try? await read(revision), current() else { return }
        let post = Task<Void, Never> {
            guard current() else { return }
            try? await client.connectSource(snapshot)
        }
        refresh.post = post
        await post.value
        if current() { await reloadConnections() }
    }

    private func supersedeLocalRefresh(_ id: String) async {
        let refresh = localRefreshes.removeValue(forKey: id)
        await refresh?.post?.value
    }

    /// Connects one source: `POST /api/sources/{name}`, then the rows are read again so they show what the core holds.
    /// The email password is in `source` only for this call; nothing here keeps or logs it. A failure becomes
    /// `sourceErrors[id]` and the function returns false.
    @discardableResult
    public func connect(_ source: SourceConnection) async -> Bool {
        let id = source.sourceID
        guard !busySources.contains(id) else { return false }
        busySources.insert(id)
        sourceErrors[id] = nil
        defer { busySources.remove(id) }
        await supersedeLocalRefresh(id)
        do {
            try await client.connectSource(source)
        } catch is CancellationError {
            sourceErrors[id] = SourceCopy.cancelledBeforeFinishing
            return false
        } catch {
            sourceErrors[id] = describe(error)
            return false
        }
        await refreshAfterConnect(id)
        return true
    }

    /// Disconnect asks first: this opens the confirm sheet and changes nothing yet.
    private var hasListedAccounts: Bool {
        oauthProviders.contains { !$0.accounts.isEmpty }
    }

    var accountsNeedRetry: Bool {
        if OAuthProviderID.allCases.contains(where: { !hasOAuthStatus($0) }) { return true }
        guard let listed = settings?.connections.compactMap(\.oauthAccountsListed).first else { return false }
        return listed != hasListedAccounts
    }

    func sourceDisconnectIssue(_ id: String) -> String? {
        guard id == "email" || id == "calendar",
              let row = reportedConnection(id), row.connected else { return nil }
        if hasListedAccounts {
            return "This source can’t be disconnected while Google or Microsoft accounts are listed, even if signed out. Review the accounts above."
        }
        if row.oauthAccountsListed == true {
            return "Google or Microsoft accounts are still listed. Use Retry to check them before disconnecting this source."
        }
        if row.oauthAccountsListed == nil, accountsNeedRetry {
            return "Use Retry to check Google and Microsoft accounts before disconnecting this source."
        }
        return nil
    }

    private func canDisconnect(_ row: ConnectionInfo) -> Bool {
        row.connected && reportedConnection(row.id) == row && sourceDisconnectIssue(row.id) == nil
    }

    public func askToDisconnect(_ id: String) {
        guard !busySources.contains(id), let row = reportedConnection(id), canDisconnect(row) else { return }
        pendingDisconnect = .source(row)
    }

    public func cancelDisconnect() { pendingDisconnect = nil }

    /// The confirmed disconnect: a source goes to `disconnectSource`, one account to `disconnectOAuth(provider:accountID:)`.
    /// Either way the rows are read again, so the page shows what the core holds.
    public func confirmDisconnect() async {
        guard let pending = pendingDisconnect, !busySources.contains(pending.id) else { return }
        let key = pending.id
        pendingDisconnect = nil
        busySources.insert(key)
        sourceErrors[key] = nil
        accountNotices[key] = nil
        defer { busySources.remove(key) }
        do {
            switch pending {
            case .source(let row):
                guard canDisconnect(row) else { return }
                await supersedeLocalRefresh(row.id)
                try await client.disconnectSource(id: row.id)
                if row.id == "mail_local" || row.id == "calendar_local",
                   let index = settings?.connections.firstIndex(where: { $0.id == row.id }) {
                    settings?.connections[index] = ConnectionInfo(id: row.id, name: row.name, connected: false, detail: "Not connected")
                }
            case .account(let provider, let account):
                // The core cancels every waiting sign-in of the provider; so does the app.
                guard canDisconnect(account, of: provider) else { return }
                if signingIn?.provider == provider { cancelSignIn() }
                _ = try await client.disconnectOAuth(provider: provider, accountID: account.id)
                accountRevision &+= 1
                if let p = cachedOAuthProviders.firstIndex(where: { $0.provider == provider }) {
                    cachedOAuthProviders[p].accounts.removeAll { $0.id == account.id }
                    cachedOAuthProviders[p].connected = cachedOAuthProviders[p].accounts.contains(where: \.connected)
                }
            }
        } catch { sourceErrors[key] = describe(error) }
        await reloadConnections()
    }

    public func setMode(_ mode: PermissionMode) async {
        do {
            try await client.setMode(mode)
            settings?.mode = mode
            state?.mode = mode
            updateUnrestricted(false, window: nil)
            error = nil
        } catch { self.error = describe(error) }
    }

    /// Reads `/api/providers` again, so a CLI installed outside Heron (or by the Install sheet) shows as installed.
    public func reloadProviders() async {
        if let fresh = try? await client.providers() {
            providers = fresh
            installer.noteProviders(fresh)
            signIn.noteProviders(fresh)
        }
    }

    public func select(provider: ProviderStatus) async {
        do { try await client.selectProvider(id: provider.id); error = nil; await load() } catch { self.error = describe(error) }
    }

    public func acceptVersion(_ provider: ProviderStatus) async {
        guard let version = provider.version else { return }
        do { try await client.acceptProviderVersion(id: provider.id, version: version); error = nil; await load() } catch { self.error = describe(error) }
    }

    /// The CLI provider in use, if one is: the Model field applies to it.
    public var activeCLIProvider: ProviderStatus? { providers.first { $0.isActive } }

    /// Saves the model the CLI provider is asked for. Blank lets the CLI choose; spaces around it are dropped.
    public func setCLIModel(_ model: String) async {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard model != settings?.cliModel else { return }
        do { try await client.setCLIModel(model); settings?.cliModel = model; error = nil } catch { self.error = describe(error) }
    }

    public func setUnattended(_ allowed: Bool) async {
        do { try await client.setUnattendedSubscription(allowed); settings?.allowSubscriptionUnattended = allowed; error = nil } catch { self.error = describe(error) }
    }

    public func setSwitchAccounts(_ on: Bool) async {
        do { try await client.setSwitchAccounts(on); settings?.switchAccounts = on } catch { self.error = describe(error) }
    }

    private(set) var awarenessStatus: AwarenessStatus?
    private(set) var awarenessIssue: String?
    private(set) var awarenessBusy = false
    private(set) var awarenessCleared = false
    private var awarenessReadAt: Date?
    private var awarenessEndpoint: CoreEndpoint?
    @ObservationIgnored var onAwarenessRefresh: (@MainActor (String) async -> Void)?

    func awarenessIsStale(at now: Date) -> Bool {
        guard let readAt = awarenessReadAt, awarenessIssue == nil, awarenessEndpoint == client.endpoint else { return true }
        let snapshot = awarenessStatus?.evidence.map { Date(timeIntervalSince1970: TimeInterval($0.asOf)) } ?? readAt
        return abs(now.timeIntervalSince(snapshot)) > 90
    }

    func refreshAwareness() async {
        guard !awarenessBusy else { return }
        awarenessBusy = true
        awarenessCleared = false
        defer { awarenessBusy = false }
        await readAwareness()
        if !awarenessIsStale(at: Date()), let revision = awarenessStatus?.settingsRevision, !revision.isEmpty {
            await onAwarenessRefresh?(revision)
        }
    }

    private func readAwareness() async {
        let endpoint = client.endpoint
        do {
            let snapshot = try await client.awarenessStatus()
            try Task.checkCancellation()
            let current = client.endpoint
            guard endpoint.port == 0 || endpoint == current else {
                awarenessStatus = nil
                awarenessIssue = "The core changed. Refresh Awareness."
                return
            }
            awarenessStatus = snapshot
            awarenessEndpoint = current
            awarenessReadAt = Date()
            awarenessIssue = nil
            if !awarenessIsStale(at: Date()) { settings?.awareness = snapshot.enabled }
        } catch is CancellationError {
            return
        } catch {
            awarenessIssue = "Heron couldn't load the latest Awareness activity."
        }
    }

    struct AwarenessEdit {
        enum Setting { case awareness, reflection }

        let setting: Setting
        let enabled: Bool
        fileprivate let snapshot: AwarenessStatus
        fileprivate let endpoint: CoreEndpoint

        var requiresConsent: Bool {
            enabled && (setting == .reflection || snapshot.evidence?.reflectionEnabled == true)
        }
    }

    var canReviewReflection: Bool {
        awarenessStatus?.evidence != nil && awarenessStatus?.settingsRevision?.isEmpty == false
    }

    func awarenessEdit(_ setting: AwarenessEdit.Setting, to enabled: Bool, reviewing snapshot: AwarenessStatus) -> AwarenessEdit? {
        guard !awarenessBusy, !awarenessIsStale(at: Date()), snapshot == awarenessStatus,
              let endpoint = awarenessEndpoint else { return nil }
        switch setting {
        case .awareness:
            guard enabled != snapshot.enabled, !enabled || canReviewReflection else { return nil }
        case .reflection:
            guard canReviewReflection, enabled != snapshot.evidence?.reflectionEnabled,
                  !enabled || snapshot.enabled else { return nil }
        }
        return AwarenessEdit(setting: setting, enabled: enabled, snapshot: snapshot, endpoint: endpoint)
    }

    public func setAwareness(_ enabled: Bool) async {
        if awarenessStatus == nil && awarenessIssue == nil { await refreshAwareness() }
        guard let status = awarenessStatus, let edit = awarenessEdit(.awareness, to: enabled, reviewing: status) else { return }
        await saveAwareness(edit)
    }

    func saveAwareness(_ edit: AwarenessEdit, sharingConfirmed: Bool = false) async {
        guard !awarenessBusy, !edit.requiresConsent || sharingConfirmed else { return }
        guard !awarenessIsStale(at: Date()), awarenessEndpoint == edit.endpoint, awarenessStatus == edit.snapshot else {
            awarenessIssue = "Awareness changed. Refresh and review the current settings."
            return
        }
        awarenessBusy = true
        awarenessCleared = false
        defer { awarenessBusy = false }
        let revision = edit.snapshot.settingsRevision
        let issue = "Heron couldn't verify this change. Refresh Awareness and review both switches before trying again."
        do {
            switch edit.setting {
            case .awareness:
                try await client.setAwareness(edit.enabled, expectedRevision: revision)
            case .reflection:
                guard let revision else { return }
                try await client.setReflection(edit.enabled, expectedRevision: revision)
            }
            guard client.endpoint == edit.endpoint else {
                awarenessIssue = "The core changed. Refresh Awareness."
                return
            }
            await readAwareness()
            let enabled = edit.setting == .awareness ? edit.enabled : edit.snapshot.enabled
            let reflection = edit.setting == .reflection ? edit.enabled : edit.snapshot.evidence?.reflectionEnabled
            guard !awarenessIsStale(at: Date()), awarenessEndpoint == edit.endpoint,
                  revision == nil || awarenessStatus?.settingsRevision?.isEmpty == false,
                  awarenessStatus?.enabled == enabled, awarenessStatus?.evidence?.reflectionEnabled == reflection else {
                awarenessIssue = issue
                return
            }
        } catch {
            awarenessIssue = issue
        }
    }

    func clearAwareness() async {
        guard !awarenessBusy, let previous = awarenessStatus, previous.evidence != nil, !awarenessIsStale(at: Date()) else { return }
        awarenessBusy = true
        awarenessCleared = false
        defer { awarenessBusy = false }
        do {
            try await client.clearAwareness()
            awarenessStatus = nil
            await readAwareness()
            guard let evidence = awarenessStatus?.evidence, !awarenessIsStale(at: Date()),
                  awarenessStatus?.enabled == previous.enabled else {
                awarenessIssue = "Heron couldn't verify the deletion. Refresh to check what remains."
                return
            }
            awarenessCleared = evidence.files.count == 0 && evidence.chats.count == 0
                && evidence.pendingMemories.count == 0 && evidence.confirmedMemories == 0
                && evidence.scan.result == .never && evidence.reflectionAttemptedAt == nil
            if !awarenessCleared {
                awarenessIssue = "Activity is still present. Refresh to check for new records before clearing again."
            }
        } catch {
            awarenessIssue = "Heron couldn't verify the deletion. Refresh to check what remains."
        }
    }
}

// MARK: Providers as rows (first run step 2 and Settings › AI accounts)

public enum ProviderRowState: Equatable, Sendable {
    case signedIn, signedOut, untested, notInstalled
}

public extension ProviderStatus {
    var rowState: ProviderRowState {
        if !installed { return .notInstalled }
        if !loggedIn { return .signedOut }
        if !inRange && !versionAccepted { return .untested }
        return .signedIn
    }

    /// Signed out and not installed rows can't be chosen.
    var isSelectable: Bool { rowState == .signedIn || rowState == .untested }

    /// "Version 2.1.4 · tested", "Codex is signed out. Run `codex login` in Terminal, then check again.", ...
    var detailText: String {
        switch rowState {
        case .signedIn:
            if experimental { return "Version \(version ?? "unknown") · experimental, not tested yet" }
            return "Version \(version ?? "unknown")" + (inRange ? " · tested" : " · accepted")
        case .signedOut where signsInHere:
            return "You sign in on \(id == "codex-cli" ? "ChatGPT" : "Claude")'s own page. Heron never sees your password."
        case .signedOut:
            return "\(displayName) is signed out. Run `\(loginCommand)` in Terminal, then check again."
        case .untested:
            let range = testedRange.map { " (tested: \($0))" } ?? ""
            return "Version \(version ?? "unknown") hasn't been tested with Heron\(range)."
        case .notInstalled:
            return "Not installed on this Mac."
        }
    }
}

// MARK: First run

/// What the guide offers once the first job is done. None is needed to use Heron, so each can wait on Today.
public enum NextStep: String, CaseIterable, Sendable, Identifiable {
    case sources, phone, look, team
    public var id: String { rawValue }
    public func title(for name: String) -> String {
        switch self {
        case .sources: "Connect email and calendar"
        case .phone: "Take \(name) with you"
        case .look: "Dress \(name)"
        case .team: "Bring a second bot"
        }
    }
    public func about(_ name: String) -> String {
        switch self {
        case .sources: "So \(name) can help plan your day"
        case .phone: "Pair your iPhone with a code"
        case .look: "Say what it should wear"
        case .team: "One that writes, one that checks"
        }
    }
    public var symbol: String {
        switch self {
        case .sources: "envelope"
        case .phone: "iphone"
        case .look: "tshirt"
        case .team: "person.2"
        }
    }
}

@MainActor
@Observable
public final class FirstRunStore {
    public enum Step: Int, CaseIterable, Sendable {
        case hello = 0, risks, model, job, next
        public var title: String {
            switch self {
            case .hello: "Say hello"
            case .risks: "Read the risks"
            case .model: "Connect an AI"
            case .job: "Your first job"
            case .next: "What's next"
            }
        }
    }

    public let client: any CoreClientProtocol
    public var step: Step = .hello
    /// What Heron calls the owner. It starts as the Mac's own first name.
    public var ownerName = ""
    /// The name Heron already knows, so running setup again saves only a new one.
    @ObservationIgnored private var knownName = ""
    /// What the user calls the main bot. It starts as the name the bot already has ("Heron" until someone changes it).
    public var botName = FirstRunStore.defaultBotName
    /// The main bot's saved name, so setup saves only a new one and an empty field keeps it.
    public private(set) var savedBotName = FirstRunStore.defaultBotName
    /// Why the main bot's name was not saved, shown under the field.
    public private(set) var botNameProblem: String?
    public static let defaultBotName = "Heron"
    /// The same limit as Settings › Name and character and the core.
    public static let botNameLimit = Persona.nameLimit
    /// Names to pick with one click. Typing another name works too.
    public static let botNameIdeas = ["Heron", "Pip", "Mochi", "Sunny", "Atlas"]
    public private(set) var notice: RiskNotice?
    public private(set) var sandboxOn = true
    public private(set) var providers: [ProviderStatus] = []
    public var accepted = false
    /// "The risk notice was updated. Please read the new version." after a 409.
    public private(set) var noticeUpdated = false
    public var selectedProviderID: String? {
        didSet { if selectedProviderID != nil { usesModelOnThisMac = false } }
    }
    /// Heron already uses a model in Ollama or LM Studio, chosen in this guide, so none of the apps is picked.
    public private(set) var usesModelOnThisMac = false
    public var canContinueFromModel: Bool { usesModelOnThisMac || selectedProviderID != nil }
    public private(set) var loadState: LoadState = .idle
    public private(set) var isFinished = false
    public private(set) var error: String?
    /// "Use an API key instead": the key field shows in place of the list of AI apps.
    public private(set) var wantsAPIKey = false

    public init(client: any CoreClientProtocol) { self.client = client }

    /// Fills in the owner's name. On a run of setup that Heron already knows it for, `known` is true.
    public func greet(_ name: String, known: Bool) {
        ownerName = name
        knownName = known ? name : ""
    }

    public func continueFromHello() { step = .risks }

    /// Fills in the main bot's name from what the core has saved.
    public func greetBot(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        savedBotName = name.isEmpty ? Self.defaultBotName : name
        botName = savedBotName
        botNameProblem = nil
    }

    public func noteBotNameProblem(_ text: String?) { botNameProblem = text }

    func updateSavedBotName(_ name: String) {
        if botName == savedBotName { botName = name }
        savedBotName = name
    }

    var botNameValidation: String? {
        botName.unicodeScalars.allSatisfy(\.properties.isWhitespace) ? nil : Persona.nameProblem(botName)
    }

    /// Leaving the field empty keeps the saved name.
    public var botNameToSave: String? {
        let name = botName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != savedBotName, botNameValidation == nil else { return nil }
        return name
    }

    /// The main bot's name as the guide should say it: what is typed, or the saved name when the field is empty.
    public var botNameShown: String { botNameToSave ?? savedBotName }

    public func noteBotNameSaved(_ name: String) { savedBotName = name; botName = name }

    public func useAPIKeyInstead() { wantsAPIKey = true }
    public func useAnAppInstead() { wantsAPIKey = false }

    /// The key is saved and in use, so nothing is picked from the list.
    public func continueWithKey() { step = .job }

    /// From the first job, done or skipped, to the things that can wait. Heron is set up from here on: a window closed
    /// now does not start the guide again.
    public func continueToNext() async {
        step = .next
        await saveName()
        _ = await setOnboarded()
    }

    /// False, with the reason in `error`, when the core did not note that Heron is set up: the guide would come back.
    private func setOnboarded() async -> Bool {
        do {
            try await client.setOnboarded()
            error = nil
            return true
        } catch {
            self.error = "Heron couldn't save that setup is done. \(describe(error))"
            return false
        }
    }

    private func saveName() async {
        let name = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != knownName else { return }
        // The same words as the core's own `save_about`, so the two never make two memories of one name.
        if (try? await client.addMemory(content: "The user's name is \(name).", kind: "profile", source: "onboarding", confirmed: true)) != nil { knownName = name }
    }

    /// Starts the steps again for someone who is already set up ("Run setup again" in Settings › General).
    /// Nothing is deleted: `onboarded` stays set, and the risk notice stays accepted if it still is.
    public func restart() {
        step = .hello
        accepted = false
        noticeUpdated = false
        wantsAPIKey = false
        isFinished = false
        error = nil
        selectedProviderID = nil
        usesModelOnThisMac = false
    }

    public var canAccept: Bool { accepted && notice != nil }

    public enum NoticeState: Equatable, Sendable { case loading, failed(String), ready(RiskNotice) }
    /// What the page with the risk notice shows.
    public var noticeState: NoticeState { notice.map(NoticeState.ready) ?? loadState.failureText.map(NoticeState.failed) ?? .loading }

    /// The best signed-in, tested provider, which gets the "Recommended" tag.
    public var recommendedID: String? { Self.recommendedID(in: providers) }

    /// An experimental provider is never recommended, even when it's the only one signed in.
    public nonisolated static func recommendedID(in providers: [ProviderStatus]) -> String? {
        let tested = providers.filter { $0.rowState == .signedIn && !$0.experimental }
        return tested.first { $0.isActive }?.id ?? tested.first?.id
    }

    public func load() async {
        loadState = .loading
        do {
            async let n = client.riskNotice()
            async let s = client.state()
            let (notice, state) = try await (n, s)
            if let shown = self.notice, shown.version != notice.version {
                noticeUpdated = true
                accepted = false
            }
            self.notice = notice
            sandboxOn = state.sandboxOn
            loadState = .loaded
        } catch { loadState = .after(error) }
    }

    /// Accepting sends the version. A 409 means the register changed: reload, untick, and say so.
    public func accept() async {
        guard let notice, accepted else { return }
        do {
            try await client.acceptRiskNotice(version: notice.version)
            noticeUpdated = false
            step = .model
            await saveName()
            await loadProviders()
        } catch CoreError.riskNoticeOutdated {
            accepted = false
            noticeUpdated = true
            self.notice = try? await client.riskNotice()
        } catch { self.error = describe(error) }
    }

    public func loadProviders() async {
        do {
            providers = try await client.providers()
            if !usesModelOnThisMac, selectedProviderID == nil || providers.first(where: { $0.id == selectedProviderID })?.isSelectable != true {
                selectedProviderID = recommendedID
            }
        } catch { if !calledOff(error) { self.error = describe(error) } }
    }

    /// "Check again" re-reads `/api/providers`.
    public func checkAgain() async { await loadProviders() }

    public func useModelOnThisMac() {
        selectedProviderID = nil
        usesModelOnThisMac = true
    }

    public func continueFromModel() async {
        if usesModelOnThisMac {
            (error, step) = (nil, .job)
            return
        }
        guard let id = selectedProviderID else { return }
        do {
            try await client.selectProvider(id: id)
            error = nil
            step = .job
        } catch { self.error = describe(error) }
    }

    /// False, with the reason in `error`, when the core did not take it. The guide stays, so the owner can press again.
    @discardableResult
    public func finish() async -> Bool {
        guard await setOnboarded() else { return false }
        isFinished = true
        return true
    }
}


// MARK: Install a missing CLI (Settings › AI accounts)

/// The Install sheet: shows the exact command, runs it through the core, streams the output, and re-detects.
/// A page-only provider opens the vendor's page instead and waits for "Check again".
@MainActor
@Observable
public final class InstallStore {
    public enum Phase: Equatable, Sendable {
        case idle
        /// The sheet is open, showing the command, and nothing has run.
        case confirming
        case running
        case finished(installed: Bool)
        case failed(String)
    }

    /// The warning the sheet shows before Install runs.
    public static let warning = "This runs third-party code from the package registry with access to your home folder. Heron runs only the command shown, and only when you press Install."
    public static let homebrewNote = "Homebrew installs its current version of this formula; the version is not pinned."
    /// Shown when the command runs the package's lifecycle scripts. Those scripts execute during install.
    public static let scriptsWarning = "This package's install scripts will run. They execute code during install and can read your home folder and Keychain. Heron runs them only because this package does not install a working command without them."
    /// Shown when npm is invoked with `--ignore-scripts`.
    public static let scriptsSkipped = "npm is run with --ignore-scripts, so this package's install scripts do not run."

    let client: any CoreClientProtocol
    public private(set) var provider: ProviderStatus?
    public private(set) var phase: Phase = .idle
    public private(set) var lines: [String] = []
    /// Lines the core's buffer dropped before the app read them.
    public private(set) var droppedLines = false
    /// A page provider whose page was opened and is waiting for "Check again".
    public private(set) var waitingForPage: String?
    public var pollInterval: Duration = .milliseconds(500)
    /// Opens a URL; the app sets `NSWorkspace.shared.open`.
    @ObservationIgnored public var openURL: (URL) -> Void = { _ in }
    @ObservationIgnored private let sleep: (@Sendable (Duration) async throws -> Void)?
    @ObservationIgnored private let onChange: () async -> Void
    @ObservationIgnored private var task: Task<Void, Never>?

    init(client: any CoreClientProtocol, sleep: (@Sendable (Duration) async throws -> Void)?, onChange: @escaping () async -> Void) {
        self.client = client
        self.sleep = sleep
        self.onChange = onChange
    }

    /// The command the sheet shows, or nil for a page provider.
    public var command: String? {
        if case .command(let text, _, _)? = provider?.install { return text }
        return nil
    }

    public var showsHomebrewNote: Bool {
        if case .command(_, true, _)? = provider?.install { return true }
        return false
    }

    /// The package's install scripts run. The sheet says so before Install.
    public var showsScriptWarning: Bool {
        if case .command(_, _, true)? = provider?.install { return true }
        return false
    }

    public var showsScriptsSkipped: Bool { command?.contains("--ignore-scripts") == true }

    /// The sign-in command the sheet offers after a good install.
    public var signInCommand: String? {
        guard case .finished(installed: true) = phase, let text = provider?.loginCommand, !text.isEmpty else { return nil }
        return text
    }

    public var isRunning: Bool { phase == .running }

    /// Install pressed on a row. A command opens the sheet; a page opens the vendor's page.
    public func begin(_ provider: ProviderStatus) {
        guard !isRunning else { return }
        switch provider.install {
        case .command:
            self.provider = provider
            lines = []
            droppedLines = false
            phase = .confirming
        case .page(let url):
            waitingForPage = provider.id
            openURL(url)
        case .none:
            break
        }
    }

    /// Install pressed in the sheet: the one click that starts the install.
    public func confirm() async {
        guard phase == .confirming, let provider else { return }
        phase = .running
        do { try await client.startInstall(providerID: provider.id) } catch {
            phase = .failed(describe(error))
            return
        }
        task = Task { await self.poll(providerID: provider.id) }
        await task?.value
    }

    private func poll(providerID: String) async {
        var from = 0, failures = 0
        while !Task.isCancelled {
            do {
                let status = try await client.installStatus(providerID: providerID, from: from)
                failures = 0
                lines += status.lines
                if status.dropped { droppedLines = true }
                from = status.next
                if status.done {
                    if let error = status.error {
                        phase = .failed(error)
                    } else {
                        phase = .finished(installed: status.installed ?? false)
                    }
                    await onChange()
                    return
                }
            } catch {
                // The install goes on in the core, so a check that fails is tried again. One the core does not know is over.
                failures += 1
                if case CoreError.notFound = error { failures = 6 }
                guard failures < 6 else {
                    phase = .failed(describe(error))
                    return
                }
            }
            do { if let sleep { try await sleep(pollInterval) } else { try await Task.sleep(for: pollInterval) } } catch { return }
        }
    }

    /// Cancel in the sheet while running: the core stops the whole process group.
    public func cancel() async {
        guard let provider, phase == .running else { return }
        do { try await client.cancelInstall(providerID: provider.id) } catch {
            if case CoreError.notFound = error { return }
            phase = .failed(describe(error))
        }
    }

    /// Closes the sheet. A running install keeps running until Cancel; closing is refused then.
    public func close() {
        guard !isRunning else { return }
        phase = .idle
        provider = nil
        lines = []
    }

    /// "Check again" after the vendor's page, and when the app becomes active again.
    public func checkAgain() async { await onChange() }

    /// The page wait ends once the provider shows as installed.
    func noteProviders(_ providers: [ProviderStatus]) {
        if let id = waitingForPage, providers.first(where: { $0.id == id })?.installed == true { waitingForPage = nil }
    }

    /// Re-detects when the app returns to the front, but only while a page install is waiting.
    public func appBecameActive() async {
        guard waitingForPage != nil else { return }
        await onChange()
    }
}
