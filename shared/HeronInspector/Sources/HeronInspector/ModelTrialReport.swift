import Foundation

public struct ModelTrialReport: Decodable, Sendable, Equatable {
    public struct Outcome: Decodable, Sendable, Equatable {
        public enum Status: String, Decodable, Sendable { case passed, failed, untested }
        public let status: Status
        public let detail: String
        public let latencyMs: Int?
        public let costUsd: Double?

        fileprivate var isValid: Bool {
            guard !detail.isEmpty, (costUsd ?? 0) >= 0, (latencyMs ?? 0) >= 0 else { return false }
            return status == .untested || (costUsd != nil && latencyMs != nil)
        }

        enum CodingKeys: String, CodingKey {
            case status, detail
            case latencyMs = "latency_ms"
            case costUsd = "cost_usd"
        }
    }

    public struct Row: Decodable, Sendable, Equatable {
        public let name: String
        public let current: Outcome
        public let candidate: Outcome

        public var change: String {
            if current.status == .untested || candidate.status == .untested { return "Incomplete" }
            if current.status == candidate.status { return "Same result" }
            return candidate.status == .passed ? "Improved" : "Regressed"
        }
    }

    public let current: String
    public let candidate: String
    public let rows: [Row]
    public let remainingSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case current, candidate, rows
        case remainingSeconds = "remaining_seconds"
    }

    public static let cases = ["Tool arguments", "Citation accuracy", "Quiet hours", "Rehearsal tone"]

    public static func decode(_ data: Data) throws -> Self {
        let report = try JSONDecoder().decode(Self.self, from: data)
        guard report.rows.map(\.name) == cases, !report.current.isEmpty, !report.candidate.isEmpty,
              report.rows.allSatisfy({ $0.current.isValid && $0.candidate.isValid }) else { throw CocoaError(.coderReadCorrupt) }
        return report
    }

    func anonymous() -> Self {
        func outcome(_ original: Outcome) -> Outcome {
            let detail = switch original.status {
            case .passed: "Matched the check."
            case .failed: "Missed the check."
            case .untested: "No verified result."
            }
            return Outcome(status: original.status, detail: detail, latencyMs: original.latencyMs, costUsd: original.costUsd)
        }
        let filtered = rows.map { Row(name: $0.name, current: outcome($0.current), candidate: outcome($0.candidate)) }
        return Self(current: "Current", candidate: "Candidate", rows: filtered, remainingSeconds: remainingSeconds)
    }

    public var estimatedTotal: Double? {
        let costs = rows.flatMap { [$0.current.costUsd, $0.candidate.costUsd] }
        guard costs.allSatisfy({ $0 != nil }) else { return nil }
        return costs.compactMap { $0 }.reduce(0, +)
    }

    public static func dollars(_ cost: Double?) -> String {
        guard let cost else { return "Cost unknown" }
        if cost > 0 && cost < 0.000001 { return "< USD 0.000001" }
        return String(format: "USD %.6f", cost)
    }
}

#if os(macOS) || os(iOS)
import HeronText
import SwiftUI

public struct ModelTrialResults: View {
    let report: ModelTrialReport

    public init(report: ModelTrialReport) { self.report = report }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Estimated usage · \(ModelTrialReport.dollars(report.estimatedTotal))").font(HeronText.headline)
            Text("Each column shows one attempt per task. Missing results stay untested. No default was changed.")
                .font(HeronText.callout).foregroundStyle(.secondary)
            HStack(alignment: .top) {
                Text(verbatim: report.current).frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: report.candidate).frame(maxWidth: .infinity, alignment: .leading)
            }.font(HeronText.headline)
            ForEach(report.rows, id: \.name) { row in
                Divider()
                Text("\(row.name) · \(row.change)").bold()
                HStack(alignment: .top) {
                    cell(row.current)
                    cell(row.candidate)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func cell(_ outcome: ModelTrialReport.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(outcome.status.rawValue.capitalized).bold()
            Text(verbatim: outcome.detail)
            Text(ModelTrialReport.dollars(outcome.costUsd))
            Text(outcome.latencyMs.map { "\($0) ms" } ?? "Time unknown")
        }
        .font(HeronText.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
#endif
