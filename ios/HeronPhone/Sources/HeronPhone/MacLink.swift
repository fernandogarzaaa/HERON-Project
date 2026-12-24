import Foundation

/// How the phone reaches the Mac. The token is the one Heron printed at startup.
/// It is sent only as a header, and it is never written into this repository.
public struct MacLink: Equatable, Sendable {
    public var host: String
    public var port: Int
    public var token: String

    public init(host: String, port: Int, token: String) {
        self.host = host
        self.port = port
        self.token = token
    }

    public func call(path: String, method: String, json: String?) -> URLRequest? {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !token.isEmpty, (1...65535).contains(port) else { return nil }
        guard !host.contains("://"), !host.contains("/"), !host.contains("@"), !host.contains(" ") else { return nil }
        guard !path.contains("?"), !path.contains("#"), !path.contains(" ") else { return nil }
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = host
        parts.port = port
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        parts.path = "/api/" + trimmed
        guard let url = parts.url, url.query == nil else { return nil }
        guard !url.absoluteString.contains(token) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(token, forHTTPHeaderField: "x-heron-token")
        if let json {
            request.httpBody = Data(json.utf8)
            request.setValue("application/json", forHTTPHeaderField: "content-type")
        }
        return request
    }

    public func ask(_ message: String) -> URLRequest? {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return nil }
        return call(path: "ask", method: "POST", json: #"{"message":\#(jsonString(message))}"#)
    }

    public func approvals() -> URLRequest? {
        call(path: "approvals", method: "GET", json: nil)
    }

    /// Allow or dismiss one parked action. Nothing is sent until the owner is present.
    public func answer(id: Int, card: String, allow: Bool, ownerIsPresent: Bool) -> URLRequest? {
        guard ownerIsPresent, id > 0 else { return nil }
        let action = allow ? "approve" : "dismiss"
        return call(path: "approvals/\(id)", method: "POST", json: #"{"action":"\#(action)","card":\#(jsonString(card))}"#)
    }
}

func jsonString(_ text: String) -> String {
    var out = "\""
    for scalar in text.unicodeScalars {
        switch scalar {
        case "\\":
            out += "\\\\"
        case "\"":
            out += "\\\""
        case "\n":
            out += "\\n"
        case "\r":
            out += "\\r"
        default:
            out.unicodeScalars.append(scalar)
        }
    }
    out += "\""
    return out
}

public struct AskReply: Decodable, Equatable {
    public var reply: String
    public var sessionId: String

    enum CodingKeys: String, CodingKey {
        case reply
        case sessionId = "session_id"
    }
}

public struct ParkedAction: Decodable, Equatable, Identifiable {
    public var id: Int
    public var summary: String
    public var tool: String
    public var risk: String
    public var tainted: Bool
    /// The Mac's name for what this card says; a yes sends it back.
    public var card: String
}

public enum PhoneDecode {
    public static func reply(_ data: Data) -> AskReply? {
        try? JSONDecoder().decode(AskReply.self, from: data)
    }

    public static func parked(_ data: Data) -> [ParkedAction]? {
        try? JSONDecoder().decode([ParkedAction].self, from: data)
    }
}
