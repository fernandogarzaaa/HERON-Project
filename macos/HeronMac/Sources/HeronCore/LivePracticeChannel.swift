import Foundation

public enum LivePracticeRequest: Sendable {
    case offer
    case begin(ticket: String)
    case audio(ticket: String, sequence: Int, pcm: Data)
    case stop(ticket: String)

    public static let model = "gpt-live-1.2"
    public static let seconds = 30
    public static let reserveMicros = 30_000
    public static let rateMicros = 50_000

    var body: [String: Any] {
        switch self {
        case .offer: ["action": "offer"]
        case .begin(let ticket):
            ["action": "begin", "ticket": ticket, "consent": true, "model": Self.model,
             "seconds": Self.seconds, "reserve_micros": Self.reserveMicros]
        case .audio(let ticket, let sequence, let pcm):
            ["action": "audio", "ticket": ticket, "seq": sequence, "pcm": pcm.base64EncodedString()]
        case .stop(let ticket): ["action": "stop", "ticket": ticket]
        }
    }

    var timeout: TimeInterval {
        switch self {
        case .offer: 5
        case .begin: 13
        case .audio: 1.2
        case .stop: 7
        }
    }
}

public struct LivePracticeReply: Decodable, Sendable {
    public enum Status: String, Decodable, Sendable {
        case offered, ready, audio, ended
    }

    public let status: Status
    public let ticket: String?
    public let model: String?
    public let seconds: Int?
    public let reserveMicros: Int?
    public let rateMicros: Int?
    public let leftMs: Int?
    public let audioMs: Int?
    public let micros: Int?
    public let pcm: Data?
    public let message: String?

    public var validOffer: String? {
        guard status == .offered, let ticket, ticket.utf8.count == 64,
              ticket.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              model == LivePracticeRequest.model, seconds == LivePracticeRequest.seconds,
              reserveMicros == LivePracticeRequest.reserveMicros,
              rateMicros == LivePracticeRequest.rateMicros else { return nil }
        return ticket
    }
}

private final class RehearsalDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public final class LivePracticeChannel: Sendable {
    private let url: URL
    private let token: String
    private let session: URLSession

    init(endpoint: CoreEndpoint) throws {
        guard (1...65535).contains(endpoint.port), !endpoint.token.isEmpty,
              let address = URL(string: "http://127.0.0.1:\(endpoint.port)/api/practice/live/audio")
        else { throw CoreError.failed("The voice link is unavailable.") }
        self.url = address
        self.token = endpoint.token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [:]
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForResource = 14
        self.session = URLSession(configuration: configuration, delegate: RehearsalDelegate(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func send(_ action: LivePracticeRequest) async throws -> LivePracticeReply {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: action.timeout)
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: "x-heron-token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = try JSONSerialization.data(withJSONObject: action.body)
        let (data, response) = try await session.data(for: request)
        guard data.count <= 70_000, response.url == url, let http = response as? HTTPURLResponse else {
            throw CoreError.failed("The live rehearsal returned an invalid reply.")
        }
        guard http.statusCode == 200 else {
            struct Failure: Decodable { let error: String }
            let reason = try? JSONDecoder().decode(Failure.self, from: data)
            throw CoreError.failed(reason?.error ?? "Live rehearsal is unavailable.")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(LivePracticeReply.self, from: data)
    }
}

extension CoreClient {
    public func livePracticeChannel() async throws -> LivePracticeChannel {
        try LivePracticeChannel(endpoint: endpoint)
    }
}
