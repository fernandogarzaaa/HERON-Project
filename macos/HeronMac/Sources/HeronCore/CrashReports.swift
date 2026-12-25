import Foundation

/// Reports of Heron's own crashes, kept on this Mac: the routes under `/api/crash-reports`. `send` sends the one report the person was shown; no other sends anything.
public enum CrashReportRequest: Sendable, Equatable {
    case list
    case set(enabled: Bool)
    case delete(id: String)
    /// To the inbox that Heron's makers read.
    case send(id: String)
    case deleteAll
    /// How the core before this one ended. The core records it only while reports are on.
    case coreEnded(CoreProcess.BadExit)

    var wire: (method: String, path: String, body: [String: Any]?) {
        switch self {
        case .list: return ("GET", "/crash-reports", nil)
        case .set(let enabled): return ("POST", "/crash-reports", ["enabled": enabled])
        case .delete(let id): return ("DELETE", Self.path(id), nil)
        case .send(let id): return ("POST", Self.path(id) + "/send", nil)
        case .deleteAll: return ("DELETE", "/crash-reports", nil)
        case .coreEnded(let exit): return ("POST", "/crash-reports/exit", ["kind": exit.kind.rawValue, "number": exit.number])
        }
    }

    private static func path(_ id: String) -> String {
        "/crash-reports/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
    }
}

public struct CrashReport: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    /// What and when, in one line.
    public var title: String
    /// The whole report, exactly as it is on disk.
    public var text: String
}

public struct CrashReportList: Sendable, Equatable, Decodable {
    public var enabled: Bool
    /// Whether there is an inbox to send one to.
    public var canSend: Bool
    /// Newest first.
    public var reports: [CrashReport]

    enum CodingKeys: String, CodingKey { case enabled, canSend = "can_send", reports }
}

public extension CoreClientProtocol {
    func crashReportList() async throws -> CrashReportList {
        try CoreWire.decode(CrashReportList.self, try await crashReports(.list))
    }
    func setCrashReports(_ enabled: Bool) async throws -> CrashReportList {
        try CoreWire.decode(CrashReportList.self, try await crashReports(.set(enabled: enabled)))
    }
    func deleteCrashReport(id: String) async throws { _ = try await crashReports(.delete(id: id)) }
    func sendCrashReport(id: String) async throws { _ = try await crashReports(.send(id: id)) }
    func deleteAllCrashReports() async throws { _ = try await crashReports(.deleteAll) }
}
