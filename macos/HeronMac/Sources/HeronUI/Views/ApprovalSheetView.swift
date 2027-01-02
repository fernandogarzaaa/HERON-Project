import SwiftUI
import HeronCore

/// The words on the approval sheet, built from the event. Public so tests check them directly.
public enum ApprovalCopy {
    /// A question built from the action and from where it acts: "Write “plan.md” in your working folder?".
    public static func title(_ r: ApprovalRequest) -> String {
        switch r.tool {
        case "write_file", "edit_file":
            let verb = r.tool == "write_file" ? "Write" : "Change"
            switch r.risk {
            case "write": return "\(verb) \(fileName(r)) in your working folder?"
            case "sensitive-write": return "\(verb) \(fileName(r)), a protected file?"
            default: return "\(verb) \(fileName(r)) outside your working folder?"
            }
        case "shell" where r.risk == "outside": return "Look through a folder outside your working folder?"
        case "shell", "run_command": return r.isHighRisk ? "Run a risky command on this Mac?" : "Run a command on this Mac?"
        case "create_artifact": return "Keep a new artifact?"
        case "update_artifact": return "Change an artifact?"
        case "send_email": return "Send an email?"
        case "draft_email": return "Open an email draft in your mail app?"
        case "browser_sign_in" where PasswordsCopy.signIn(r) != nil: return "Sign in to \(PasswordsCopy.signIn(r)?.site ?? "")?"
        case "read_file", "list_dir", "search_files", "find_files":
            return r.risk == "sensitive" ? "Read something that may hold a secret?" : "Read outside your working folder?"
        case "remember": return "Save this to memory?"
        case "forget": return "Forget this?"
        case "schedule_add": return "Add a schedule?"
        case "schedule_remove": return "Remove a schedule?"
        case "task_add": return "Add a task?"
        case "task_update": return "Change a task?"
        case "web_search", "web_fetch": return "Look something up on the web?"
        case let tool where tool.hasPrefix("mcp__"): return connected(r)
        default:
            let s = r.summary.trimmingCharacters(in: .whitespaces)
            return s.hasSuffix("?") ? s : (s.isEmpty ? "Allow \(r.tool)?" : s + "?")
        }
    }

    /// Pressing a button that buys or pays: the only thing these tools do that the core calls a sensitive write.
    static func pays(tool: String, risk: String) -> Bool {
        risk == "sensitive-write" && ["browser_click", "computer_act"].contains(tool)
    }

    /// The file's own name, which a long path can't push out of sight.
    private static func fileName(_ r: ApprovalRequest) -> String {
        let name = (r.summary.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).lastPathComponent
        return name.isEmpty || name.count > 40 || name.contains(where: \.isNewline) ? "a file" : "“\(name)”"
    }

    /// "Use delete_page in Notion (mcp.notion.com)?", from the two lines the core writes first.
    private static func connected(_ r: ApprovalRequest) -> String {
        let lines = r.detail.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        guard lines.count >= 2, lines[1].hasPrefix("Tool: "), let label = ["App: ", "Server: "].first(where: { lines[0].hasPrefix($0) }) else {
            return "Use \(r.tool)?"
        }
        return "Use \(lines[1].dropFirst(6)) in \(lines[0].dropFirst(label.count))?"
    }

    /// High-risk actions name the action ("Send", "Delete"), never just "Allow".
    public static func primaryTitle(_ r: ApprovalRequest) -> String {
        // A draft is only opened: the owner presses Send in the mail app, never Heron.
        if r.tool == "draft_email" { return "Open draft" }
        if r.tool == "browser_sign_in" { return "Sign in" }
        guard r.isHighRisk else { return "Allow" }
        if pays(tool: r.tool, risk: r.risk) { return "Pay" }
        let t = r.tool.lowercased()
        if t.contains("send") || t.contains("email") || t.contains("post") { return "Send" }
        if t.contains("delete") || t.contains("remove") { return "Delete" }
        if t.contains("pay") || t.contains("purchase") || t.contains("spend") { return "Pay" }
        return "Do it"
    }

    public struct Impact: Equatable, Sendable { public var symbol: String; public var text: String }

    /// What changes, and whether it can be undone.
    public static func impact(_ r: ApprovalRequest) -> [Impact] {
        if r.tool == "draft_email" {
            return [Impact(symbol: "envelope", text: "Opens a draft in your mail app. Heron doesn't send it."),
                    Impact(symbol: "hand.tap", text: "Nothing is sent until you press Send there. Close the draft to throw it away.")]
        }
        if pays(tool: r.tool, risk: r.risk) {
            return [Impact(symbol: "creditcard", text: "Presses a button that buys or pays for something."),
                    Impact(symbol: "exclamationmark.triangle", text: "It can't be undone.")]
        }
        if let asked = PasswordsCopy.signIn(r) {
            return [Impact(symbol: "key", text: "Types your saved login on \(asked.site) and signs in. The AI model doesn't see the password."),
                    Impact(symbol: "1.circle", text: r.canAlways ? "Covers this sign-in only, unless you choose “Always allow”." : "Covers this sign-in only. Heron asks again next time.")]
        }
        if r.tool == "create_artifact" || r.tool == "update_artifact" {
            return [Impact(symbol: "square.on.square", text: "Heron keeps it under Everything made. No file is changed."),
                    Impact(symbol: "arrow.uturn.backward", text: r.tool == "create_artifact" ? "You can delete it afterwards." : "The version from before this run is kept, and you can restore it.")]
        }
        switch r.risk {
        case "write":
            var lines = [Impact(symbol: "doc.text", text: "Changes files in your working folder.")]
            // Only these two keep the earlier version.
            if ["write_file", "edit_file"].contains(r.tool) { lines.append(Impact(symbol: "arrow.uturn.backward", text: "You can undo it afterwards.")) }
            return lines
        case "state":
            return [Impact(symbol: "tray.full", text: stateImpact(r.tool))]
        case "exec":
            return [Impact(symbol: "terminal", text: "Runs a command inside the macOS sandbox."),
                    Impact(symbol: "exclamationmark.triangle", text: "Files it changes can't always be restored.")]
        case "external", "egress":
            return [Impact(symbol: "paperplane", text: "Sends something outside this Mac."),
                    Impact(symbol: "exclamationmark.triangle", text: "It can't be undone.")]
        case "network":
            return [Impact(symbol: "globe", text: "Reads from the internet.")]
        case "outside" where r.tool == "shell":
            return [Impact(symbol: "folder", text: "Only reads. It changes nothing.")]
        case "outside":
            return [Impact(symbol: "folder", text: "Reads a file outside your working folder.")]
        default:
            return [Impact(symbol: "exclamationmark.triangle", text: r.isHighRisk ? "It can't be undone." : "Changes something on this Mac.")]
        }
    }

    /// What changes when Heron writes to its own notes, which no undo covers.
    private static func stateImpact(_ tool: String) -> String {
        switch tool {
        case "schedule_add": return "Heron will do this again on its own, at the times shown, until you remove the schedule."
        case "schedule_remove": return "This schedule stops running."
        case "remember": return "Heron uses this in later conversations until you delete it from its memory."
        case "forget": return "Heron no longer knows this in later conversations."
        default: return "Changes what Heron keeps for you, such as notes, tasks or schedules."
        }
    }

    /// What the core adds below a command (`detail` in src/tools/shell.rs), said again outside the scrolling text.
    static func notes(_ r: ApprovalRequest) -> [Impact] {
        guard r.tool == "shell" else { return [] }
        var lines: [Impact] = []
        if r.detail.contains("\n\nThis keeps running after the reply") {
            lines.append(Impact(symbol: "clock.arrow.circlepath", text: "It keeps running after the reply."))
        }
        if r.detail.contains("\n\nThis runs outside Heron's sandbox.") {
            lines.append(Impact(symbol: "shield.slash", text: "It runs outside Heron's sandbox and can reach everything your account can."))
        }
        if r.detail.contains("\n\nInstalls ") {
            lines.append(Impact(symbol: "shippingbox", text: "It installs software, named at the end of the text above."))
        }
        return lines
    }

    /// The line under an action that is taller than its box.
    static func moreBelow(_ r: ApprovalRequest) -> String {
        let lines = r.detail.split(separator: "\n", omittingEmptySubsequences: false).count
        return lines > 1 ? "There is more below. Scroll to read all \(lines) lines." : "There is more below. Scroll to read all of it."
    }

    /// The core says so when an action is too long to show whole (src/tools/card.rs).
    public static func isIncomplete(_ r: ApprovalRequest) -> Bool { r.detail.contains("NOT ALL OF THIS IS SHOWN: ") }
    public static let incompleteLine = "This is only part of it. It was too long to show whole."

    /// Whether the sheet warns "Can't be undone". A draft can: it is closed without sending. So can a sign-in: by signing out.
    public static func cannotBeUndone(_ r: ApprovalRequest) -> Bool { r.isHighRisk && r.tool != "draft_email" && r.tool != "browser_sign_in" }

    /// The violet line for a conversation that has read outside content.
    public static func taintedLine(_ r: ApprovalRequest) -> String {
        let what = r.outsideSource.map { ": \($0)" } ?? ""
        return "This conversation has read outside content\(what). Check that this is what you asked for."
    }

    /// What "Always allow" covers, in the core's words.
    public static func always(_ r: ApprovalRequest) -> String { r.alwaysText ?? "Heron stops asking before this kind of action." }
    public static let alwaysTakeBack = "You can take this back in Settings › Permissions."
    public static func alwaysOnSite(_ site: String) -> String { "Always allow on \(site)" }
    public static let alwaysOnAnySite = "Always allow on any site"
    /// A serious permission, or a choice of where it holds, is given on a second question.
    public static func asksAgain(_ r: ApprovalRequest) -> Bool { r.alwaysSerious || r.siteChoice != nil }

    public static let untaintedNoScope = "Heron asks about this every time. This permission can't be saved."
}

/// The window-modal sheet for a live approval: what will happen, what it changes, whether outside content
/// is involved, and how long the permission lasts. 520 pt wide.
public struct ApprovalSheetView: View {
    public enum Scope: Hashable, Sendable { case once, session }

    let request: ApprovalRequest
    let avatarStyle: AvatarStyle
    let agentName: String
    /// False where the card is part of a page: Esc then answers nothing.
    let answersKeys: Bool
    /// Names the account of a sign-in.
    let passwords: PasswordsStore?
    let problem: String?
    let onAnswer: (ApprovalDecision) -> Void

    @Environment(\.heronTheme) private var theme
    @State private var scope: Scope = .once
    @State private var showDetails: Bool
    /// "Always allow" was pressed for something serious: the sheet says what that opens, and asks again.
    @State private var confirming: Bool
    /// The question that has been on screen for a moment. Before that a key, meant for the message box, answers nothing.
    @State private var settledStep: Step?
    @State private var detailHeight: CGFloat = 0

    /// The tallest the action text and "Show details" get before they scroll. Short ones get no scroll view.
    static let detailMaxHeight: CGFloat = 160

    /// - Parameter showDetails: whether "Show details" starts open.
    /// - Parameter confirming: whether it starts at the second question of "Always allow".
    /// - Parameter problem: why the last answer did not arrive.
    public init(request: ApprovalRequest, avatarStyle: AvatarStyle = .ripple, agentName: String = "Heron",
                showDetails: Bool = false, confirming: Bool = false, answersKeys: Bool = true, passwords: PasswordsStore? = nil, problem: String? = nil,
                onAnswer: @escaping (ApprovalDecision) -> Void) {
        self.request = request
        self.avatarStyle = avatarStyle
        self.agentName = agentName
        self.answersKeys = answersKeys
        self.passwords = passwords
        self.problem = problem
        self._showDetails = State(initialValue: showDetails)
        self._confirming = State(initialValue: confirming)
        self.onAnswer = onAnswer
    }

    private struct Step: Hashable { var id: ApprovalRequest.ID; var confirming: Bool }
    private var step: Step { Step(id: request.id, confirming: confirming) }
    private var settled: Bool { settledStep == step }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            header
            // The action text and "Show details" share one scroll view that exists only when they are tall.
            // The buttons below stay visible.
            VStack(alignment: .leading, spacing: Spacing.s1) {
                HScroll(maxHeight: Self.detailMaxHeight) {
                    VStack(alignment: .leading, spacing: Spacing.s4) {
                        detail
                        if showDetails { rawDetails }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailHeight = $0 }
                }
                // macOS hides scroll bars until you scroll.
                if detailHeight > Self.detailMaxHeight + 1 {
                    Label(ApprovalCopy.moreBelow(request), systemImage: "arrow.down")
                        .font(HeronFont.callout.weight(.semibold)).foregroundStyle(theme.ink)
                }
            }
            impact
            scopeSection
            if let problem {
                Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(Spacing.s6)
        .frame(width: 520, alignment: .leading)
        .background(theme.surface)
        .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ApprovalCopy.title(request))
        .task(id: request.id) { if PasswordsCopy.signIn(request) != nil { await passwords?.load() } }
        // The Inbox shows one request after another in the same view.
        .onChange(of: request.id) { scope = .once; confirming = false }
        .task(id: step) {
            let shown = step
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { settledStep = shown }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            AvatarView(style: avatarStyle, state: .awaitingApproval, name: agentName, size: 40)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Text(ApprovalCopy.title(request)).font(HeronFont.title2).foregroundStyle(theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    if ApprovalCopy.cannotBeUndone(request) { HTag("Can't be undone", tone: .danger) }
                }
                if let reason = request.reason {
                    Text(reason).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var detail: some View {
        Text(request.detail.isEmpty ? request.summary : request.detail)
            .font(HeronFont.mono).foregroundStyle(theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.s3)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
            .textSelection(.enabled)
    }

    private var impact: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            ForEach(Array((ApprovalCopy.impact(request) + ApprovalCopy.notes(request)).enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Image(systemName: line.symbol).foregroundStyle(theme.ink2).frame(width: 18)
                    Text(line.text).foregroundStyle(theme.ink)
                }
            }
            if let account = passwords?.accountLine(for: request) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Image(systemName: "person.crop.circle").foregroundStyle(theme.ink2).frame(width: 18)
                    Text(account).foregroundStyle(theme.ink)
                }
                .accessibilityElement(children: .combine)
            }
            if ApprovalCopy.isIncomplete(request) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Image(systemName: "scissors").foregroundStyle(theme.danger).frame(width: 18)
                    Text(ApprovalCopy.incompleteLine).foregroundStyle(theme.danger)
                }
            }
            if request.tainted {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Image(systemName: "globe").foregroundStyle(theme.outside).frame(width: 18)
                    Text(ApprovalCopy.taintedLine(request)).foregroundStyle(theme.outside).fixedSize(horizontal: false, vertical: true)
                }
                .padding(Spacing.s3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.outsideSoft))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Outside content. \(ApprovalCopy.taintedLine(request))")
            }
        }
    }

    @ViewBuilder private var scopeSection: some View {
        if request.canSession, !confirming {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("How long")
                HRadioRow(value: Scope.once, selection: $scope, title: "Only this time")
                HRadioRow(value: Scope.session, selection: $scope, title: "For the rest of this conversation")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("How long to allow it")
        }
        if request.canAlways {
            if confirming {
                if let choice = request.siteChoice {
                    AlwaysSiteWarning(choice: choice, anyText: ApprovalCopy.always(request),
                                      onSite: { if settled { onAnswer(.alwaysSite) } },
                                      onAny: { if settled { onAnswer(.always) } })
                } else {
                    AlwaysWarning(text: ApprovalCopy.always(request))
                }
            } else if !ApprovalCopy.asksAgain(request) {
                Text("Always allow: \(ApprovalCopy.always(request)) \(ApprovalCopy.alwaysTakeBack)")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        } else if request.tainted {
            Text(ApprovalCopy.untaintedNoScope).font(HeronFont.callout).foregroundStyle(theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var rawDetails: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text("Tool: \(request.tool)").font(HeronFont.mono).foregroundStyle(theme.ink2)
            if let rule = request.alwaysRule { Text("Rule: \(rule)").font(HeronFont.mono).foregroundStyle(theme.ink2) }
            Text("Risk: \(request.risk)").font(HeronFont.mono).foregroundStyle(theme.ink2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private var footer: some View {
        HStack {
            Button(showDetails ? "Hide details" : "Show details") { withAnimation(Motion.fast) { showDetails.toggle() } }
                .buttonStyle(HButtonStyle(.link))
            Spacer()
            // No button is the default one: Return answers nothing, Esc is "Don't allow" or "Go back".
            // One request can follow another in the same place, so a second click must not answer the next one.
            if confirming {
                Button("Go back") { confirming = false }
                    .buttonStyle(HButtonStyle(.secondary))
                    .keyboardShortcut(settled && answersKeys ? .cancelAction : nil)
                // With a choice of site, the two answers sit with their sentences above.
                if request.siteChoice == nil {
                    Button("Yes, always allow") { if settled { onAnswer(.always) } }
                        .buttonStyle(HButtonStyle(.danger))
                }
            } else {
                Button("Don't allow") { onAnswer(.deny) }
                    .buttonStyle(HButtonStyle(.secondary))
                    .keyboardShortcut(settled && answersKeys ? .cancelAction : nil)
                if request.canAlways {
                    Button(ApprovalCopy.asksAgain(request) ? "Always allow…" : "Always allow") {
                        guard settled else { return }
                        if ApprovalCopy.asksAgain(request) { confirming = true } else { onAnswer(.always) }
                    }
                    .buttonStyle(HButtonStyle(.secondary))
                }
                Button(ApprovalCopy.primaryTitle(request)) { if settled { onAnswer(decision) } }
                    .buttonStyle(HButtonStyle(request.isHighRisk ? .danger : .primary))
            }
        }
    }

    private var decision: ApprovalDecision {
        scope == .session && request.canSession ? .session : .once
    }
}

/// What "Always allow" opens, said before the second press that gives it.
struct AlwaysWarning: View {
    let text: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.danger).frame(width: 18)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text("Always allow this?").font(HeronFont.callout.weight(.semibold)).foregroundStyle(theme.ink)
                Text(text).foregroundStyle(theme.ink)
                Text(ApprovalCopy.alwaysTakeBack).font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Spacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(theme.danger, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// The second question where one website can be chosen: the narrower answer first, then any site,
/// each under the core's sentence for it.
struct AlwaysSiteWarning: View {
    let choice: AlwaysSiteChoice
    let anyText: String
    let onSite: () -> Void
    let onAny: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.danger).frame(width: 18)
            VStack(alignment: .leading, spacing: Spacing.s3) {
                Text("Always allow this?").font(HeronFont.callout.weight(.semibold)).foregroundStyle(theme.ink)
                answer(ApprovalCopy.alwaysOnSite(choice.site), choice.text, onSite)
                Rectangle().fill(theme.hairline).frame(height: 1)
                answer(ApprovalCopy.alwaysOnAnySite, anyText, onAny)
                Text(ApprovalCopy.alwaysTakeBack).font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Spacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(theme.danger, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private func answer(_ title: String, _ text: String, _ action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(text).foregroundStyle(theme.ink)
            // A very long site keeps its start and its end.
            Button(action: action) { Text(verbatim: title).lineLimit(1).truncationMode(.middle) }
                .buttonStyle(HButtonStyle(.danger))
                .accessibilityLabel(title)
                .accessibilityHint(text)
        }
    }
}
