import AppIntents
import HeronPhone

// Calls that begin outside the app: with the Action button, with Siri, or from the Shortcuts app. The app opens for them, which
// iOS allows only on an unlocked iPhone, and the call then begins on its own screen, as if it had been tapped there.

/// Heron or one of the bots, by name.
struct AgentEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Agent"
    static let defaultQuery = AgentQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ one: PhoneModel.Callable) { (id, name) = (one.id, one.name) }
}

struct AgentQuery: EntityStringQuery {
    @MainActor private var all: [AgentEntity] { Stage.shared.model.callable.map(AgentEntity.init) }

    func entities(for identifiers: [String]) async throws -> [AgentEntity] { await all.filter { identifiers.contains($0.id) } }
    func entities(matching string: String) async throws -> [AgentEntity] { await all.filter { $0.name.localizedCaseInsensitiveContains(string) } }
    func suggestedEntities() async throws -> [AgentEntity] { await all }
}

struct CallHeron: AppIntent {
    static let title: LocalizedStringResource = "Call Heron"
    static let description = IntentDescription("Starts a voice call with Heron.")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        Stage.shared.wanted = "heron"
        return .result()
    }
}

struct CallAgent: AppIntent {
    static let title: LocalizedStringResource = "Call an Agent"
    static let description = IntentDescription("Starts a voice call with Heron or one of your bots.")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static var parameterSummary: some ParameterSummary { Summary("Call \(\.$agent)") }

    @Parameter(title: "Agent", requestValueDialog: "Who do you want to call?")
    var agent: AgentEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        Stage.shared.wanted = agent.id
        return .result()
    }
}

/// What Siri understands without any set-up. Every phrase has to hold the app's name, which may also be said as "Heron"
/// (INAlternativeAppNames in Info.plist).
struct OpenPracticeIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Practice"
    static let description = IntentDescription("Open your pinned rehearsal after unlocking this device. The microphone stays off.")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        Stage.shared.requestPracticeShortcut()
        return .result()
    }
}

struct CallShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CallHeron(), phrases: [
            "Talk to \(.applicationName)",
            "Call \(.applicationName)",
            "Start a call with \(.applicationName)",
        ], shortTitle: "Call Heron", systemImageName: "phone.fill")
        AppShortcut(intent: CallAgent(), phrases: [
            "Talk to \(\.$agent) in \(.applicationName)",
            "Call \(\.$agent) in \(.applicationName)",
            "Start a call with \(\.$agent) in \(.applicationName)",
        ], shortTitle: "Call an Agent", systemImageName: "person.wave.2.fill")
        AppShortcut(intent: PhoneAskHeronIntent(), phrases: [
            "Ask \(.applicationName)",
            "Ask \(.applicationName) something",
        ], shortTitle: "Ask Heron", systemImageName: "bird")
        AppShortcut(intent: PhoneStartFocusIntent(), phrases: [
            "Start a focus session with \(.applicationName)",
            "Focus with \(.applicationName)",
        ], shortTitle: "Start Focus Session", systemImageName: "timer")
        AppShortcut(intent: PhoneMorningBriefingIntent(), phrases: [
            "Morning briefing from \(.applicationName)",
            "Brief me with \(.applicationName)",
        ], shortTitle: "Morning Briefing", systemImageName: "sun.max")
        AppShortcut(intent: OpenPracticeIntent(), phrases: [
            "Open Practice in \(.applicationName)",
        ], shortTitle: "Open Practice", systemImageName: "person.wave.2")
        AppShortcut(intent: PhoneCheckInboxIntent(), phrases: [
            "Check \(.applicationName) inbox",
            "What needs me in \(.applicationName)",
        ], shortTitle: "Check Inbox", systemImageName: "tray")
    }
}
