import Foundation
import CryptoKit
import Security

/// How the phone reaches the Mac. The token is the one Heron printed at startup.
/// It is sent only as a header, and it is never written into this repository.
///
/// `fingerprint` is the certificate fingerprint Heron prints when it answers beyond the Mac. With
/// one, the phone talks HTTPS and accepts only that certificate (see `PinnedTrust`). Without one,
/// nothing is sent, unless the owner says with `allowPlainHTTP` that the network encrypts by itself:
/// a forgotten fingerprint must not send the token where others can read it.
public struct MacLink: Equatable, Sendable {
    public var host: String
    public var port: Int
    public var token: String
    public var fingerprint: String
    public var allowPlainHTTP: Bool

    public init(host: String, port: Int, token: String, fingerprint: String = "", allowPlainHTTP: Bool = false) {
        self.host = host
        self.port = port
        self.token = token
        self.fingerprint = fingerprint
        self.allowPlainHTTP = allowPlainHTTP
    }

    /// The pinned SHA-256 as 64 uppercase hex digits, `.unpinned` when none was entered, or `.invalid`
    /// when what was entered isn't a SHA-256 fingerprint (then nothing is sent).
    public enum Pin: Equatable, Sendable { case unpinned, sha256(String), invalid }

    public var pin: Pin {
        let digits = fingerprint.uppercased().filter { !":- \n\t".contains($0) }
        if digits.isEmpty { return .unpinned }
        guard digits.count == 64, digits.allSatisfy({ $0.isHexDigit }) else { return .invalid }
        return .sha256(String(digits))
    }

    public func call(path: String, method: String, json: String?) -> URLRequest? {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !token.isEmpty, (1...65535).contains(port) else { return nil }
        guard !host.contains("://"), !host.contains("/"), !host.contains("@"), !host.contains(" ") else { return nil }
        guard !path.contains("?"), !path.contains("#"), !path.contains(" ") else { return nil }
        guard pin != .invalid, pin != .unpinned || allowPlainHTTP else { return nil }
        var parts = URLComponents()
        parts.scheme = pin == .unpinned ? "http" : "https"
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

/// Accepts the Mac's certificate only when its SHA-256 matches the pinned fingerprint. No
/// certificate authority is consulted: Heron's certificate is self-signed, and the pin is what the
/// owner typed from the Mac's own screen.
public final class PinnedTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    public let sha256: String

    public init(sha256: String) { self.sha256 = sha256 }

    /// Whether a certificate (DER bytes) is the pinned one.
    public static func matches(certificateDER: Data, pin: String) -> Bool {
        let digest = SHA256.hash(data: certificateDER).map { String(format: "%02X", $0) }.joined()
        return !pin.isEmpty && digest == pin.uppercased()
    }

    /// The async form of the challenge callback, so its signature doesn't depend on the SDK's
    /// `@Sendable` annotations on the completion-handler form.
    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first,
              Self.matches(certificateDER: SecCertificateCopyData(leaf) as Data, pin: sha256) else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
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
