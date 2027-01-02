import Foundation

/// The places of the sidebar: five rows, and Settings at its foot. Every page of Heron lives in one of them, so a new page gets
/// a place here and an entry in the search, and never a row of its own.
public enum Place: String, CaseIterable, Sendable, Identifiable, Hashable {
    case home, chat, projects, agents, office, settings
    public var id: String { rawValue }

    /// The sidebar's rows, in order. Settings stands at the foot.
    public static let rows: [Place] = [.home, .chat, .projects, .agents, .office]

    public var title: String { rawValue.capitalized }

    public var symbol: String {
        switch self {
        case .home: "house"
        case .chat: "bubble.left"
        case .projects: "folder"
        case .agents: "person.2"
        case .office: "building.2"
        case .settings: "gearshape"
        }
    }

    /// The page its row opens.
    public var front: Destination {
        switch self {
        case .home: .today
        case .chat: .chat
        case .projects: .projects
        case .agents: .agents
        case .office: .office
        case .settings: .settings
        }
    }

    /// Every page that lives here, its front first.
    public var pages: [Destination] {
        switch self {
        case .home: [.today, .inbox, .tasks, .followUps, .bills, .activity]
        case .chat: [.chat, .sessions]
        case .projects: [.projects, .artifacts]
        case .agents: [.agents, .jobs, .runs, .schedules, .shown]
        case .office: [.office, .calls, .practice]
        case .settings: [.settings, .memory, .plugins, .passwords, .evolution, .debugger]
        }
    }

    /// The pages side by side at its top, as segments. A place without any shows its pages one at a time.
    public var segments: [Destination] {
        switch self {
        case .chat: [.chat, .sessions]
        case .projects: [.projects, .artifacts]
        case .agents: [.agents, .jobs, .runs]
        case .home, .office, .settings: []
        }
    }

    /// ⌘1 to ⌘5 for the rows.
    public var shortcutDigit: Int? { Self.rows.firstIndex(of: self).map { $0 + 1 } }
}

public extension Destination {
    var place: Place { Place.allCases.first { $0.pages.contains(self) } ?? .home }

    /// The page this one was opened from, for the way back. nil for the front of a place and its segments.
    var parent: Destination? {
        switch self {
        case .inbox, .tasks, .followUps, .bills, .activity: .today
        case .schedules, .shown: .jobs
        case .calls, .practice: .office
        case .memory, .plugins, .passwords, .evolution, .debugger: .settings
        default: nil
        }
    }

    /// Its name on a segment.
    var segmentTitle: String { self == .chat ? "Yours" : title }

    /// What it was called before the five places. The search finds it by these too.
    var formerName: String? {
        switch self {
        case .today: "Today"
        case .artifacts: "Artifacts"
        case .tasks: "Tasks"
        case .schedules: "Schedules"
        case .followUps: "Follow-ups"
        case .bills: "Bills"
        case .sessions: "AI sessions"
        case .shown: "Show Heron"
        case .jobs: "Jobs"
        case .evolution: "Evolution"
        case .calls: "Calls"
        case .practice: "Practice"
        case .plugins: "Plugins"
        default: nil
        }
    }

    /// The page to keep a person on a small thing: one sentence on what it is for.
    var purpose: String {
        switch self {
        case .today: "What needs you, what runs and what is done"
        case .chat: "Every conversation, with its history beside it"
        case .projects: "Chats, results and other tools' work that belong together"
        case .artifacts: "Documents, trackers and pages your agents made"
        case .inbox: "What waits for your yes or no, and offers of work"
        case .memory: "What is known about you. Correct it or remove it here"
        case .tasks: "Your to-do list. Agents can add to it"
        case .schedules: "Jobs that run by themselves, like every Monday at 9"
        case .followUps: "Who owes you an answer, and what you promised"
        case .bills: "Bills, subscriptions and what your statements say"
        case .activity: "Everything that was done, with Undo"
        case .agents: "Who works for you, and how each is set up"
        case .office: "Your agents at work in their 3D room"
        case .sessions: "Resume work from Claude Code, Codex, Cursor and others"
        case .shown: "Do a task once, and it is learned"
        case .jobs: "Scheduled, taught and ready-made jobs"
        case .runs: "Each piece of work, and the files it changed"
        case .evolution: "Limits that were noticed, and changes you can accept"
        case .debugger: "The steps behind an answer, and saved runs compared"
        case .calls: "Send an agent to a Meet, Teams or Zoom call"
        case .practice: "Rehearse an interview, a pitch or a hard talk"
        case .passwords: "Sign-ins kept for websites"
        case .plugins: "More apps and ready-made ways of working"
        case .settings: "How Heron works for you"
        }
    }
}

// MARK: Settings

/// One entry of Settings › Advanced: a tab of settings, or a page that lives there.
enum SettingsEntry: Hashable, Identifiable {
    case tab(SettingsTab)
    case page(Destination)

    var id: Self { self }

    var title: String {
        switch self {
        case .tab(let tab): tab.title
        case .page(let page): page.title
        }
    }

    var symbol: String {
        switch self {
        case .tab(let tab): tab.symbol
        case .page(let page): page.symbol
        }
    }

    struct Group: Identifiable {
        let title: String?
        let entries: [SettingsEntry]
        var id: String { title ?? "" }
    }

    /// The list, in the order it is read.
    static let groups: [Group] = [
        Group(title: nil, entries: [.tab(.general), .tab(.heron), .tab(.appearance), .tab(.voice), .tab(.phone), .tab(.headsUps)]),
        Group(title: "What it knows", entries: [.page(.memory), .tab(.connections), .page(.passwords)]),
        Group(title: "How it works", entries: [.tab(.model), .tab(.permissions), .tab(.usage), .tab(.agentLink), .tab(.virtualMachine),
                                               .page(.evolution), .page(.debugger)]),
    ]
}

extension AppModel {
    /// What Settings shows. Connectors holds the connected accounts and the apps and plugins to add.
    var settingsEntry: SettingsEntry {
        switch selection {
        case .settings: .tab(settingsTab)
        case .plugins: .tab(.connections)
        default: .page(selection)
        }
    }

    func open(_ entry: SettingsEntry) {
        switch entry {
        case .tab(let tab): openSettings(tab)
        case .page(let page): go(page)
        }
    }

    /// The Simple list is on screen, and not one of its pages.
    var showsSimpleSettings: Bool { selection == .settings && !preferences.advancedSettings && !settingsTabIsOpen }

    /// The way back of a page that was opened from another.
    func goBack() {
        if selection == .settings { settingsTabIsOpen = false } else if selection.place == .settings { openSettingsList() } else if let parent = selection.parent { go(parent) }
    }

    /// Settings as its row in the sidebar opens it: the Simple list, or Advanced where it was left.
    public func openSettingsList() {
        guard !practice.isActive else { return }
        settingsTabIsOpen = false
        go(.settings)
    }

    /// ⌘, and the menu bar.
    public func showSettingsFromMenu() {
        if showsSetup { settingsOverSetup = true } else { openSettingsList() }
        bringForward?()
    }

    /// How many things wait on a page for the owner.
    func attention(_ page: Destination) -> Int {
        switch page {
        case .inbox: waitingCount
        case .tasks: tasks.openCount
        case .evolution: evolution.readyCount + evolution.pendingProposalCount
        default: 0
        }
    }
}
