import SwiftUI
import HeronText
import HeronCore

/// One look for the state of a step, shared by Runs and Activity, so the same state has the same dot,
/// word and tag tone on both screens. Colour is never the only signal: every state also has a word.
public enum StepState: Equatable, Sendable {
    case running, done, failed, refused, waiting, stopped

    /// A run's `status` from `/api/runs` (src/runs.rs: `running`, `done`, `error`, `cancelled`).
    public static func run(_ status: String) -> StepState {
        switch status {
        case "running": .running
        case "error", "failed": .failed
        case "cancelled": .stopped
        case "waiting": .waiting
        default: .done
        }
    }

    /// An activity row, from its decision.
    public static func audit(_ entry: AuditEntry) -> StepState { entry.isRefused ? .refused : .done }

    public var label: String {
        switch self {
        case .running: "Running"
        case .done: "Done"
        case .failed: "Failed"
        case .refused: "Refused"
        case .waiting: "Waiting for you"
        case .stopped: "Stopped"
        }
    }

    public var tone: HTagTone {
        switch self {
        case .running: .accent
        case .done, .stopped: .neutral
        case .failed, .refused: .danger
        case .waiting: .waiting
        }
    }
}

extension HeronTheme {
    /// The timeline or list dot for a step state.
    func dot(_ state: StepState) -> Color {
        switch state {
        case .running, .done: accent
        case .failed, .refused: danger
        case .waiting: waitingMark
        case .stopped: ink3
        }
    }
}

/// The dot used beside a step in Runs and Activity.
struct StepDot: View {
    let state: StepState
    @Environment(\.heronTheme) private var theme
    var body: some View {
        Circle().fill(theme.dot(state)).frame(width: 8, height: 8).accessibilityHidden(true)
    }
}

/// The violet chip for an item from a conversation that has read outside content (the taint flag on the
/// `approval` event and on parked approvals). Same words and symbol as the chat's step tag.
struct OutsideContentChip: View {
    var body: some View { HTag(ApprovalCardCopy.outsideChip, tone: .outside, symbol: "globe") }
}

/// The words on an approval card outside the sheet (the Inbox's parked detail and list rows): which tool,
/// what it acts on, and why Heron asks. Public so tests check them directly.
public enum ApprovalCardCopy {
    public static let outsideChip = "Outside content"

    /// What the action acts on: the first line of the core's detail (a path, command, recipient or URL),
    /// else the summary.
    public static func target(tool: String, summary: String, detail: String) -> String {
        let first = detail.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return first.isEmpty ? summary : first
    }

    /// One line of why Heron asks, from the effect label and the taint flag.
    public static func why(tool: String = "", risk: String, tainted: Bool) -> String {
        let base: String
        switch risk {
        case "sensitive-write" where ApprovalCopy.pays(tool: tool, risk: risk): base = "Heron asks because this buys or pays for something."
        case "external", "egress": base = "Heron asks because this sends something outside this Mac."
        case "exec": base = "Heron asks because this runs a command."
        case "write": base = "Heron asks because this changes a file."
        case "state": base = "Heron asks because this changes what it keeps for you."
        case "sensitive", "sensitive-write": base = "Heron asks because this touches something sensitive."
        case "network": base = "Heron asks because this reads from the internet."
        case "outside": base = "Heron asks because this reads outside your working folder."
        default: base = "Heron asks before actions like this."
        }
        return tainted ? base + " The conversation had read outside content, so it can't be saved as a permission." : base
    }
}

/// Tool, target and why, as a small block of facts for an approval card.
struct ApprovalCardFacts: View {
    let tool: String
    let summary: String
    let detail: String
    let risk: String
    let tainted: Bool
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            fact("Tool", tool)
            fact("Acts on", ApprovalCardCopy.target(tool: tool, summary: summary, detail: detail))
            Text(ApprovalCardCopy.why(tool: tool, risk: risk, tainted: tainted))
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
            Text(name).font(HeronFont.subLabel).foregroundStyle(theme.ink3).frame(width: HeronText.room(62), alignment: .leading)
            Text(value).font(HeronFont.mono).foregroundStyle(theme.ink).lineLimit(2).textSelection(.enabled)
        }
    }
}
