import Foundation

public struct DebuggerModelAttempt: Codable, Equatable, Sendable {
    public var provider: String
    public var requested: String?
    public var reported: String?
    public var billable: String?
    public var usage: DebuggerUsage?
    public var elapsedMs: UInt64
    public var status: String
    public var estimateMicros: UInt64?

    enum CodingKeys: String, CodingKey {
        case provider, requested, reported, billable, usage, status
        case elapsedMs = "elapsed_ms"
        case estimateMicros = "estimate_micros"
    }

    public var freshTokens: UInt64? {
        guard let usage, usage.promptTokens >= usage.cacheReadTokens else { return nil }
        let uncached = usage.promptTokens - usage.cacheReadTokens
        guard uncached >= usage.cacheCreationTokens else { return nil }
        return uncached - usage.cacheCreationTokens
    }

    public var unpricedTokens: UInt64? {
        guard status == "unpriced", let usage else { return nil }
        let total = usage.promptTokens.addingReportingOverflow(usage.completionTokens)
        return total.overflow ? nil : total.partialValue
    }

    var knownMicros: UInt64? {
        guard status == "priced", billable != nil, freshTokens != nil else { return nil }
        return estimateMicros
    }

    public var costLabel: String {
        if let knownMicros { return ModelBill.amount(Decimal(knownMicros)) }
        switch status {
        case "failed": return "No reply. Charge unknown"
        case "unmetered": return "Outside usage billing"
        case "missing_usage": return "Incomplete token count"
        default: return "Price unknown"
        }
    }
}

public struct ModelBill: Sendable {
    public let attempts: [DebuggerModelAttempt]

    public init(_ run: DebuggerRunTrace) {
        attempts = run.modelAttempts ?? []
    }

    public var partial: Bool {
        attempts.contains { $0.status != "unmetered" && $0.knownMicros == nil }
    }

    public var estimate: String {
        guard !attempts.isEmpty else { return "No attempt details" }
        let costs = attempts.compactMap(\.knownMicros)
        if costs.isEmpty { return partial ? "Cost unknown" : "Outside usage billing" }
        let total = costs.reduce(Decimal.zero) { $0 + Decimal($1) }
        if partial && total == 0 { return "Cost unknown" }
        return Self.amount(total) + (partial ? " (partial)" : "")
    }

    fileprivate static func amount(_ micros: Decimal) -> String {
        let format = Decimal.FormatStyle.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(2...6))
        return "US$" + (micros / 1_000_000).formatted(format)
    }
}

public struct ModelChange: Decodable, Equatable, Sendable {
    public var requested: String
    public var reported: String?
    public var billable: String?
    public var inputPerMillion: Double?
    public var outputPerMillion: Double?
    public var readPerMillion: Double?
    public var ownerPrice: Bool

    public var summary: String {
        if let reported {
            return "You requested \(requested). The provider last reported \(reported)."
        }
        return "Google redirects \(requested) for existing projects. New projects cannot use this name."
    }

    public var quote: String {
        guard let billable, let inputPerMillion, let outputPerMillion else {
            return "Unknown price. Check the model on your Mac before the next capped call."
        }
        func money(_ value: Double) -> String {
            "US$" + value.formatted(.number.precision(.fractionLength(0...6)))
        }
        let cached = readPerMillion.map { ", \(money($0)) cached" } ?? ""
        let source = ownerPrice ? "Your rates" : "Published rates"
        return "\(source) for \(billable) per million tokens. \(money(inputPerMillion)) input, \(money(outputPerMillion)) output\(cached)."
    }
}

#if os(iOS) || os(macOS)
import HeronText
import SwiftUI

public struct ModelChangeNotice: View {
    let change: ModelChange

    public init(_ change: ModelChange) { self.change = change }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Model change", systemImage: "arrow.triangle.branch").font(HeronText.headline)
            Text(verbatim: change.summary)
            Text(verbatim: change.quote).font(HeronText.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

public struct ModelBillView: View {
    let bill: ModelBill

    public init(run: DebuggerRunTrace) { bill = ModelBill(run) }

    public var body: some View {
        if !bill.attempts.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Estimates use local prices at the time of each attempt. Your provider determines the final charge.")
                        .font(HeronText.footnote).foregroundStyle(.secondary)
                    ForEach(bill.attempts.indices, id: \.self) { index in
                        Divider()
                        receipt(bill.attempts[index], number: index + 1)
                    }
                }
                .padding(.vertical, 8)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Model cost", systemImage: "receipt").font(HeronText.headline)
                    Text(verbatim: bill.estimate).monospacedDigit()
                }
            }
        } else {
            Text("This run has no model cost details.").font(HeronText.footnote).foregroundStyle(.secondary)
        }
    }

    private func receipt(_ attempt: DebuggerModelAttempt, number: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: "\(number). \(attempt.provider)").font(HeronText.headline)
            Text(verbatim: "\(attempt.costLabel) · \(attempt.elapsedMs.formatted()) ms").monospacedDigit()
            detail("Requested", attempt.requested)
            detail("Reported", attempt.reported)
            detail("Billed model estimate", attempt.billable)
            if let usage = attempt.usage, attempt.status != "missing_usage" {
                detail("Fresh input", attempt.freshTokens?.formatted())
                detail("Cache writes", usage.cacheCreationTokens.formatted())
                detail("Cache reads", usage.cacheReadTokens.formatted())
                detail("Output", usage.completionTokens.formatted())
                if let count = attempt.unpricedTokens {
                    detail("Unpriced tokens", count.formatted())
                }
            } else {
                Text("Full token counts unavailable").font(HeronText.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    private func detail(_ label: String, _ value: String?) -> some View {
        let heading = Text(verbatim: label).foregroundStyle(.secondary)
        let data = Text(verbatim: value ?? "Unknown").monospacedDigit()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                heading.fixedSize()
                Spacer(minLength: 0)
                data.fixedSize()
            }
            VStack(alignment: .leading, spacing: 1) { heading; data }
        }
        .font(HeronText.callout)
        .accessibilityElement(children: .combine)
    }
}
#endif
