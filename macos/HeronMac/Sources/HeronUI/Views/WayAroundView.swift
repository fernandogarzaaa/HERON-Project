import SwiftUI
import HeronText

/// "Find your way around": where to type, how to talk, and what each everyday page is for. It opens once, after the
/// guide or an update, and from the Help menu whenever it is wanted.
struct WayAroundView: View {
    let agentName: String
    let onStart: () -> Void
    let onClose: () -> Void
    var onTour: (() -> Void)?
    @Environment(\.heronTheme) private var theme

    static func about(_ page: Destination, agentName: String = "Heron") -> String? {
        switch page {
        case .today: "Your day at a glance, and a box to ask for anything"
        case .chat: "One conversation at a time. Older ones are listed in the sidebar"
        case .projects: "Chats, results and work from other AI tools that belong together"
        case .artifacts: "Documents, trackers and pages your bots made for you"
        case .inbox: "What waits for your yes or no, and offers of work"
        case .memory: "What \(agentName) knows about you. Correct it or remove it here"
        case .tasks: "Your to-do list. \(agentName) can add to it"
        case .schedules: "Jobs that run by themselves, like every Monday at 9"
        case .followUps: "Who owes you an answer, and what you promised"
        case .bills: "Subscriptions and bills found in your mail, once you turn it on"
        case .agents: "More bots besides \(agentName), each with a job of its own"
        case .sessions: "Resume earlier work from AI tools you choose"
        case .practice: "Rehearse a conversation with \(agentName) and review your answers"
        case .debugger: "Inspect the steps behind an answer and compare saved runs"
        case .plugins: "Apps such as Notion and GitHub, and ready-made ways of working"
        default: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Find your way around").font(HeronFont.large).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Spacing.s3) {
                way("text.cursor", "Type", "Write in the box on Today or at the bottom of Chat, and press Return. ⌘N starts a new conversation.")
                way("mic", "Talk", "Press Talk beside the box, or \(TalkHotKey.label) from any app. Press it again to stop.")
                way("phone", "Call", "Press Call in Chat, or ⇧⌘C, for a spoken conversation with \(agentName) on screen.")
                way("hand.raised", "Say yes or no", "Review requests from \(agentName) in the Inbox. Your permissions determine which actions need a yes.")
            }
            SectionLabel("In the sidebar")
            HScroll(maxHeight: 300) {
                RowGroup {
                    ForEach(Destination.allCases.filter { Self.about($0) != nil }) { page in
                        if page != .today { RowDivider() }
                        HStack(spacing: Spacing.s3) {
                            Image(systemName: page.symbol).foregroundStyle(theme.accent).frame(width: 22)
                            Text(page.title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).frame(width: HeronText.room(92), alignment: .leading)
                            Text(Self.about(page, agentName: agentName) ?? "").font(HeronFont.callout).foregroundStyle(theme.ink2)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Spacing.s4).padding(.vertical, 7)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            HStack {
                if let onTour {
                    Button(action: onTour) { Label("Feature tour", systemImage: "map") }
                        .buttonStyle(HButtonStyle(.secondary))
                } else {
                    Text("Open this again from Help.").font(HeronFont.callout).foregroundStyle(theme.ink3)
                }
                Spacer()
                Button("Close", action: onClose).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Start a conversation", action: onStart).buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.s6)
        .frame(width: 640)
        .background(theme.window)
    }

    private func way(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            Image(systemName: symbol).font(HeronFont.plain(.title2)).foregroundStyle(theme.accent).frame(width: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(HeronFont.title3).foregroundStyle(theme.ink)
                Text(text).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// On Today: the box to ask Heron something, and Talk beside it. Both go on in Chat.
struct AskBar: View {
    @Bindable var model: AppModel
    @State private var words = ""
    @Environment(\.heronTheme) private var theme

    private var canAsk: Bool { !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: Spacing.s2) {
            TextField("Ask \(model.agentName) anything", text: $words)
                .textFieldStyle(.plain).font(HeronFont.title3).foregroundStyle(theme.ink)
                .onSubmit(ask)
                .accessibilityLabel("Ask \(model.agentName) anything")
            Button("Ask", action: ask).buttonStyle(HButtonStyle(.primary)).disabled(!canAsk)
            Button {
                if !model.voice.microphoneIsOn { model.selection = .chat }
                Task { await model.voice.toggle() }
            } label: { Label(model.voice.microphoneIsOn ? "End" : "Talk", systemImage: "mic") }
                .buttonStyle(HButtonStyle(model.voice.microphoneIsOn ? .danger : .secondary))
                .help("Talk (\(TalkHotKey.label))")
        }
        .padding(.leading, Spacing.s4).padding(.trailing, Spacing.s2).padding(.vertical, Spacing.s2)
        .background(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
    }

    private func ask() {
        guard canAsk else { return }
        let asked = words
        words = ""
        Task { await model.ask(asked) }
    }
}
