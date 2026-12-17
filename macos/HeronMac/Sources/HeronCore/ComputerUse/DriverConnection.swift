import Foundation

/// The driver's own link to the core (heron-computer-use.md §1, "How the core knows the app is
/// connected"): its own `GET /api/events?driver=<id>` subscription, then `POST /ready`, and
/// `GET /pending` after every reconnect. It does not use `CoreEvent`/`Wire`/`CoreClient`.
public final class DriverConnection: @unchecked Sendable {
    /// Sends one request to the core: method, path under `/api`, query, JSON body. Returns status and body.
    public typealias Send = @Sendable (_ method: String, _ path: String, _ query: [URLQueryItem], _ body: Data?) async throws -> (Int, Data)
    /// Opens the driver's event subscription and returns its raw bytes in chunks.
    public typealias Open = @Sendable (_ query: [URLQueryItem]) async throws -> AsyncThrowingStream<Data, Error>

    public let driverID: String
    private let send: Send
    private let open: Open
    private let retryDelay: Duration

    public init(driverID: String = UUID().uuidString, retryDelay: Duration = .seconds(1), send: @escaping Send, open: @escaping Open) {
        self.driverID = driverID
        self.send = send
        self.open = open
        self.retryDelay = retryDelay
    }

    /// The live connection over loopback HTTP, with the core's token.
    public static func live(endpoint: CoreEndpoint, session: URLSession = .shared) -> DriverConnection {
        let base = "http://127.0.0.1:\(endpoint.port)/api"
        let token = endpoint.token
        let request: @Sendable (String, String, [URLQueryItem], Data?) -> URLRequest = { method, path, query, body in
            var c = URLComponents(string: base + path)!
            if !query.isEmpty { c.queryItems = query }
            var r = URLRequest(url: c.url!)
            r.httpMethod = method
            r.setValue(token, forHTTPHeaderField: "x-heron-token")
            if let body {
                r.httpBody = body
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            return r
        }
        return DriverConnection(send: { method, path, query, body in
            let (data, response) = try await session.data(for: request(method, path, query, body))
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }, open: { query in
            var r = request("GET", "/events", query, nil)
            r.timeoutInterval = 24 * 3600
            let (bytes, _) = try await session.bytes(for: r)
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        var buffer = Data()
                        for try await byte in bytes {
                            buffer.append(byte)
                            if byte == 0x0A {
                                continuation.yield(buffer)
                                buffer.removeAll(keepingCapacity: true)
                            }
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        })
    }

    // MARK: Routes

    @discardableResult
    public func ready() async -> Bool {
        let body = try? JSONSerialization.data(withJSONObject: ["driver": driverID])
        return (try? await send("POST", "/computer/ready", [], body))?.0 == 204
    }

    public func post(_ answer: DriverAnswer) async {
        _ = try? await send("POST", "/computer/result", [], ComputerWire.body(answer))
    }

    /// Tells the core the owner stopped driving. The app's permit is already gone by then.
    public func end(permit: String) async {
        let body = try? JSONSerialization.data(withJSONObject: ["permit": permit, "reason": "owner_stopped"])
        _ = try? await send("POST", "/computer/end", [], body)
    }

    /// Requests the core still waits on, as events.
    public func pending() async -> [DriverEvent] {
        guard let reply = try? await send("GET", "/computer/pending", [], nil), reply.0 == 200,
              let list = (try? JSONSerialization.jsonObject(with: reply.1)) as? [Any] else { return [] }
        return list.compactMap { item in
            guard let d = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return ComputerWire.event(d)
        }
    }

    /// Whether the core has computer use switched on.
    public func coreEnabled() async -> Bool {
        guard let reply = try? await send("GET", "/computer/status", [], nil), reply.0 == 200,
              let obj = (try? JSONSerialization.jsonObject(with: reply.1)) as? [String: Any] else { return false }
        return obj["registered"] as? Bool ?? false
    }

    // MARK: Events

    /// Driver events until cancelled. After every (re)connect it posts `/ready` and replays
    /// `/pending`, so a request made while the stream was down is not lost.
    public func events() -> AsyncStream<DriverEvent> {
        AsyncStream { continuation in
            let task = Task { [self] in
                var seen = Set<String>()
                while !Task.isCancelled {
                    do {
                        let bytes = try await open([URLQueryItem(name: "driver", value: driverID)])
                        await ready()
                        for event in await pending() {
                            if case .request(let r) = event, seen.insert(r.id).inserted { continuation.yield(event) }
                        }
                        var parser = SSEParser()
                        for try await chunk in bytes {
                            for message in parser.feed(chunk) {
                                guard let event = ComputerWire.event(Data(message.data.utf8)) else { continue }
                                if case .request(let r) = event, !seen.insert(r.id).inserted { continue }
                                continuation.yield(event)
                            }
                        }
                    } catch is CancellationError {
                        break
                    } catch {}
                    if Task.isCancelled { break }
                    try? await Task.sleep(for: retryDelay)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
