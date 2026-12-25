import Foundation
import Network

/// A door on this phone that leads to the computer through the relay. What goes through is the same pinned HTTPS as
/// on a direct way, so the relay carries it without being able to read it.
///
/// Each connection is one web socket to `wss://RELAY/v1/phone/ROOM`: the relay says "ready", then bytes go both ways
/// as binary messages, and each side says how much it has taken in, so neither runs ahead of the other.
final class RelayTunnel: @unchecked Sendable {
    static let largestPiece = 32 * 1024
    /// Taken in this much, a side says so.
    static let report = 128 * 1024
    /// And never has more than this on its way.
    static let mostUnderway = 1024 * 1024

    private let way: URLRequest
    private let queue = DispatchQueue(label: "app.heron.phone.relay")
    private let session = URLSession(configuration: .ephemeral)
    /// Only touched on `queue`.
    private var listener: NWListener?
    /// Who asked for the port before it was there.
    private var waiting: [CheckedContinuation<Int, Error>] = []
    private var pipes: [ObjectIdentifier: Pipe] = [:]
    private var full: Date?

    convenience init(_ relay: Relay) { self.init(way: Self.request(relay)) }
    init(way: URLRequest) { self.way = way }

    /// A session stays in memory until it is told to end.
    deinit { session.invalidateAndCancel() }

    /// When the relay carries something again, if it said that it is full for today.
    var fullUntil: Date? { queue.sync { full.flatMap { $0 > .now ? $0 : nil } } }

    /// The relay's day begins at midnight UTC. When it is full it says so itself; when Cloudflare has stopped it for
    /// the day, Cloudflare answers 429. The relay's own 429 is over in a minute and says when to try again.
    static func fullUntil(_ answer: HTTPURLResponse?, now: Date = .now) -> Date? {
        guard let answer else { return nil }
        guard answer.value(forHTTPHeaderField: "x-heron-relay") == "full" || (answer.statusCode == 429 && answer.value(forHTTPHeaderField: "retry-after") == nil) else { return nil }
        let day = 86_400.0
        return Date(timeIntervalSince1970: ((now.timeIntervalSince1970 / day).rounded(.down) + 1) * day)
    }

    /// The port on 127.0.0.1 to connect to.
    func open() async throws -> Int {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int, Error>) in
            queue.async { [self] in
                if let listener {
                    if listener.state == .ready, let port = listener.port { done.resume(returning: Int(port.rawValue)) } else { waiting.append(done) }
                    return
                }
                let settings = NWParameters.tcp
                settings.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
                do {
                    let door = try NWListener(using: settings)
                    door.newConnectionHandler = { [weak self] in self?.take($0) }
                    door.stateUpdateHandler = { [weak self] state in
                        guard let self, self.listener === door else { return }
                        switch state {
                        case .ready: self.tell(.success(Int(door.port?.rawValue ?? 0)))
                        case .failed(let why), .waiting(let why):
                            // iOS closes it while the app sleeps. The next request opens a new one.
                            door.cancel()
                            self.listener = nil
                            self.tell(.failure(why))
                        default: break
                        }
                    }
                    listener = door
                    waiting.append(done)
                    door.start(queue: queue)
                } catch { done.resume(throwing: error) }
            }
        }
    }

    /// On `queue`.
    private func tell(_ answer: Result<Int, Error>) {
        for one in waiting { one.resume(with: answer) }
        waiting = []
    }

    func close() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            tell(.failure(CancellationError()))
            for pipe in pipes.values { pipe.end() }
            pipes = [:]
        }
    }

    static func request(_ relay: Relay) -> URLRequest {
        var parts = URLComponents()
        (parts.scheme, parts.host, parts.path) = ("wss", relay.host, "/v1/phone/\(relay.room)")
        var request = URLRequest(url: parts.url ?? URL(string: "wss://invalid.invalid")!)
        request.setValue("Bearer \(relay.key)", forHTTPHeaderField: "authorization")
        request.timeoutInterval = 15
        return request
    }

    private func take(_ local: NWConnection) {
        let socket = session.webSocketTask(with: way)
        socket.maximumMessageSize = 4 * Self.largestPiece
        let pipe = Pipe(local: local, socket: socket, queue: queue)
        pipes[ObjectIdentifier(pipe)] = pipe
        pipe.ended = { [weak self, weak pipe] in if let pipe { self?.pipes[ObjectIdentifier(pipe)] = nil } }
        pipe.answered = { [weak self] in self?.full = Self.fullUntil($0) }
        pipe.start()
    }
}

/// One connection through the relay. Everything happens on the tunnel's queue.
private final class Pipe: @unchecked Sendable {
    private struct Word: Codable { var type: String; var bytes: Int? }

    private let local: NWConnection
    private let socket: URLSessionWebSocketTask
    private let queue: DispatchQueue
    private var flow = RelayFlow()
    private var isReading = false
    private var isOver = false
    private var pulse: DispatchSourceTimer?
    var ended: (() -> Void)?
    /// What the relay answered: nil when it took this phone in, or was not reached.
    var answered: ((HTTPURLResponse?) -> Void)?

    init(local: NWConnection, socket: URLSessionWebSocketTask, queue: DispatchQueue) { (self.local, self.socket, self.queue) = (local, socket, queue) }

    func start() {
        local.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.end()
            default: break
            }
        }
        local.start(queue: queue)
        socket.resume()
        hear()
        // A ping keeps the way open without waking the relay, as a message would.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 30, repeating: 30)
        timer.setEventHandler { [weak self] in self?.socket.sendPing { _ in } }
        timer.resume()
        pulse = timer
    }

    func end() {
        guard !isOver else { return }
        isOver = true
        pulse?.cancel()
        local.cancel()
        socket.cancel(with: .normalClosure, reason: nil)
        ended?()
    }

    /// From the relay to the app.
    private func hear() {
        socket.receive { [weak self] result in
            self?.queue.async {
                guard let self, !self.isOver else { return }
                switch result {
                case .failure:
                    if !self.flow.isReady { self.answered?(self.socket.response as? HTTPURLResponse) }
                    self.end()
                case .success(.data(let data)):
                    self.local.send(content: data, completion: .contentProcessed { [weak self] problem in
                        guard let self, !self.isOver else { return }
                        if problem != nil { return self.end() }
                        // Said only once the app has taken it, so a slow app slows the computer down.
                        if let bytes = self.flow.took(data.count) { self.tell(Word(type: "got", bytes: bytes)) }
                        self.hear()
                    })
                case .success(.string(let text)):
                    if let word = try? JSONDecoder().decode(Word.self, from: Data(text.utf8)) {
                        if word.type == "ready" {
                            self.flow.isReady = true
                            self.answered?(nil)
                        }
                        if word.type == "got", let bytes = word.bytes { self.flow.arrived(bytes) }
                    }
                    self.read()
                    self.hear()
                case .success: self.hear()
                }
            }
        }
    }

    /// From the app to the relay.
    private func read() {
        guard !isOver, !isReading, flow.room > 0 else { return }
        isReading = true
        local.receive(minimumIncompleteLength: 1, maximumLength: min(RelayTunnel.largestPiece, flow.room)) { [weak self] data, _, isLast, problem in
            guard let self, !self.isOver else { return }
            guard let data, !data.isEmpty else {
                self.isReading = false
                if isLast || problem != nil { self.end() }
                return
            }
            self.flow.sent(data.count)
            self.socket.send(.data(data)) { [weak self] failed in
                self?.queue.async {
                    guard let self, !self.isOver else { return }
                    self.isReading = false
                    if failed != nil || isLast { self.end() } else { self.read() }
                }
            }
        }
    }

    private func tell(_ word: Word) {
        guard let data = try? JSONEncoder().encode(word) else { return }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }
}

/// How much is on its way in each direction.
struct RelayFlow: Equatable {
    var isReady = false
    private var underway = 0
    private var untold = 0

    /// How many bytes may be sent now.
    var room: Int { isReady ? max(0, RelayTunnel.mostUnderway - underway) : 0 }

    mutating func sent(_ bytes: Int) { underway += bytes }
    mutating func arrived(_ bytes: Int) { underway = max(0, underway - max(0, bytes)) }

    /// Took bytes in. What to report, when it is time to.
    mutating func took(_ bytes: Int) -> Int? {
        untold += bytes
        guard untold >= RelayTunnel.report else { return nil }
        defer { untold = 0 }
        return untold
    }
}
