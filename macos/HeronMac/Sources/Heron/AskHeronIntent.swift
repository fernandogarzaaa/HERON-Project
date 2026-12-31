import AppIntents
import Foundation
import HeronCore
import HeronUI

/// "Ask Heron" for Siri and the Shortcuts app. The system launches this app to run it, and the
/// intent uses the core the app already started. The token stays in memory. It is not written down.
struct AskHeronIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Heron"
    static var description = IntentDescription("Ask Heron to do something on this Mac.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Request", requestValueDialog: "What should Heron do?")
    var request: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = try await ShortcutBridge.ask(request)
        return .result(dialog: IntentDialog(stringLiteral: reply))
    }
}

struct OpenPracticeIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Practice"
    static let description = IntentDescription("Open your pinned rehearsal after unlocking this device. The microphone stays off.")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        ShortcutBridge.openPractice()
        return .result()
    }
}

struct HeronShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskHeronIntent(),
            // A free-text parameter cannot be spoken inside a phrase (App Intents allows only entities and enums
            // there), and the metadata extraction rejects the whole app if one is. Siri asks for the request next.
            phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) to do something"],
            shortTitle: "Ask Heron",
            systemImageName: "bird"
        )
        AppShortcut(
            intent: StartFocusIntent(),
            phrases: ["Start a focus session with \(.applicationName)", "Focus with \(.applicationName)"],
            shortTitle: "Start Focus Session",
            systemImageName: "timer"
        )
        AppShortcut(
            intent: MorningBriefingIntent(),
            phrases: ["Morning briefing from \(.applicationName)", "Brief me with \(.applicationName)"],
            shortTitle: "Morning Briefing",
            systemImageName: "sun.max"
        )
        AppShortcut(
            intent: OpenPracticeIntent(),
            phrases: ["Open Practice in \(.applicationName)"],
            shortTitle: "Open Practice",
            systemImageName: "person.wave.2"
        )
        AppShortcut(
            intent: CheckInboxIntent(),
            phrases: ["Check \(.applicationName) inbox", "What needs me in \(.applicationName)"],
            shortTitle: "Check Inbox",
            systemImageName: "tray"
        )
    }
}

/// The core the running app is talking to. A Shortcut reads it here, never from a file.
enum ShortcutBridge {
    @MainActor static weak var panel: QuickPanel? {
        didSet {
            if panel != nil && wantsPractice { openPractice() }
        }
    }
    @MainActor private static var wantsPractice = false

    @MainActor static func openPractice() {
        guard let model = LivingWorldBridge.model else {
            wantsPractice = true
            return
        }
        wantsPractice = false
        panel?.openWindow?()
        _ = model.requestPracticeShortcut()
    }

    private static let lock = NSLock()
    private static var stored: CoreEndpoint?

    static func remember(_ endpoint: CoreEndpoint) {
        lock.lock(); defer { lock.unlock() }
        stored = endpoint
    }

    private static func current() -> CoreEndpoint? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    static func ask(_ request: String) async throws -> String {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Say what you want Heron to do." }
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let endpoint = current() {
                return await post(endpoint, trimmed)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        return "Heron isn't running. Open it once, then ask again."
    }

    private static func post(_ endpoint: CoreEndpoint, _ message: String) async -> String {
        var urlRequest = URLRequest(url: URL(string: "http://127.0.0.1:\(endpoint.port)/api/ask")!)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue(endpoint.token, forHTTPHeaderField: "x-heron-token")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try? JSONSerialization.data(withJSONObject: ["message": message])
        urlRequest.timeoutInterval = 120
        guard let (body, response) = try? await URLSession.shared.data(for: urlRequest),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let reply = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["reply"] as? String
        else {
            return "Heron couldn't answer that."
        }
        return reply
    }
}
