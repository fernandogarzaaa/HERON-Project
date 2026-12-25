import Foundation

struct VMOverview: Decodable {
    var home: String
    var workspace: String
}

struct VMPending: Decodable {
    var pending: [VMHostRequest]
}

/// Tells the daemon this app is the hypervisor, and runs the ops it queues.
@MainActor
public final class VMHost {
    public static let shared = VMHost()
    public let linux = LinuxVMBackend()
    public let macosDesktop = MacOSDesktopVMBackend()
    private var task: Task<Void, Never>?

    public func coreChanged(_ endpoint: CoreEndpoint) {
        task?.cancel()
        let client = VMDaemonClient(endpoint: endpoint)
        task = Task { [linux, macosDesktop] in
            if let overview = try? await client.overview() {
                let home = URL(fileURLWithPath: overview.home)
                let workspace = URL(fileURLWithPath: overview.workspace)
                linux.setLocations(home: home, workspace: workspace)
                macosDesktop.setLocations(home: home, workspace: workspace)
            }
            while !Task.isCancelled {
                // The core answers as soon as there is work, or after a while with nothing.
                var rest: UInt64 = 1_000_000_000
                if let pending = try? await client.pending() {
                    rest = 100_000_000
                    for request in pending.pending {
                        if !request.home.isEmpty {
                            let home = URL(fileURLWithPath: request.home)
                            let workspace = URL(fileURLWithPath: request.workspace)
                            linux.setLocations(home: home, workspace: workspace)
                            macosDesktop.setLocations(home: home, workspace: workspace)
                        }
                        let backend: any HeronVMBackend = request.kind == VMBackendKind.macOSDesktop.rawValue ? macosDesktop : linux
                        let result = await backend.perform(request)
                        do { try await client.finish(result) } catch { rest = 1_000_000_000 }
                    }
                }
                try? await Task.sleep(nanoseconds: rest)
            }
        }
    }

    public func coreStopped() {
        task?.cancel()
        task = nil
    }
}

final class VMDaemonClient: Sendable {
    private let endpoint: CoreEndpoint
    private let session: URLSession
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(endpoint: CoreEndpoint) {
        self.endpoint = endpoint
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration)
        encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
    }

    func overview() async throws -> VMOverview {
        try decode(await send("GET", "/vm"))
    }

    /// Waits up to 20 seconds for a request, which is less than this session's own limit.
    func pending() async throws -> VMPending {
        try decode(await send("GET", "/vm/pending?wait=20"))
    }

    func finish(_ result: VMHostResult) async throws {
        _ = try await send("POST", "/vm/result", body: try encoder.encode(result))
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        try decoder.decode(T.self, from: data)
    }

    private func send(_ method: String, _ path: String, body: Data? = nil) async throws -> Data {
        guard let url = URL(string: "http://127.0.0.1:\(endpoint.port)/api\(path)") else {
            throw VMError.unavailable("the VM route is not a URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(endpoint.token, forHTTPHeaderField: "x-heron-token")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw VMError.unavailable("the core refused a VM request")
        }
        return data
    }
}
