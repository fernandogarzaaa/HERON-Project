import AppIntents
import Foundation

/// "Ask Heron" for Siri and the Shortcuts app. It talks to the Heron that is already running
/// on this Mac. The request is the owner's, and anything that needs approval waits on the Mac.
struct AskHeronIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Heron"
    static var description = IntentDescription("Ask Heron to do something on this Mac.")

    @Parameter(title: "Request")
    var request: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = try await ShortcutClient.ask(request)
        return .result(dialog: IntentDialog(stringLiteral: reply))
    }
}

struct HeronShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskHeronIntent(),
            phrases: ["Ask \(.applicationName) \(\.$request)"],
            shortTitle: "Ask Heron",
            systemImageName: "bird"
        )
    }
}

enum ShortcutClient {
    /// `~/.heron/endpoint.json`, written by the running core. Owner-only.
    static func ask(_ request: String) async throws -> String {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Say what you want Heron to do." }
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".heron", isDirectory: true)
            .appendingPathComponent("endpoint.json")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let port = json["port"] as? Int,
              let token = json["token"] as? String,
              !token.isEmpty
        else {
            return "Heron isn't running. Open it once, then ask again."
        }
        var urlRequest = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/ask")!)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue(token, forHTTPHeaderField: "x-heron-token")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: ["message": trimmed])
        urlRequest.timeoutInterval = 120
        let (body, response): (Data, URLResponse)
        do {
            (body, response) = try await URLSession.shared.data(for: urlRequest)
        } catch {
            return "Heron isn't running. Open it once, then ask again."
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let reply = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["reply"] as? String
        else {
            return "Heron couldn't answer that."
        }
        return reply
    }
}
