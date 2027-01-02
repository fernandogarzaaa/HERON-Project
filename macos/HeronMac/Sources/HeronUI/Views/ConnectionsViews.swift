import SwiftUI
import AppKit
import HeronCore

/// The words on the Connections rows and sheets, in one place so a test can read them.
enum SourceCopy {
    static func mailSkipped(_ n: Int) -> String {
        "Mail couldn't read \(n == 1 ? "one of your mailboxes" : "\(n) of your mailboxes"), so Heron kept the mail it had. Let Mail finish loading, then refresh."
    }

    static let sourceNames = [
        "calendar_local": "Mac Calendar", "mail_local": "Mac Mail", "email": "iCloud Mail",
        "documents": "Your files", "computer": "This Mac", "calendar": "Calendar link",
    ]
    static let folderSearchNote = "If Mac-wide search is on, it can still find these files. To stop it, turn off “Search across this Mac and connected accounts” in Connections."
    static let scanSentence = "Saves a system profile with your Mac account, language, time zone, operating system, developer tools, up to 25 folder names and your Git name and email if set. This doesn’t index file contents."
    static let documentsSentence = "Pick a folder and ask about what is in it: PDF, Word, slides, spreadsheets and notes. The index stays on this Mac. When you ask, the passages Heron uses go to your AI model. Files that look like they hold passwords or keys are left out."
    static let calendarHint = "Google Calendar: Settings › your calendar › “Secret address in iCal format”. iCloud: the calendar's public (subscription) link. Anyone with the link can read the calendar, so keep it private."
    static let iCloudWhy = "iCloud doesn't let apps use your Apple ID password. Create an app-specific password for Heron under Sign-In and Security › App-Specific Passwords. Heron stores it only in its own protected secret store."
    static let iCloudURL = "https://account.apple.com"
    static let otherMailboxButton = "Connect another mailbox by app password…"
    static let emailHint = "Gmail and iCloud need an app-specific password, not your usual one. Create one in your account's security settings. Heron checks the sign-in before saving anything."

    static let accountsIntro = "Signing in with Google or Microsoft gives Heron read-only access to that account’s email and calendar."
    static let accountScope = "Email and Calendar, read-only"
    static let waitingForSignIn = "Waiting for you to finish signing in…"
    static let readingAccount = "Reading your email and calendar…"
    static let browserWouldNotOpen = "Heron couldn't open your browser. Open your default browser once, then try again."
    static let signInTimedOut = "The sign-in wasn't finished in time. Try again."
    static let localCalendarSentence = "Reads every calendar in the Calendar app on this Mac, including Google and iCloud accounts you've added there. Read-only, and macOS asks you first."
    static let calendarAccessDenied = "Heron can't read your calendars yet. Open System Settings › Privacy & Security › Calendars, turn Heron on, then try again."
    static let privacyCalendarsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"

    static let localMailSentence = "Syncs up to \(LocalMailPolicy.maxMessages) inbox messages from the last \(LocalMailPolicy.daysBack) days across Mail accounts. macOS asks first and may open Mail. For older mail, search by sender or subject and approve each search separately."
    static let mailAccessDenied = "Heron can't read Mail yet. Open System Settings › Privacy & Security › Automation, turn on Mail under Heron, then try again."
    static let mailHasNoAccounts = "The Mail app has no accounts yet. Add one in System Settings › Internet Accounts, then try again."
    static let mailWouldNotOpen = "Heron couldn't open Mail. Open the Mail app once, then try again."
    static let accountStatusUnknown = "Couldn’t verify account status after syncing. Use Retry to check again."
    static let connectedButCouldNotRefresh = "Connected, but Heron couldn't refresh this list. Close Settings and open it again."
    static let cancelledBeforeFinishing = "That was cancelled before it finished. Try again."
    static let mailWasEmpty = "Mail returned no inbox messages from the last 14 days. Is your account set up in Mail, and has Mail finished downloading? Press Refresh to try again."
    /// No error line on a row is longer than this, whatever a tool printed.
    static let maxErrorCharacters = 200
    static let readingMail = "Reading Mail… (it can take a moment)"
    static let privacyAutomationURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
    static let internetAccountsURL = "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension"

    static func signInButton(_ provider: OAuthProviderID) -> String { "Sign in with \(provider.displayName)" }
    static func signInNotSetUp(_ provider: OAuthProviderID) -> String {
        "\(provider.displayName) sign-in needs a \(provider.displayName) app of your own. Set it up once, then sign in. Without one, use your Mac's Mail and Calendar below."
    }
    static func setUpSignIn(_ provider: OAuthProviderID) -> String { "Set up \(provider.displayName) sign-in" }
    static func changeSignInApp(_ provider: OAuthProviderID) -> String { "Change your \(provider.displayName) app…" }
    static func signInAppURL(_ provider: OAuthProviderID) -> String {
        switch provider {
        case .google: "https://console.cloud.google.com/auth/clients"
        case .microsoft: "https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade"
        }
    }
    static func signInAppSteps(_ provider: OAuthProviderID) -> String {
        switch provider {
        case .google: "In Google Cloud, turn on the Gmail API and the Google Calendar API, then create an OAuth client of type Desktop app. Copy its client ID and client secret here."
        case .microsoft: """
            1. Open Microsoft Entra, sign in, and choose App registrations › New registration. Name it Heron.
            2. For the account types, choose “Any Entra ID Tenant + Personal Microsoft accounts”.
            3. For the redirect, choose “Public client/native (mobile & desktop)” and paste the address below. Then register.
            4. Under Authentication, turn on “Allow public client flows” and save. Don't create a secret.
            5. Copy the Application (client) ID from the Overview page and paste it below.
            """
        }
    }
    static let microsoftRedirect = "http://localhost/oauth/callback/microsoft"
    static func signInAppNote(_ provider: OAuthProviderID) -> String {
        switch provider {
        case .google: "While your Google app is in testing, add each Gmail address under Audience › Test users first. Google then asks you to sign in again every seven days."
        case .microsoft: "You do this once, for all your Microsoft accounts. Registering needs a Microsoft directory. A personal account gets one through the Azure sign-up, which is free but asks for a phone number and a card. Most organizations want an administrator to approve the app before a work account can connect."
        }
    }
    static func addAnotherButton(_ provider: OAuthProviderID) -> String { "Add another \(provider.displayName) account" }
    static let signInAgainButton = "Sign in again"
    static let signedOutTag = "Signed out"
    static let connectedTag = "Connected"
    static func genericAccountName(_ provider: OAuthProviderID) -> String { "\(provider.displayName) account" }

    /// The words for a count up to ten, as the core's own sentences write them ("five"); a larger count is digits.
    static func countWord(_ count: Int) -> String {
        let words = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return words.indices.contains(count) ? words[count] : String(count)
    }

    /// Under "Add another account" at the cap, and what the core says when a sixth account arrives anyway.
    static func capSentence(_ provider: OAuthProviderID, max: Int) -> String {
        "Heron can connect up to \(countWord(max)) \(provider.displayName) accounts. Disconnect one to add another."
    }

    /// A signed-out row says why and what to do (heron-multi-account.md §7).
    static func signedOutSentence(_ provider: OAuthProviderID) -> String {
        "\(provider.displayName) signed Heron out of this account. Sign in again so Heron can keep reading it. Nothing Heron learned from it is lost."
    }

    static func upgradePending(_ provider: OAuthProviderID) -> String {
        "Heron couldn't finish upgrading your \(provider.displayName) account. It will try again the next time Heron starts."
    }

    static func alreadyInHeron(_ address: String) -> String { "\(address) is already in Heron. Heron renewed its sign-in." }
    static func signedInAgain(_ address: String) -> String { "Signed in again as \(address). Nothing Heron read from it was lost." }
    static func firstSyncFailed(_ reason: String) -> String { "Signed in, but the first read failed (\(reason)). Heron will try again later." }
    /// Shown when the core's failed sign-in carries no message.
    static let signInFailedFallback = "The sign-in couldn't be completed. Try again."

    /// For a block the provider may never redirect back from: shown from the start of the wait, and again with the timeout.
    static func blockedHint(_ provider: OAuthProviderID) -> String {
        "If \(provider.displayName) says access is blocked, this address may not be on Heron's test-user list yet, or your organisation may not allow Heron."
    }

    static let howToFixTitle = "How to fix this"

    /// The steps behind "How to fix this" (heron-multi-account.md §11).
    static func howToFixSteps(_ provider: OAuthProviderID) -> [String] {
        switch provider {
        case .google:
            return [
                "Adding a Gmail: the owner of Heron's Google sign-in adds the address under Test users on the Google Auth Platform's Audience page, then you choose Add another Google account.",
                "A work account: a Workspace admin may need to mark Heron as Trusted in the Admin console, under Security › Access and data control › API controls.",
                "In testing, each account's sign-in ends after seven days. Choose Sign in again on its row.",
            ]
        case .microsoft:
            return [
                "A work account: an admin of your organisation may need to approve Heron before this account can sign in.",
                "Ask your admin to grant consent for Heron, then choose Add another Microsoft account.",
            ]
        }
    }

    /// What the confirm sheet says Heron will forget.
    static func forgetSentence(_ source: ConnectionInfo) -> String {
        switch source.id {
        case "documents": "Heron will clear the index for your selected folders and forget the facts it learned from them. Your files stay where they are. " + folderSearchNote
        case "calendar": "Heron will stop reading your calendar and forget the events and facts it learned from it."
        case "mail_local": "Heron will stop reading the Mail app on this Mac and forget the messages and facts it learned from it. Mail itself is not touched."
        case "calendar_local": "Heron will stop reading the Calendar app on this Mac and forget the events and facts it learned from it."
        case "email": "Heron will delete its saved app password and forget the messages and facts it learned from it."
        case "computer": "Heron will forget this system profile and what it learned from it. Your file settings will stay the same."
        default: "Heron will forget what it learned from this source."
        }
    }

    /// The sheet's sentence for what was asked: a source, or one account (it names the address).
    static func forgetSentence(_ pending: PendingDisconnect) -> String {
        switch pending {
        case .source(let row): return forgetSentence(row)
        case .account(let provider, let account): return forgetSentence(account: account, of: provider)
        }
    }

    static func forgetSentence(account: OAuthAccount, of provider: OAuthProviderID) -> String {
        let name = provider.displayName
        return "Heron will sign out of \(accountName(account, of: provider)) and delete the email, calendar events and facts it learned from this account. Your other \(name) accounts stay connected. To also remove Heron's access at \(name), remove Heron in this account's security settings."
    }

    /// The address, or "Google account" when the core has none.
    static func accountName(_ account: OAuthAccount, of provider: OAuthProviderID) -> String { account.label ?? genericAccountName(provider) }

    /// The confirm sheet's title.
    static func disconnectTitle(_ pending: PendingDisconnect) -> String {
        switch pending {
        case .source(let row): return "Disconnect \(row.name)?"
        case .account(let provider, let account): return "Disconnect \(accountName(account, of: provider))?"
        }
    }

    static func connectTitle(_ id: String) -> String { id == "computer" ? "Save profile" : "Connect…" }
}

/// Which sheet is open.
enum SourceSheet: String, Identifiable {
    case calendar, email, icloud, files
    var id: String { rawValue }
}

/// Everything Settings › Connections shows, and the first-run sources step shows the same: the account sign-ins
/// first, then the Mac's Calendar, folders and this Mac, then the link and password flows under "Other ways to connect".
struct ConnectionsPanel: View {
    let store: SettingsStore
    @Environment(\.heronTheme) private var theme
    @State private var sheet: SourceSheet?
    @State private var showsOtherWays = false
    @State private var retrying = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            if SourceCopy.sourceNames.keys.contains(where: { store.reportedConnection($0) == nil })
                || store.accountsNeedRetry {
                HStack {
                    Text("Heron couldn’t check every connection.").foregroundStyle(theme.ink2)
                    Spacer()
                    Button(retrying ? "Checking…" : "Retry") {
                        retrying = true
                        Task {
                            await store.reloadConnections()
                            retrying = false
                        }
                    }
                    .buttonStyle(HButtonStyle(.secondary))
                    .disabled(retrying || store.loadState == .loading)
                }
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                Text(SourceCopy.accountsIntro).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                RowGroup {
                    ForEach(Array(OAuthProviderID.allCases.enumerated()), id: \.element.id) { i, provider in
                        if i > 0 { RowDivider() }
                        ProviderSection(provider: provider, store: store)
                    }
                    RowDivider()
                    LocalCalendarRow(store: store)
                    RowDivider()
                    LocalMailRow(store: store)
                }
            }
            SourceRows(store: store, ids: ["email", "documents", "computer"], onSheet: { sheet = $0 })
            DisclosureGroup(isExpanded: $showsOtherWays) {
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    Text("A calendar's private link, or the app password of any other mailbox. Use these if you can't sign in above.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    SourceRows(store: store, ids: ["calendar"], onSheet: { sheet = $0 })
                    // Heron keeps one password-based mailbox: iCloud above, or another server here.
                    if store.reportedConnection("email")?.connected == false {
                        Button(SourceCopy.otherMailboxButton) { store.clearSourceError("email"); sheet = .email }
                            .buttonStyle(HButtonStyle(.link))
                    }
                }.padding(.top, Spacing.s2)
            } label: {
                Text("Other ways to connect").font(HeronFont.subLabel).foregroundStyle(theme.ink)
            }
            .accessibilityLabel("Other ways to connect")
        }
        .sheet(item: $sheet) { which in
            switch which {
            case .calendar: CalendarConnectSheet(store: store)
            case .email: EmailConnectSheet(store: store)
            case .icloud: ICloudConnectSheet(store: store)
            case .files:
                MyFilesSheet(client: store.client) { sheet = nil }
                    .onAppear { store.library.clearResults() }
                    .onDisappear { Task { await store.load() } }
            }
        }
        .sheet(item: Binding(get: { store.pendingDisconnect }, set: { if $0 == nil { store.cancelDisconnect() } })) { pending in
            SourceDisconnectConfirmView(pending: pending, onCancel: { store.cancelDisconnect() },
                                        onConfirm: { Task { await store.confirmDisconnect() } })
        }
    }
}

/// One provider (Google or Microsoft): a header, one row per account, and under them the button that adds an account, the
/// waiting state with Cancel and the hint for a block the provider never redirects back from.
struct ProviderSection: View {
    let provider: OAuthProviderID
    let store: SettingsStore
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener
    @State private var showsSignInApp = false

    private var status: OAuthProviderStatus { store.provider(provider) }
    private var waiting: Bool { store.signingIn?.provider == provider }
    private var atCap: Bool { store.isAtCap(provider) }

    var body: some View {
        if store.hasOAuthStatus(provider) {
            accountSection
        } else {
            UnavailableSourceRow(id: provider.displayName)
            ForEach(store.accounts(provider)) { account in
                if let message = store.sourceErrors[provider.accountKey(account.id)], message != SourceCopy.accountStatusUnknown {
                    Text(verbatim: "Couldn’t update \(SourceCopy.accountName(account, of: provider)). \(message)")
                        .font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Spacing.s4).padding(.bottom, 10)
                }
            }
            if let account = store.accountAwaitingStatus(provider) {
                HStack(spacing: Spacing.s3) {
                    VStack(alignment: .leading, spacing: Spacing.s1) {
                        Text(SourceCopy.accountName(account, of: provider)).foregroundStyle(theme.ink)
                        Text(SourceCopy.accountStatusUnknown).font(HeronFont.callout).foregroundStyle(theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Disconnect") { store.askToDisconnect(account, of: provider) }
                        .buttonStyle(HButtonStyle(.secondary))
                        .accessibilityLabel("Disconnect \(SourceCopy.accountName(account, of: provider))")
                        .disabled(store.isBusy(source: provider.accountKey(account.id)))
                }
                .padding(.horizontal, Spacing.s4).padding(.bottom, 10)
            }
            if waiting { footer }
        }
    }

    private var accountSection: some View {
        VStack(spacing: 0) {
            header
            ForEach(status.accounts) { account in
                RowDivider()
                AccountRow(provider: provider, account: account, store: store)
            }
            RowDivider()
            footer
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(provider.displayName)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(provider.displayName).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            Text(SourceCopy.accountScope).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if status.upgradePending {
                Text(SourceCopy.upgradePending(provider)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack(spacing: Spacing.s3) {
                if waiting {
                    Image(systemName: "hourglass").foregroundStyle(theme.accent).accessibilityHidden(true)
                    Text(SourceCopy.waitingForSignIn).font(HeronFont.callout).foregroundStyle(theme.ink2)
                    Spacer(minLength: Spacing.s3)
                    Button("Cancel") { store.cancelSignIn() }.buttonStyle(HButtonStyle(.secondary))
                } else {
                    if status.accounts.isEmpty {
                        Button(SourceCopy.signInButton(provider)) { beginAdd() }
                            .buttonStyle(HButtonStyle(.primary)).disabled(!status.clientConfigured || store.signingIn != nil)
                    } else {
                        Button(SourceCopy.addAnotherButton(provider)) { beginAdd() }
                            .buttonStyle(HButtonStyle(.secondary)).disabled(!status.clientConfigured || store.signingIn != nil || atCap)
                    }
                    Spacer(minLength: Spacing.s3)
                }
            }
            if !status.clientConfigured {
                Text(SourceCopy.signInNotSetUp(provider)).font(HeronFont.callout).foregroundStyle(theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !waiting, !status.clientConfigured || status.ownClientID != nil {
                Button(status.ownClientID == nil ? SourceCopy.setUpSignIn(provider) + "…" : SourceCopy.changeSignInApp(provider)) { showsSignInApp = true }
                    .buttonStyle(HButtonStyle(.link)).disabled(store.signingIn != nil)
            }
            if atCap && !waiting {
                Text(SourceCopy.capSentence(provider, max: status.maxAccounts)).font(HeronFont.callout).foregroundStyle(theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if store.showsBlockedHint(provider) { BlockedHint(provider: provider) }
            if let message = store.sourceErrors[provider.rawValue] {
                Text(message).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Couldn't connect \(provider.displayName). \(message)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .sheet(isPresented: $showsSignInApp) { SignInAppSheet(provider: provider, store: store, current: status.ownClientID) }
    }

    private func beginAdd() {
        store.beginSignIn(provider) { opener.open($0) }
    }
}

/// What to say when the provider may be blocking the sign-in without ever redirecting back, with the steps behind a disclosure.
private struct BlockedHint: View {
    let provider: OAuthProviderID
    @Environment(\.heronTheme) private var theme
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(SourceCopy.blockedHint(provider)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    ForEach(Array(SourceCopy.howToFixSteps(provider).enumerated()), id: \.offset) { _, step in
                        Text(step).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.top, Spacing.s1)
            } label: {
                Text(SourceCopy.howToFixTitle).font(HeronFont.subLabel).foregroundStyle(theme.ink)
            }
            .accessibilityLabel(SourceCopy.howToFixTitle)
        }
    }
}

/// One account of a provider: its address, Connected or Signed out, its own spinner and error line, Sign in again when it
/// is signed out, and Disconnect.
struct AccountRow: View {
    let provider: OAuthProviderID
    let account: OAuthAccount
    let store: SettingsStore
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener

    private var key: String { provider.accountKey(account.id) }
    private var name: String { SourceCopy.accountName(account, of: provider) }
    private var signedOut: Bool { !account.connected || account.needsSignIn }
    private var reading: Bool { store.syncingAccounts.contains(key) }
    private var busy: Bool { store.isBusy(source: key) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack(spacing: Spacing.s3) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: Spacing.s2) {
                        Text(name).foregroundStyle(theme.ink)
                        if signedOut { HTag(SourceCopy.signedOutTag, tone: .waiting) } else { HTag(SourceCopy.connectedTag, tone: .ok) }
                    }
                    if signedOut {
                        Text(SourceCopy.signedOutSentence(provider)).font(HeronFont.callout).foregroundStyle(theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: Spacing.s3)
                trailing
            }
            if !signedOut, let progress = account.mailProgress {
                Text(verbatim: progress).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let notice = store.accountNotices[key] {
                Text(notice).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let message = store.sourceErrors[key] {
                Text(message).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Couldn't change \(name). \(message)")
            }
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .task(id: reading) {
            if reading { await store.watchAccountRefresh(account, of: provider) }
        }
    }

    @ViewBuilder private var trailing: some View {
        if reading || busy {
            ProgressView().controlSize(.small)
            Text(reading ? SourceCopy.readingAccount : "Working…").font(HeronFont.callout).foregroundStyle(theme.ink2)
        } else {
            if signedOut {
                Button(SourceCopy.signInAgainButton) {
                    store.beginSignIn(provider, accountID: account.id) { opener.open($0) }
                }
                .buttonStyle(HButtonStyle(.primary)).disabled(store.signingIn != nil)
                .accessibilityLabel("Sign in again to \(name)")
            } else {
                Button("Refresh") { Task { await store.refreshAccount(account, of: provider) } }
                    .buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Refresh mail and calendar for \(name)")
            }
        }
        if !busy {
            Button("Disconnect") { store.askToDisconnect(account, of: provider) }
                .buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Disconnect \(name)")
        }
    }
}

/// "Use your Mac's Calendar": one click, then the macOS permission prompt.
struct LocalCalendarRow: View {
    let store: SettingsStore
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener

    private var busy: Bool { store.isBusy(source: "calendar_local") }

    var body: some View {
        if let row = store.reportedConnection("calendar_local") {
            content(row)
        } else {
            UnavailableSourceRow(id: "calendar_local")
        }
    }

    private func content(_ row: ConnectionInfo) -> some View {
        let connected = row.connected
        return VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack(spacing: Spacing.s3) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: Spacing.s2) {
                        Text("Mac Calendar").foregroundStyle(theme.ink)
                        HTag(connected ? "Connected" : "Not connected", tone: connected ? .ok : .neutral)
                    }
                    if connected {
                        Text(row.detail).font(HeronFont.callout).foregroundStyle(theme.ink2)
                    }
                }
                Spacer(minLength: Spacing.s3)
                if busy {
                    ProgressView().controlSize(.small)
                    Text("Working…").font(HeronFont.callout).foregroundStyle(theme.ink2)
                } else if connected {
                    Button("Refresh") { Task { await store.connectLocalCalendar() } }.buttonStyle(HButtonStyle(.secondary))
                    Button("Disconnect") { store.askToDisconnect("calendar_local") }
                        .buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Disconnect Mac Calendar")
                } else {
                    Button("Use your Mac's Calendar") { Task { await store.connectLocalCalendar() } }
                        .buttonStyle(HButtonStyle(.secondary))
                }
            }
            Text(SourceCopy.localCalendarSentence).font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            if let message = store.sourceErrors["calendar_local"] {
                Text(message).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Couldn't connect the Mac Calendar. \(message)")
                if store.localCalendarDenied {
                    Button("Open System Settings") {
                        if let url = URL(string: SourceCopy.privacyCalendarsURL) { opener.open(url) }
                    }.buttonStyle(HButtonStyle(.link))
                }
            }
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }
}

/// "Use your Mac's Mail": one click, then the macOS Automation prompt. Mirrors the Mac Calendar row.
struct LocalMailRow: View {
    let store: SettingsStore
    @State private var showingHistory = false
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener

    private var busy: Bool { store.isBusy(source: "mail_local") }

    var body: some View {
        if let row = store.reportedConnection("mail_local") {
            content(row)
        } else {
            UnavailableSourceRow(id: "mail_local")
        }
    }

    private func content(_ row: ConnectionInfo) -> some View {
        let connected = row.connected
        return VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack(spacing: Spacing.s3) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: Spacing.s2) {
                        Text("Mac Mail").foregroundStyle(theme.ink)
                        HTag(connected ? "Connected" : "Not connected", tone: connected ? .ok : .neutral)
                    }
                    if connected {
                        Text(row.detail).font(HeronFont.callout).foregroundStyle(theme.ink2)
                    }
                }
                Spacer(minLength: Spacing.s3)
                if busy {
                    ProgressView().controlSize(.small)
                    Text(SourceCopy.readingMail).font(HeronFont.callout).foregroundStyle(theme.ink2)
                } else if connected {
                    Button("Refresh") { Task { await store.connectLocalMail() } }.buttonStyle(HButtonStyle(.secondary))
                    Button("Disconnect") { store.askToDisconnect("mail_local") }
                        .buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Disconnect Mac Mail")
                } else {
                    Button("Use your Mac's Mail") { Task { await store.connectLocalMail() } }
                        .buttonStyle(HButtonStyle(.secondary))
                }
            }
            Text(SourceCopy.localMailSentence).font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            if store.canSearchMailHistory {
                Button("Search older mail and other mailboxes…") { showingHistory = true }
                    .buttonStyle(HButtonStyle(.link))
            }
            if store.localMailSkipped > 0 {
                if store.sourceErrors["mail_local"] == nil {
                    Text(SourceCopy.mailSkipped(store.localMailSkipped)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                if connected, !busy {
                    Button("Use what Mail could read") { Task { await store.connectLocalMail(evenIfPartial: true) } }.buttonStyle(HButtonStyle(.link))
                }
            }
            if let message = store.sourceErrors["mail_local"] {
                Text(message).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Couldn't connect the Mac Mail. \(message)")
                if let problem = store.localMailProblem {
                    Button(problem == .automationDenied ? "Open Automation settings" : "Open Internet Accounts") {
                        let target = problem == .automationDenied ? SourceCopy.privacyAutomationURL : SourceCopy.internetAccountsURL
                        if let url = URL(string: target) { opener.open(url) }
                    }.buttonStyle(HButtonStyle(.link))
                }
            }
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .sheet(isPresented: $showingHistory) { MailHistorySheet(store: store) }
        .accessibilityElement(children: .contain)
    }
}

/// Some of the sources as rows with Connect, Scan and Disconnect.
struct SourceRows: View {
    let store: SettingsStore
    let ids: [String]
    let onSheet: (SourceSheet) -> Void

    var body: some View {
        RowGroup {
            ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                if i > 0 { RowDivider() }
                if let row = store.reportedConnection(id) {
                    SourceRow(row: row, store: store, onConnect: { connect(id) }, onManage: { onSheet(.files) })
                } else {
                    UnavailableSourceRow(id: id)
                }
            }
        }
    }

    private func connect(_ id: String) {
        store.clearSourceError(id)
        switch id {
        case "documents": chooseFolder()
        case "calendar": onSheet(.calendar)
        case "email": onSheet(.icloud)
        case "computer": Task { await store.connect(.computer) }
        default: break
        }
    }

    private func chooseFolder() {
        guard let path = FolderPicker.choose() else { return }
        Task { await store.connect(.documents(path: path)) }
    }
}

private struct UnavailableSourceRow: View {
    let id: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(spacing: Spacing.s2) {
            Text(SourceCopy.sourceNames[id] ?? id).foregroundStyle(theme.ink)
            HTag("Status unavailable", tone: .waiting)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

private struct SourceRow: View {
    let row: ConnectionInfo
    let store: SettingsStore
    let onConnect: () -> Void
    let onManage: () -> Void
    @Environment(\.heronTheme) private var theme

    private var busy: Bool { store.isBusy(source: row.id) }
    private var disconnectIssue: String? { store.sourceDisconnectIssue(row.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack(spacing: Spacing.s3) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: Spacing.s2) {
                        Text(row.name).foregroundStyle(theme.ink)
                        HTag(row.connected ? "Connected" : "Not connected", tone: row.connected ? .ok : .neutral)
                    }
                    // "Not connected" is already the tag; the line is for what is connected (an address, a count).
                    if row.connected {
                        Text(row.detail).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: Spacing.s3)
                if busy {
                    ProgressView().controlSize(.small)
                    Text("Working…").font(HeronFont.callout).foregroundStyle(theme.ink2)
                } else {
                    if row.connected {
                        if row.id == "computer" {
                            Button("Refresh profile", action: onConnect).buttonStyle(HButtonStyle(.secondary))
                        }
                        if row.id == "documents" {
                            Button("Folders and files…", action: onManage).buttonStyle(HButtonStyle(.secondary))
                        }
                        if disconnectIssue == nil {
                            Button("Disconnect") { store.askToDisconnect(row.id) }
                                .buttonStyle(HButtonStyle(.secondary))
                                .accessibilityLabel("Disconnect \(row.name)")
                        }
                    } else {
                        Button(SourceCopy.connectTitle(row.id), action: onConnect)
                            .buttonStyle(HButtonStyle(.secondary))
                            .accessibilityLabel(row.id == "computer" ? "Save system profile" : "Connect \(row.name)")
                    }
                }
            }
            if row.id == "computer" {
                Text(SourceCopy.scanSentence).font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            } else if row.id == "documents" && !row.connected {
                Text(SourceCopy.documentsSentence).font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
            // Email and Calendar show their failures in the sheet that made the request, so the row only repeats the ones it caused itself.
            if let disconnectIssue {
                Text(disconnectIssue).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let message = store.sourceErrors[row.id], !(row.id == "email" || row.id == "calendar") || row.connected {
                Text(message).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Couldn't change \(row.name). \(message)")
            }
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }
}

// MARK: Sheets

private struct SheetFrame<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(title).font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            content
        }
        .padding(Spacing.s6)
        .frame(width: 480, alignment: .leading)
        .background(theme.surface)
        .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

private struct MailHistorySheet: View {
    let store: SettingsStore
    @State private var search = MailHistorySearch()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme

    var body: some View {
        SheetFrame(title: "Search Mac Mail") {
            Text("Keep Mail open. This searches senders and subjects from any date across every enabled account, including Junk and Trash where available. Heron skips bodies and attachments and sends nothing to AI.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            TextField("Sender or subject", text: $search.draft)
                .textFieldStyle(.roundedBorder).disabled(search.phase == .searching)
                .onSubmit { search.review() }
            switch search.phase {
            case .editing:
                if !search.draft.isEmpty && MailHistoryQuery(search.draft) == nil {
                    Text("Enter a single line of up to \(MailHistoryQuery.maxLength) characters.").foregroundStyle(theme.danger)
                }
            case .review(let query):
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    Text("Allow one search for").font(HeronFont.subLabel)
                    Text(verbatim: query.text).fixedSize(horizontal: false, vertical: true)
                    Text("Heron shows up to \(MailHistoryQuery.maxMatches) matches with their dates and mailbox names. Closing this sheet clears the results. Your inbox sync stays the same.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            case .searching:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Searching Mail…")
                }
            case .results(let page):
                results(page)
            case .failed(let issue):
                Text(explanation(issue)).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Close") { search.close(); dismiss() }
                    .buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Spacer()
                switch search.phase {
                case .review:
                    Button("Back") { search.cancel() }.buttonStyle(HButtonStyle(.secondary))
                    Button("Search once") { search.confirm(in: store) }
                        .buttonStyle(HButtonStyle(.primary)).disabled(!store.canSearchMailHistory)
                case .searching:
                    Button("Stop search") { search.cancel() }.buttonStyle(HButtonStyle(.secondary))
                default:
                    Button("Review search") { search.review() }.buttonStyle(HButtonStyle(.primary))
                        .disabled(MailHistoryQuery(search.draft) == nil || !store.canSearchMailHistory)
                }
            }
        }
        .onChange(of: store.canSearchMailHistory) { _, allowed in
            if !allowed { search.close(); dismiss() }
        }
        .onDisappear { search.close() }
    }

    @ViewBuilder private func results(_ page: MailHistoryResults) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text("\(page.matches.count) shown · \(page.mailboxes) \(page.mailboxes == 1 ? "mailbox" : "mailboxes") checked")
                .font(HeronFont.subLabel)
            if page.partial {
                Text("Partial results. \(coverage(page))").font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            } else if page.matches.isEmpty {
                Text("No matches in the mailboxes Mail made available.").foregroundStyle(theme.ink2)
            }
        }
        if !page.matches.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.s3) {
                    ForEach(page.matches.indices, id: \.self) { index in
                        let hit = page.matches[index]
                        VStack(alignment: .leading, spacing: Spacing.s1) {
                            Text(verbatim: hit.subject.isEmpty ? "No subject" : hit.subject)
                                .font(HeronFont.subLabel).lineLimit(2)
                            Text(verbatim: hit.sender).font(HeronFont.callout).lineLimit(2)
                            HStack {
                                Text(verbatim: "\(hit.account) · \(hit.mailbox)").lineLimit(2)
                                Spacer()
                                if let date = hit.received {
                                    Text(Date(timeIntervalSince1970: TimeInterval(date)), style: .date)
                                        .fixedSize()
                                }
                            }.font(HeronFont.foot).foregroundStyle(theme.ink2)
                        }.textSelection(.enabled)
                    }
                }
            }.frame(height: min(240, CGFloat(page.matches.count) * 100))
        }
    }

    private func coverage(_ page: MailHistoryResults) -> String {
        switch page.stop {
        case .limit: "The match limit was reached. Try a narrower search."
        case .timeout: "Mail ran out of time. Some mailboxes may be missing."
        case .finished: "Mail couldn't read some accounts, mailboxes or messages."
        }
    }

    private func explanation(_ issue: MailHistoryIssue) -> String {
        switch issue {
        case .denied: SourceCopy.mailAccessDenied
        case .noAccounts: "Mail has no enabled accounts to search."
        case .notRunning: "Open Mail, then review your search again."
        case .disconnected: "Heron couldn't confirm the Mac Mail connection. Check it in Settings."
        case .timeout: "Mail didn't respond in time. Try a narrower search."
        case .unreadable: "Heron couldn't read the mailboxes. Let Mail finish loading and try again."
        }
    }
}

private struct SheetError: View {
    let message: String?
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if let message {
            Text(message).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                .padding(Spacing.s3).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.dangerSoft))
                .accessibilityLabel("Couldn't connect. \(message)")
        }
    }
}

struct CalendarConnectSheet: View {
    let store: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme
    @State private var link = ""

    private var busy: Bool { store.isBusy(source: "calendar") }
    private var canConnect: Bool { !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !busy }

    var body: some View {
        SheetFrame(title: "Connect a calendar by link") {
            Text("Paste your calendar's private link (an ICS link). Heron reads your events and never changes the calendar.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Private ICS link")
                TextField("https://calendar.google.com/calendar/ical/…/basic.ics", text: $link)
                    .textFieldStyle(.roundedBorder).disabled(busy).accessibilityLabel("Private ICS link")
                    .onSubmit { if canConnect { submit() } }
            }
            Text(SourceCopy.calendarHint).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            SheetError(message: store.sourceErrors["calendar"])
            HStack {
                if busy { ProgressView().controlSize(.small); Text("Checking the link…").font(HeronFont.callout).foregroundStyle(theme.ink2) }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction).disabled(busy)
                Button("Connect") { submit() }.buttonStyle(HButtonStyle(.primary)).disabled(!canConnect).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { store.clearSourceError("calendar") }
        // Once it is on its way it can't be taken back, so the sheet stays until it is answered.
        .interactiveDismissDisabled(busy)
    }

    private func submit() {
        Task { if await store.connect(.calendar(url: link.trimmingCharacters(in: .whitespacesAndNewlines))) { dismiss() } }
    }
}

/// iCloud Mail: just the address and an app-specific password. The server, port and TLS are filled in.
struct ICloudConnectSheet: View {
    let store: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener
    @State private var address = ""
    /// Lives only in this sheet: sent once with the request, then cleared.
    @State private var password = ""

    private var busy: Bool { store.isBusy(source: "email") }
    private var canConnect: Bool {
        ![address, password].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } && !busy
    }

    var body: some View {
        SheetFrame(title: "Connect iCloud Mail") {
            Text("Heron reads recent messages in your iCloud inbox so it can answer questions about them. It only reads.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("iCloud email address")
                TextField("you@icloud.com", text: $address).textFieldStyle(.roundedBorder).disabled(busy).accessibilityLabel("iCloud email address")
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("App-specific password")
                SecureField("xxxx-xxxx-xxxx-xxxx", text: $password).textFieldStyle(.roundedBorder).disabled(busy)
                    .accessibilityLabel("App-specific password").onSubmit { if canConnect { submit() } }
            }
            Text(SourceCopy.iCloudWhy).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            Button("Open account.apple.com") {
                if let url = URL(string: SourceCopy.iCloudURL) { opener.open(url) }
            }.buttonStyle(HButtonStyle(.link))
            SheetError(message: store.sourceErrors["email"])
            HStack {
                if busy { ProgressView().controlSize(.small); Text("Signing in…").font(HeronFont.callout).foregroundStyle(theme.ink2) }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction).disabled(busy)
                Button("Connect") { submit() }.buttonStyle(HButtonStyle(.primary)).disabled(!canConnect).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { store.clearSourceError("email") }
        // Once it is on its way it can't be taken back, so the sheet stays until it is answered.
        .interactiveDismissDisabled(busy)
        .onDisappear { password = "" }
    }

    private func submit() {
        let request = SourceConnection.iCloudMail(address: address.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
        Task {
            if await store.connect(request) { password = ""; dismiss() }
        }
    }
}

/// The owner's own Google or Microsoft app: its client ID and, for Google, its client secret. The core keeps them in the Keychain.
struct SignInAppSheet: View {
    let provider: OAuthProviderID
    let store: SettingsStore
    /// The client ID already set up, if any. Its secret is never shown again.
    let current: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener
    @State private var clientID: String
    /// Lives only in this sheet: sent once with the request, then cleared.
    @State private var secret = ""
    @State private var busy = false
    @State private var copied = false

    init(provider: OAuthProviderID, store: SettingsStore, current: String?) {
        self.provider = provider
        self.store = store
        self.current = current
        _clientID = State(initialValue: current ?? "")
    }

    private var needsSecret: Bool { provider == .google }
    private var canSave: Bool {
        !(needsSecret ? [clientID, secret] : [clientID]).contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } && !busy
    }

    var body: some View {
        SheetFrame(title: SourceCopy.setUpSignIn(provider)) {
            Text(SourceCopy.signInAppSteps(provider)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Button(provider == .google ? "Open Google Cloud" : "Open Microsoft Entra") {
                if let url = URL(string: SourceCopy.signInAppURL(provider)) { _ = opener.open(url) }
            }.buttonStyle(HButtonStyle(.link))
            if provider == .microsoft {
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    SectionLabel("Redirect address")
                    HStack {
                        Text(verbatim: SourceCopy.microsoftRedirect).foregroundStyle(theme.ink).textSelection(.enabled)
                        Spacer(minLength: Spacing.s2)
                        Button(copied ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            copied = NSPasteboard.general.setString(SourceCopy.microsoftRedirect, forType: .string)
                        }
                        .buttonStyle(HButtonStyle(.secondary)).accessibilityLabel(copied ? "Copied" : "Copy the redirect address")
                        .task(id: copied) {
                            guard copied else { return }
                            do { try await Task.sleep(for: .seconds(2)) } catch { return }
                            copied = false
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel(provider == .microsoft ? "Application (client) ID" : "Client ID")
                TextField(provider == .google ? "….apps.googleusercontent.com" : "11111111-2222-3333-4444-555555555555", text: $clientID)
                    .textFieldStyle(.roundedBorder).disabled(busy).accessibilityLabel("Client ID")
            }
            if needsSecret {
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    SectionLabel("Client secret")
                    SecureField("Client secret", text: $secret).textFieldStyle(.roundedBorder).disabled(busy).accessibilityLabel("Client secret")
                        .onSubmit { if canSave { save() } }
                }
            }
            Text(SourceCopy.signInAppNote(provider)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            SheetError(message: store.sourceErrors[SettingsStore.signInAppKey(provider)])
            HStack {
                if current != nil {
                    Button("Remove") { run(nil) }.buttonStyle(HButtonStyle(.secondary)).disabled(busy)
                        .accessibilityLabel("Remove your \(provider.displayName) app")
                }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction).disabled(busy)
                Button("Save") { save() }.buttonStyle(HButtonStyle(.primary)).disabled(!canSave).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { store.clearSourceError(SettingsStore.signInAppKey(provider)) }
        .interactiveDismissDisabled(busy)
        .onDisappear { secret = "" }
    }

    private func save() {
        run((clientID.trimmingCharacters(in: .whitespacesAndNewlines), secret.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private func run(_ app: (clientID: String, clientSecret: String)?) {
        busy = true
        Task {
            if await store.setSignInApp(provider, app) { secret = ""; dismiss() }
            busy = false
        }
    }
}

struct EmailConnectSheet: View {
    let store: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme
    @State private var host = ""
    @State private var address = ""
    /// Lives only in this sheet: sent once with the request, then cleared. The store never sees it except as the request's argument.
    @State private var password = ""

    private var busy: Bool { store.isBusy(source: "email") }
    private var canConnect: Bool {
        ![host, address, password].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } && !busy
    }

    var body: some View {
        SheetFrame(title: "Connect a mailbox with an app password") {
            Text("Heron reads recent messages in your inbox so it can answer questions about them. It signs in with an app password you create for it.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Mail server")
                TextField("imap.gmail.com", text: $host).textFieldStyle(.roundedBorder).disabled(busy).accessibilityLabel("Mail server")
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Email address")
                TextField("you@example.com", text: $address).textFieldStyle(.roundedBorder).disabled(busy).accessibilityLabel("Email address")
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("App password")
                SecureField("App password", text: $password).textFieldStyle(.roundedBorder).disabled(busy).accessibilityLabel("App password")
                    .onSubmit { if canConnect { submit() } }
            }
            Text(SourceCopy.emailHint).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            SheetError(message: store.sourceErrors["email"])
            HStack {
                if busy { ProgressView().controlSize(.small); Text("Signing in…").font(HeronFont.callout).foregroundStyle(theme.ink2) }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction).disabled(busy)
                Button("Connect") { submit() }.buttonStyle(HButtonStyle(.primary)).disabled(!canConnect).keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { store.clearSourceError("email") }
        // Once it is on its way it can't be taken back, so the sheet stays until it is answered.
        .interactiveDismissDisabled(busy)
        .onDisappear { password = "" }
    }

    private func submit() {
        let request = SourceConnection.email(host: host.trimmingCharacters(in: .whitespacesAndNewlines),
                                             username: address.trimmingCharacters(in: .whitespacesAndNewlines),
                                             password: password, port: nil, tls: nil)
        Task {
            if await store.connect(request) { password = ""; dismiss() }
        }
    }
}

/// The sheet Disconnect opens: it says what Heron will forget (for an account, which address), and changes nothing until the
/// user confirms.
struct SourceDisconnectConfirmView: View {
    let pending: PendingDisconnect
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.heronTheme) private var theme

    init(source: ConnectionInfo, onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void) {
        self.init(pending: .source(source), onCancel: onCancel, onConfirm: onConfirm)
    }

    init(pending: PendingDisconnect, onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void) {
        self.pending = pending
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        SheetFrame(title: SourceCopy.disconnectTitle(pending)) {
            Text(SourceCopy.forgetSentence(pending)).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Text("You can connect it again later.").foregroundStyle(theme.ink2)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Disconnect and forget", action: onConfirm).buttonStyle(HButtonStyle(.danger))
            }
        }
    }
}
