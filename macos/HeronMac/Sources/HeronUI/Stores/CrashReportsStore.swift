import Foundation
import Observation
import HeronCore

/// Settings › General › Crash reports: the switch, and the reports on this Mac.
@MainActor
@Observable
public final class CrashReportsStore {
    public let client: any CoreClientProtocol
    /// Nil until the core has answered.
    public private(set) var found: CrashReportList?
    public private(set) var error: String?

    public init(client: any CoreClientProtocol) { self.client = client }

    public var isOn: Bool { found?.enabled ?? false }
    public var canSend: Bool { found?.canSend ?? false }
    /// The reports sent since the app started, and the one on its way.
    public private(set) var sent: Set<String> = []
    public private(set) var sending: String?
    public var reports: [CrashReport] { found?.reports ?? [] }

    public static let about = "When Heron crashes, it keeps a small report on this Mac: Heron's version, your macOS version, the kind of Mac, the hour, and where in Heron's code it went wrong. It holds no chats, files or keys. Nothing is sent by itself: you can look at a report, copy it, save it or delete it. Heron keeps the newest 20 for 30 days."

    public func load() async {
        error = nil
        do { found = try await client.crashReportList() } catch { if !calledOff(error) { self.error = describe(error) } }
    }

    public func setOn(_ on: Bool) async {
        error = nil
        do { found = try await client.setCrashReports(on) } catch { self.error = describe(error) }
    }

    public func delete(_ report: CrashReport) async {
        do { try await client.deleteCrashReport(id: report.id) } catch { self.error = describe(error); return }
        await load()
    }

    public func send(_ report: CrashReport) async {
        guard sending == nil else { return }
        sending = report.id
        error = nil
        defer { sending = nil }
        do {
            try await client.sendCrashReport(report)
            sent.insert(report.id)
        } catch { self.error = describe(error) }
    }

    public func deleteAll() async {
        do { try await client.deleteAllCrashReports() } catch { self.error = describe(error); return }
        await load()
    }

    /// Write the report where the person chose.
    public func save(_ report: CrashReport, to file: URL) {
        error = nil
        do { try Data(report.text.utf8).write(to: file, options: .atomic) } catch { self.error = describe(error) }
    }
}
