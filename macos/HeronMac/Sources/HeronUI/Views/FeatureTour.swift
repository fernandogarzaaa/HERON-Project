import Foundation
import HeronCore

enum TourGoal: Int, CaseIterable, Identifiable {
    case ask, permissions, model, appearance
    case accounts, files, apps, history, reminders
    case memory, suggestions, teach
    case schedules, agents, review
    case practice, voice, phone

    var id: Self { self }
    var previous: Self? { Self(rawValue: rawValue - 1) }
    var next: Self? { Self(rawValue: rawValue + 1) }

    var section: String? {
        switch self {
        case .ask: "Start here"
        case .accounts: "Find my work"
        case .memory: "Learn from me"
        case .schedules: "Work for me"
        case .practice: "Talk and practice"
        default: nil
        }
    }

    var title: String {
        switch self {
        case .ask: "Ask a question"
        case .permissions: "Control actions"
        case .model: "Choose AI and costs"
        case .accounts: "Mail and calendars"
        case .files: "Search my files"
        case .reminders: "Track replies and bills"
        case .history: "Resume AI sessions"
        case .memory: "Review memories"
        case .teach: "Teach a task"
        case .suggestions: "Get suggestions"
        case .schedules: "Schedule work"
        case .agents: "Create a team"
        case .voice: "Talk out loud"
        case .appearance: "Personalize my bot"
        case .apps: "Connect apps"
        case .review: "Check a result"
        case .practice: "Rehearse a call"
        case .phone: "Use my iPhone"
        }
    }

    var symbol: String {
        switch self {
        case .ask: "bubble.left"
        case .permissions: "hand.raised"
        case .model: "chart.bar"
        case .accounts: "envelope"
        case .files: "folder"
        case .reminders: "bell"
        case .history: "rectangle.stack"
        case .memory: "brain"
        case .teach: "hand.point.up.left"
        case .suggestions: "lightbulb"
        case .schedules: "clock"
        case .agents: "person.2"
        case .voice: "waveform"
        case .appearance: "paintbrush"
        case .apps: "puzzlepiece.extension"
        case .review: "list.bullet.rectangle"
        case .practice: "person.wave.2"
        case .phone: "iphone"
        }
    }
}

enum TourLink: Hashable {
    case settings(SettingsTab)
    case page(Destination)

    var title: String {
        switch self {
        case .settings(let tab): "Settings › \(tab.title)"
        case .page(let destination): destination.title
        }
    }
}

struct TourReading: Equatable {
    let label: String
    let value: String?

    init(_ label: String, _ value: String?) {
        self.label = label
        self.value = value
    }

    init(_ label: String, enabled: Bool?) {
        self.init(label, enabled.map { $0 ? "On" : "Off" })
    }
}

struct TourPage {
    let heading: String
    let choice: String
    let boundary: String
    let readings: [TourReading]
    let links: [TourLink]
}

@MainActor
struct FeatureTour {
    let model: AppModel

    private var name: String {
        model.showsSetup ? model.firstRun.botNameShown : model.agentName
    }

    private var settings: CoreSettings? {
        switch model.settings.loadState {
        case .loading, .failed: nil
        case .idle, .loaded: model.settings.settings
        }
    }

    private func source(_ id: String, _ label: String) -> TourReading {
        let row = settings?.connections.first { $0.id == id && $0.connectionReported }
        return TourReading(label, row.map { $0.connected ? "Connected" : "Not connected" })
    }

    private func account(_ provider: OAuthProviderID) -> TourReading {
        guard settings != nil else { return TourReading(provider.displayName, nil) }
        let status = model.settings.oauthProviders.first { $0.provider == provider }
        let value = status.map { item in
            if item.accounts.contains(where: \.needsSignIn) { return "Check sign-in" }
            if item.connected { return "Connected" }
            return item.clientConfigured ? "Not connected" : "Unavailable"
        }
        return TourReading(provider.displayName, value)
    }

    private func flag(_ field: CoreSettings.Unreported) -> Bool? {
        guard let settings, !settings.unreported.contains(field) else { return nil }
        switch field {
        case .awareness:
            guard model.settings.awarenessIssue == nil else { return nil }
            guard let latest = model.settings.awarenessStatus else { return settings.awareness }
            return model.settings.awarenessIsStale(at: Date()) ? nil : latest.enabled
        case .keepWorking: return model.hasBootstrapped ? model.keepWorking.isOn : settings.keepWorking
        case .readRepliesAloud: return model.hasBootstrapped && !model.needsFirstRun ? model.settings.readRepliesAloud : settings.readRepliesAloud
        case .agentLink: return model.hasBootstrapped && !model.needsFirstRun ? model.link.isOn : settings.agentLink
        case .unrestricted: return settings.unrestricted
        }
    }

    func page(_ goal: TourGoal) -> TourPage {
        switch goal {
        case .ask:
            return TourPage(
                heading: "Start with a question",
                choice: "Ask \(name) on Home or in Chat. Try “Turn these notes into a checklist.” For help with selected text in another app, enable Quick Ask in General.",
                boundary: "Leave Quick Ask off if you prefer to paste text yourself. Using the shortcut can send selected text to your model. Exclude apps in Connectors.",
                readings: [TourReading("Quick Ask shortcut", model.quick.shortcutStatus)],
                links: [.page(.chat), .settings(.general)]
            )
        case .permissions:
            return TourPage(
                heading: "Decide when \(name) should ask",
                choice: "Choose Read only for research or Ask first to review changes, sends and commands. Auto and Don’t ask allow more actions without a prompt.",
                boundary: "Leave Unrestricted off to keep the command sandbox and approval prompts. It applies to typed Mac chats. It cannot grant macOS permissions or sign you into an account.",
                readings: [TourReading("Standard mode", settings?.mode.title), TourReading("Unrestricted", enabled: flag(.unrestricted))],
                links: [.settings(.permissions), .page(.inbox)]
            )
        case .model:
            let spending = model.settings.loadState == .loaded ? model.settings.usage?.spending : nil
            return TourPage(
                heading: "Choose who answers and what to spend",
                choice: "Use your own AI account or API key. Heron includes no credits. Keep account switching off if only your selected account should receive the chat and charge for it.",
                boundary: "Usage shows estimates and lets you set daily or monthly limits for pay-per-use models. Unknown prices can leave gaps. Limits exclude subscriptions and models running on this Mac.",
                readings: [
                    TourReading("Switch accounts", enabled: settings?.switchAccounts),
                    TourReading("Daily limit", spending.map { $0.dayLimit.map(Spending.dollars) ?? "No limit" }),
                    TourReading("Monthly limit", spending.map { $0.monthLimit.map(Spending.dollars) ?? "No limit" })
                ],
                links: [.settings(.model), .settings(.usage)]
            )
        case .appearance:
            return TourPage(
                heading: "Make \(name) feel familiar",
                choice: "Change the name and instructions in Settings › Name and character. Open Look to choose the character, colors and text size you prefer.",
                boundary: "Keep personal details out of the instructions unless you want your AI provider to receive them with your requests.",
                readings: [TourReading("Main bot", name)],
                links: [.settings(.heron), .settings(.appearance)]
            )
        case .accounts:
            return TourPage(
                heading: "Prepare for a meeting",
                choice: "Choose Google or Microsoft for one account. Mac Calendar reads all calendars. Mac Mail syncs up to 300 inbox messages from 14 days across accounts. Approve each older-mail search separately.",
                boundary: "Leave mail or calendars disconnected to keep them out. Synced text can reach your model. Disconnect here and revoke provider access in the account’s security settings.",
                readings: [
                    account(.google), account(.microsoft), source("mail_local", "Mac Mail"), source("calendar_local", "Mac Calendar"),
                    source("email", "App password mailbox"), source("calendar", "Calendar link")
                ],
                links: [.settings(.connections)]
            )
        case .files:
            let wideSearch = settings == nil ? nil : model.settings.library.status?.enabled
            let control = "Search across this Mac and connected accounts"
            let choice = switch wideSearch {
            case .some(true): "For narrower coverage, turn off \(control) in Connectors."
            case .some(false): "For wider coverage, turn on \(control) in Connectors."
            case nil: "In Connectors, check \(control) to see whether it’s on and what it can find."
            }
            return TourPage(
                heading: "Choose where to search",
                choice: "Use Your files for specific folders. \(choice)",
                boundary: "This Mac saves a system profile. Mac-wide search indexes accessible files locally and includes synced mail, calendars and allowed AI sessions. Chat can send matching passages to your model.",
                readings: [
                    source("documents", "Your files"), source("computer", "This Mac"),
                    TourReading("Mac-wide search", enabled: wideSearch)
                ],
                links: [.settings(.connections)]
            )
        case .apps:
            let plugins = model.plugins
            let added = plugins.loadState == .loaded && plugins.error == nil ? plugins.apps.filter(\.isAdded) : nil
            let automatic = added?.filter { $0.offersActiveLookups && $0.lookups }
            let enabled = automatic.flatMap { readers -> String? in
                let permitted = readers.compactMap(\.permittedLookupCount)
                guard permitted.count == readers.count else { return nil }
                return String(permitted.filter { $0 > 0 }.count)
            }
            return TourPage(
                heading: "Use an app you already work in",
                choice: "Browse apps in Connectors for documents, customer records or developer guides. Add only the services you need. Check the provider and address before signing in.",
                boundary: "A service can see what you send. Keep automatic lookups off to review each request. In Apps and plugins you can turn off a tool or disconnect the app.",
                readings: [
                    TourReading("Apps added", added.map { String($0.count) }),
                    TourReading("Apps with automatic lookups", enabled)
                ],
                links: [.page(.plugins), .settings(.connections)]
            )
        case .reminders:
            let follow = model.followUps
            let bills = model.bills
            return TourPage(
                heading: "Catch missed replies and renewals",
                choice: "After connecting mail, turn on mail checks separately in Waiting on others for promises or Money for renewals. Leave both off if you only want to ask about email yourself.",
                boundary: "Waiting on others sends relevant correspondence to your model. Money sends lines about money. Turn off a check to stop it, then use that page’s removal control to clear previous results.",
                readings: [
                    TourReading("Mail for follow-ups", enabled: follow.hasLoaded && follow.loadError == nil ? follow.list.mail : nil),
                    TourReading("Mail for bills", enabled: bills.hasLoaded && bills.loadError == nil ? bills.list.on : nil)
                ],
                links: [.page(.followUps), .page(.bills)]
            )
        case .history:
            let history = model.inherit
            let found = history.loadState == .loaded && history.error == nil ? history.found : nil
            return TourPage(
                heading: "Pick up work from another AI tool",
                choice: "Turn on Find my sessions from other AI tools to read local history. \(name) can save excerpts as unconfirmed memories. Leave it off to skip new session reads. Turn on Ask before work moves to review account changes at a limit.",
                boundary: "Continue and Import send session text to the receiving provider, which can be a different company. Import can include finished sessions. This tour never scans your history.",
                readings: [
                    TourReading("Find my sessions", enabled: found?.enabled),
                    TourReading("Ask before moving work", enabled: found.map { $0.onLimit == .ask })
                ],
                links: [.page(.sessions), .page(.memory)]
            )
        case .memory:
            let memory = model.memory
            let count = memory.loadState == .loaded && memory.query.isEmpty
                ? String(memory.memories.lazy.filter { !$0.confirmed && !$0.hasExpired }.count) : nil
            return TourPage(
                heading: "Choose what belongs in future answers",
                choice: "In Settings › General, turn “Learn about me from conversations” on to let \(name) suggest memories from chats. In Memory, confirm, edit or forget facts.",
                boundary: "Off stops automatic suggestions from new chats. It keeps existing memories. Suggestions can use your model account. Confirmed facts can go into future prompts.",
                readings: [TourReading("Learn about me from conversations", enabled: model.settings.automaticMemory),
                           TourReading("To review in loaded memories", count)],
                links: [.page(.memory), .settings(.general)]
            )
        case .teach:
            let show = model.show
            let learned = show.loadState == .loaded && show.error == nil ? String(show.learned.count) : nil
            return TourPage(
                heading: "Teach \(name) a repeatable task",
                choice: "Use Taught by showing only for a task you want to repeat. Start showing, demonstrate the steps, then Stop and check. Remove sensitive lines before asking your model to write the steps. Discard a recording or forget a saved task there.",
                boundary: "Accessibility and Input Monitoring let \(name) follow clicks, typing and window names during a demonstration. Privacy filters can miss sensitive details. Improving itself lets you review proposed skills and roll back revisions.",
                readings: [TourReading("Showing a task", enabled: show.isShowing), TourReading("Learned tasks", learned)],
                links: [.page(.shown), .page(.evolution)]
            )
        case .suggestions:
            let offers = model.offers.error == nil ? model.offers.settings : nil
            let legacy = offers?.usesLegacyWork == true
            let awareness = flag(.awareness)
            let choice: String
            if legacy, let summary = model.offers.summary(agentName: name, awareness: awareness, sessionsEnabled: model.offerSessionAccess) {
                choice = "\(summary) In Connectors, turn off Legacy work to stop it, or choose a source to switch to suggestions you approve."
            } else {
                choice = "In Connectors, choose a source to start suggestions. Use Bring me tasks to approve to pause or resume them. AI sessions also need session discovery."
            }
            return TourPage(
                heading: legacy ? "Choose how work starts" : "Get offers of work to review",
                choice: choice,
                boundary: "Work checks can cost money before you approve a task. Awareness tracks folder and chat activity separately. “Suggest memories from activity” can send file names to your model and use paid tokens.",
                readings: [
                    TourReading(legacy ? "Legacy work" : "Bring me tasks to approve", enabled: offers?.isOn),
                    TourReading("Awareness", enabled: awareness)
                ],
                links: [.settings(.connections), .page(.inbox)]
            )
        case .schedules:
            let schedules = model.schedules
            return TourPage(
                heading: "Repeat work on a schedule",
                choice: "Use On a schedule for recurring jobs. Confirming a schedule suggestion in the Inbox saves it switched off. Enable it when ready, or dismiss the suggestion to stop seeing it for that request.",
                boundary: "Keep working while I’m away helps a plugged-in Mac stay awake. Sleeping or quitting interrupts work. Leave subscription access off unless you want schedules to use that login on their own and your provider allows it.",
                readings: [
                    TourReading("Active schedules", schedules.loadState == .loaded ? String(schedules.active.count) : nil),
                    TourReading("Keep working while away", enabled: flag(.keepWorking)),
                    TourReading("Unattended subscription", enabled: settings?.allowSubscriptionUnattended)
                ],
                links: [.page(.schedules), .settings(.general), .settings(.model)]
            )
        case .agents:
            let roster = model.agents
            let count = roster.loadState == .loaded ? String(roster.agents.filter { !$0.isDefault }.count) : nil
            return TourPage(
                heading: "Give a separate agent a job",
                choice: "Use Agents for a dedicated role or a team. Choose its instructions and model account. Stay with the main chat for a one-off request. Open Everything made to review documents and trackers your agents produce.",
                boundary: "Each agent’s model can receive the work you give it and may charge for use. Check the account before sharing private details.",
                readings: [TourReading("Additional agents", count)],
                links: [.page(.agents), .page(.artifacts)]
            )
        case .review:
            let activity = model.activity
            let debugger = model.debugger
            return TourPage(
                heading: "Check how an answer was reached",
                choice: "In Activity, check what ran, changed or was refused. In Debugger, open a saved run to see its steps. Compare runs to find where two answers diverged.",
                boundary: "Replay walks through saved steps without repeating the actions or spending on a new model call. Check for private details before sharing a trace.",
                readings: [
                    TourReading("Activity entries loaded", activity.loadState == .loaded ? String(activity.log.entries.count) : nil),
                    TourReading("Runs loaded", debugger.loadState == .loaded ? String(debugger.runs.count) : nil)
                ],
                links: [.page(.activity), .page(.debugger)]
            )
        case .practice:
            return TourPage(
                heading: "Rehearse a difficult conversation",
                choice: "Choose a scenario and a partner in Practice. Type your answers to keep the microphone off, or speak and choose to review each answer before sending it.",
                boundary: "Use sample details. Your model can receive the conversation for replies and feedback. Review the score and transcript afterward or delete the session from Practice.",
                readings: [
                    TourReading("Practice session", model.practice.isActive ? "In progress" : "Idle"),
                    TourReading("Review spoken answers", enabled: model.practice.reviewBeforeSending)
                ],
                links: [.page(.practice), .settings(.voice)]
            )
        case .voice:
            return TourPage(
                heading: "Speak when you want to",
                choice: "Press Talk to start and stop the microphone. Turn on Read replies aloud to hear typed conversations too. Leave Agent Link off for push-to-talk use.",
                boundary: "Agent Link uses the camera to detect someone at the desk and listens with the microphone when someone is there. Pause or turn it off in Agent Link. A spoken yes in Talk doesn’t approve an action.",
                readings: [
                    TourReading("Read replies aloud", enabled: flag(.readRepliesAloud)),
                    TourReading("Agent Link", enabled: flag(.agentLink))
                ],
                links: [.settings(.voice), .settings(.agentLink)]
            )
        case .phone:
            let listing = model.phones.error == nil ? model.phones.listing : nil
            return TourPage(
                heading: "Reach this Mac from your iPhone",
                choice: "Pair your iPhone in Phone to chat, give this Mac jobs and answer requests. Skip pairing to keep this access off. Remove a paired phone here if you stop using it.",
                boundary: "Keep the pairing code private. A paired phone can approve notes and work-folder files. Broader approvals such as commands and email need separate Face ID setup on the phone and confirmation here.",
                readings: [TourReading("Paired phones", listing.map { String($0.phones.count) })],
                links: [.settings(.phone)]
            )
        }
    }
}
