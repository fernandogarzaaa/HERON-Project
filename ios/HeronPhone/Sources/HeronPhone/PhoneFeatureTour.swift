import Foundation

struct PhoneFeatureTour {
    enum Goal: Int, CaseIterable, Identifiable {
        case pairing, chat, cost, appearance, phoneData, approvals, voice, practice, schedules, quiet, team
        case memory, teaching, accounts, apps, search, sessions, review, suggestions

        var id: Int { rawValue }
        var previous: Self? { Self(rawValue: rawValue - 1) }
        var next: Self? { Self(rawValue: rawValue + 1) }
    }

    enum Destination: String, Identifiable {
        case conversations = "Conversations"
        case persona = "Name & personality"
        case look = "Look"
        case debugger = "Agent debugger"
        case sessions = "Import past AI sessions"
        case models = "Models"
        case usage = "Usage"
        case reach = "What Heron can reach"
        case rules = "Ask me first"
        case voice = "Voice"
        case practice = "Practice"
        case jobs = "Your jobs"
        case quiet = "Quiet hours"
        case general = "General"
        case memory = "Memory & Evolution"

        var id: String { rawValue }
    }

    struct Step {
        let title: String
        let symbol: String
        let status: String
        let benefit: String
        let data: String
        let choice: String
        let destinations: [Destination]
    }

    enum Connection: String {
        case unpaired = "Pair a Mac first"
        case revoked = "Pair again"
        case connecting = "Connecting to Mac"
        case away = "Mac unavailable"
        case connected = "Connected to Mac"
        case demo = "Demo computer"
    }

    let name: String
    let connection: Connection
    var phoneSwitches: [ReachKind]? = []
    var blockedSwitches: [ReachKind] = []
    var pendingSwitches: [ReachKind] = []
    var aiAllowed: Bool?
    var autoMemory: Bool?
    var quietHours: QuietHours?
    var quietRefreshFailed = false
    var jobsReadOnly: Bool?
    var jobsPaused: Bool?

    @MainActor
    static func current(_ model: PhoneModel, checkPhoneAccess: Bool = true) -> Self {
        let name = model.mainName
        guard let computer = model.chosen else { return Self(name: name, connection: .unpaired) }
        let connection: Connection
        if model.isDemo {
            connection = .demo
        } else {
            switch model.status {
            case .connecting: connection = .connecting
            case .awake: connection = .connected
            case .away: connection = .away
            case .notPaired: return Self(name: name, connection: .revoked)
            }
        }
        var tour = Self(name: name, connection: connection)
        if checkPhoneAccess && connection != .demo {
            for kind in ReachKind.allCases {
                switch model.reach.switchAccess(kind, for: computer) {
                case .yes: tour.phoneSwitches?.append(kind)
                case .no: tour.blockedSwitches.append(kind)
                case .notAsked: tour.pendingSwitches.append(kind)
                case nil: break
                }
            }
        } else {
            tour.phoneSwitches = nil
        }
        if connection == .connected {
            if !model.aiToAllow.isEmpty { tour.aiAllowed = false }
            else if !model.aiAllowed.isEmpty { tour.aiAllowed = true }
            if model.computerSettingsProblem == nil { tour.autoMemory = model.computerSettings?.general.autoMemory }
            tour.quietHours = model.quietHours
            if case .failed = model.quietPhase { tour.quietRefreshFailed = true }
            tour.jobsReadOnly = model.jobs?.readOnly
            tour.jobsPaused = model.jobs?.paused
        }
        return tour
    }

    private var phoneStatus: String {
        switch connection {
        case .unpaired, .revoked: return connection.rawValue
        case .demo: return "Demo switches only"
        default:
            guard let phoneSwitches else { return "Check in What Heron can reach" }
            let groups = [("Blocked by iOS", blockedSwitches), ("Needs iOS permission", pendingSwitches), ("Switched on here", phoneSwitches)]
            let lines: [String] = groups.compactMap { label, kinds in
                kinds.isEmpty ? nil : "\(label) · \(kinds.map(\.name).formatted(.list(type: .and)))"
            }
            return lines.isEmpty ? "All phone data switches off" : lines.joined(separator: "\n")
        }
    }

    private var quietStatus: String {
        let check = connection == .connected ? "Check in Quiet hours" : connection.rawValue
        if quietRefreshFailed { return "Refresh in Quiet hours" }
        guard let hours = quietHours else { return check }
        let state: String
        if QuietDay(hours) != nil { state = "On at last check" }
        else if hours.from == nil && hours.to == nil { state = "Off at last check" }
        else { state = check }
        return hours.readOnly == true ? "\(state) · View only" : state
    }

    private var checkMac: String { connection == .connected ? "Check on Mac" : connection.rawValue }

    func step(_ goal: Goal) -> Step {
        let active = connection == .connected || connection == .demo
        let local = connection != .unpaired && connection != .revoked
        let mac = "Check on Mac"
        switch goal {
        case .pairing:
            return Step(title: "Connect my iPhone", symbol: "qrcode.viewfinder", status: connection.rawValue,
                        benefit: "Reach \(name) from your phone while your Mac is available.",
                        data: "The pairing code links this phone to your computer. Use only a code you just opened on your own Mac.",
                        choice: "On your Mac, open Settings, then Phone and choose Pair a phone. Close the tour to scan or paste the code on the welcome screen or under Another computer in Settings. Remove this phone on your Mac to revoke access.",
                        destinations: [])
        case .chat:
            let status = aiAllowed.map { $0 ? "AI sharing allowed" : "AI permission needed" } ?? checkMac
            return Step(title: "Ask a question", symbol: "bubble.left", status: status,
                        benefit: "Ask \(name) to draft a reply or plan your day. Return to a conversation to follow up.",
                        data: "Your Mac sends your words and any material needed for an answer to your chosen AI provider.",
                        choice: "Type at the lake and tap Send. Review who reads your words before allowing it. To withdraw consent, choose Stop sending under Reads what you write in Settings. Earlier messages stay where they went.",
                        destinations: active ? [.conversations] : [])
        case .cost:
            return Step(title: "Choose AI and track costs", symbol: "chart.bar", status: mac,
                        benefit: "Compare models and see estimated spending before assigning more work.",
                        data: "AI runs on your own provider account. Heron Companion includes no AI credits. Estimates can miss calls with no known price.",
                        choice: "Set the main model, accounts and limits on your Mac. On iPhone, use Models to switch other bots between configured models and Usage to review estimates.",
                        destinations: active ? [.models, .usage] : [])
        case .appearance:
            return Step(title: "Personalize my bot", symbol: "paintbrush", status: connection.rawValue,
                        benefit: "Choose a name, instructions and a character you recognize on both devices.",
                        data: "Your Mac saves these changes. Personality instructions can reach your AI provider with future requests.",
                        choice: "Use Name & personality for the way \(name) answers. Open Look to preview an appearance. Leave the editor without saving to keep the current one.",
                        destinations: active ? [.persona, .look] : [])
        case .phoneData:
            return Step(title: "Choose what my phone shares", symbol: "iphone", status: phoneStatus,
                        benefit: "Let \(name) check your calendar or reminders, find a contact or use your approximate location. You confirm new events and reminders.",
                        data: "Requested details go to your Mac and its AI. Places can send job text when you arrive or leave. After you force quit, reopen the app to resume. Saved coordinates stay on this phone.",
                        choice: "In What Heron can reach, turn on only what you need for this computer. Review blocked permissions in iPhone Settings. Turning off Places removes its saved jobs. Leave all switches off to type details yourself.",
                        destinations: local ? [.reach] : [])
        case .approvals:
            return Step(title: "Ask before taking action", symbol: "hand.raised", status: mac,
                        benefit: "Have \(name) pause before a sensitive step, such as sending mail.",
                        data: "Ask me first rules match the short description of a step. They don’t search the full message or file.",
                        choice: "Add a rule in Ask me first. Remove it under Activity, then Always ask on your Mac. Manage permissions in Mac Settings. To turn off signed approvals, open Phone there.",
                        destinations: active ? [.rules] : [])
        case .voice:
            return Step(title: "Talk instead of typing", symbol: "waveform", status: connection.rawValue,
                        benefit: "Call \(name) hands-free or choose a voice for spoken answers.",
                        data: "Calls use your microphone and speech recognition. Your words go through your Mac to its AI.",
                        choice: "Tap \(name) at the lake, then Call. Use Mute or End to stop listening. To keep using text, leave microphone access off in iPhone Settings.",
                        destinations: active ? [.voice] : [])
        case .practice:
            return Step(title: "Rehearse a conversation", symbol: "bubble.left.and.bubble.right",
                        status: connection == .demo ? "Pair a Mac for live practice" : connection.rawValue,
                        benefit: "Use the Practice Room to rehearse an interview, a pitch or a difficult conversation and review feedback.",
                        data: "Live practice uses your Mac’s AI provider and your rehearsal turns. Voice practice also uses the microphone.",
                        choice: "Choose Practice at the lake. Use text to leave the microphone off. End the session when you’re done.",
                        destinations: connection == .connected ? [.practice] : [])
        case .schedules:
            let status = jobsReadOnly == true ? "View only" : jobsPaused.map { $0 ? "Paused at last check" : "Check individual jobs" } ?? checkMac
            return Step(title: "Schedule recurring work", symbol: "clock", status: status,
                        benefit: "Ask \(name) for a morning briefing or another job that repeats.",
                        data: "Each run uses the saved instructions and can use your provider account even while you’re away.",
                        choice: jobsReadOnly == true
                            ? "View Your jobs in the Catch book. Create, pause or resume schedules on your Mac."
                            : "Check Your jobs in the Catch book. Use Pause or Go on when offered. If the phone is view only, change the schedule on your Mac.",
                        destinations: active && (jobsPaused != nil || connection == .demo) ? [.jobs] : [])
        case .quiet:
            return Step(title: "Limit interruptions", symbol: "moon", status: quietStatus,
                        benefit: "Quiet hours silence routine news and prevent calls. Urgent news and questions waiting for approval can still sound.",
                        data: "The schedule uses your Mac’s time zone. It applies to alerts, so scheduled jobs can still run.",
                        choice: quietHours?.readOnly == true
                            ? QuietHours.viewOnlyMessage
                            : "In Quiet hours, set the start and end times or switch it off. Only a paired phone with permission can change the schedule here.",
                        destinations: active ? [.quiet] : [])
        case .team:
            return Step(title: "Give bots a shared job", symbol: "person.3", status: connection.rawValue,
                        benefit: "Bring bots together to divide a task and check each other’s work.",
                        data: "The bots share a conversation. Each model can use your AI account.",
                        choice: "Use Add someone at the lake, then Bring bots together when available. Choose two to four bots. Tap Stop during a team job, or message just \(name) to work alone.",
                        destinations: [])
        case .memory:
            let status = autoMemory.map { $0 ? "On at last check" : "Off at last check" } ?? checkMac
            return Step(title: "Remember my preferences", symbol: "brain", status: status,
                        benefit: "Let \(name) carry useful details into future conversations.",
                        data: "Automatic memory uses conversation details. Turning it off leaves existing memories in place.",
                        choice: "Switch Remember automatically on or off in General. Review proposals in Memory & Evolution. Approve, reject or roll back changes on your Mac.",
                        destinations: active ? [.general, .memory] : [])
        case .teaching:
            return Step(title: "Teach a repeatable task", symbol: "graduationcap", status: mac,
                        benefit: "Show \(name) how you like a task done so you can reuse the steps.",
                        data: "Use a safe example. A demonstration can include information shown on your Mac.",
                        choice: "On your Mac, open Show Heron or choose “Show \(name) a task” in the menu bar. Stop when you’re finished and review the proposed skill there before approving it.",
                        destinations: [])
        case .accounts:
            return Step(title: "Plan around mail and meetings", symbol: "calendar", status: mac,
                        benefit: "Ask about your day or catch up on mail previews and calendar changes.",
                        data: "Connected mail and event details needed for a request can go to your AI provider.",
                        choice: "On your Mac, open Settings, then Connections. Connect only the accounts you need and disconnect them there to stop access. Your iPhone Calendar switch is separate.",
                        destinations: [])
        case .apps:
            return Step(title: "Use apps and services", symbol: "puzzlepiece.extension", status: mac,
                        benefit: "Look up customer records, cloud files and developer guides when you need them.",
                        data: "Connected services see what you send them. Even a public documentation lookup can send your question outside this Mac.",
                        choice: "On your Mac, go to Settings, Connections, then Browse apps. Keep automatic lookups off to review each request. Disconnect in Plugins.",
                        destinations: [])
        case .search:
            return Step(title: "Find a file on my Mac", symbol: "doc.text.magnifyingglass", status: mac,
                        benefit: "Find work in folders you choose. Your Mac can also search local files, synced mail, calendars and allowed AI sessions.",
                        data: "The read-only index stays on your Mac. Chat can send passages to your model. Your iPhone gets no extra access to browse files.",
                        choice: "On your Mac, open Settings, then Connections. Manage Your files or switch Search across this Mac and connected accounts on or off. This Mac saves a separate system profile.",
                        destinations: [])
        case .sessions:
            let location = active ? "Import past AI sessions on iPhone or AI sessions on your Mac" : "AI sessions on your Mac"
            return Step(title: "Continue an earlier AI session", symbol: "rectangle.stack", status: checkMac,
                        benefit: "Pick up work from another AI tool without retyping the background.",
                        data: "Import and Continue send session text to the provider taking over. It may be a different company. Excerpts can become unconfirmed memories.",
                        choice: "In \(location), turn Find my sessions from other AI tools on or off. Leave it off to choose what to paste yourself.",
                        destinations: active ? [.sessions] : [])
        case .review:
            return Step(title: "Review a result", symbol: "ladybug", status: connection.rawValue,
                        benefit: "Inspect the steps your Mac recorded. Compare runs to see why two answers differed.",
                        data: "The Agent debugger shows saved traces and evaluations. Replay reads existing steps without repeating the actions.",
                        choice: "Open a run in Agent debugger to inspect it. Keep private details out of any screenshots you share.",
                        destinations: active ? [.debugger] : [])
        case .suggestions:
            return Step(title: "Catch follow-ups and bills", symbol: "checklist", status: mac,
                        benefit: "Review suggested tasks so a reply or bill doesn’t slip past you.",
                        data: "Suggestions use connected information such as mail. Check the source and due date before approving a task.",
                        choice: "On your Mac, open Follow-ups or Bills to start or stop each check. In Settings › Connections, choose Bring me tasks to approve. If you see Legacy work, turn it off to stop tasks from starting automatically. Choose a source to switch to suggestions that require approval.",
                        destinations: [])
        }
    }
}
