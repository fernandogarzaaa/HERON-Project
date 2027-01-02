import SwiftUI
import HeronText
import HeronCore

/// The bots at work in the open team chat: who they are, what each one is doing, and the tasks they share.
struct TeamBar: View {
    let team: TeamInfo
    /// A bot's action waits for the owner.
    let waiting: Bool
    @State private var showsTasks = false
    @Environment(\.heronTheme) private var theme
    @Environment(\.agentFaces) private var faces

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.s2) {
                    ForEach(Array(team.members.enumerated()), id: \.element.id) { index, member in
                        chip(member, state: state(at: index))
                    }
                }
            }
            if !team.tasks.isEmpty {
                Button { showsTasks.toggle() } label: {
                    Label(team.openTasks == 0 ? "All \(team.tasks.count) tasks settled" : "\(team.openTasks) of \(team.tasks.count) tasks to go",
                          systemImage: showsTasks ? "chevron.down" : "chevron.right")
                }
                .buttonStyle(.plain).font(HeronFont.callout).foregroundStyle(theme.ink2)
                if showsTasks { ForEach(team.tasks) { taskLine($0) } }
            }
        }
        .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
        .padding(.vertical, Spacing.s2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The team")
    }

    private enum BotState { case working, waiting, idle, stopped }

    private func state(at index: Int) -> BotState {
        if team.busy && team.turn == index { return waiting ? .waiting : .working }
        return team.status == "stopped" ? .stopped : .idle
    }

    private func chip(_ member: TeamInfo.Member, state: BotState) -> some View {
        HStack(spacing: Spacing.s2) {
            if let look = faces.look(named: member.name) { AgentPortrait(look: look, size: 36) }
            VStack(alignment: .leading, spacing: 2) {
                Text(member.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                Text(member.line).font(HeronFont.callout).foregroundStyle(theme.ink2)
                switch state {
                case .working: Text("Working").font(HeronFont.callout.weight(.semibold)).foregroundStyle(theme.accent)
                case .waiting: Text("Waiting for you").font(HeronFont.callout.weight(.semibold)).foregroundStyle(theme.waiting)
                case .idle: Text("Idle").font(HeronFont.callout).foregroundStyle(theme.ink3)
                case .stopped: Text("Stopped").font(HeronFont.callout).foregroundStyle(theme.ink3)
                }
            }
        }
        .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
            .stroke(state == .waiting ? theme.waitingMark : state == .working ? theme.accent : theme.cardBorder, lineWidth: theme.cardBorderWidth))
        .accessibilityElement(children: .combine)
    }

    private func taskLine(_ item: TeamInfo.Item) -> some View {
        let detail = switch item.state {
        case "review": "\(item.owner), in review"
        case "dropped": "\(item.owner), dropped"
        case "done": "\(item.owner), done"
        default: item.owner
        }
        return Label("\(item.title) (\(detail))", systemImage: item.state == "done" ? "checkmark.circle" : "circle")
            .font(HeronFont.callout)
            .foregroundStyle(item.state == "done" || item.state == "dropped" ? theme.ink3 : theme.ink)
    }
}

/// One field for an API key: Heron checks it, picks a model and says when it works. On Agents and in the guide.
struct KeyConnectForm: View {
    @Bindable var store: TeamsStore
    /// Heron had no model, and uses the account just connected.
    let mainModelChanged: () async -> Void
    /// Off where the page around it already says what the form is for.
    var titled = true
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if titled {
                Text("Connect with an API key").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                Text("Paste a key. Heron checks it, uses the model you choose or picks a good one, and tells you when it works. You pay that company for what Heron uses.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Spacing.s3) {
                HPicker("Provider", selection: $store.keyProvider) {
                    ForEach(store.keyPresets) { Text($0.name).tag($0.id) }
                }
                .fixedSize()
                .accessibilityLabel("Provider")
                if let page = store.keyPresets.first(where: { $0.id == store.keyProvider }).flatMap({ URL(string: $0.keyPage) }) { Link("Get a key", destination: page) }
            }
            SecureField("API key", text: $store.key).textFieldStyle(.roundedBorder).accessibilityLabel("API key to connect")
            ModelMenu(selection: $store.keyModel, store: store.keyMenu, question: store.keyQuestion, emptyTitle: "Let Heron pick a good model", loads: store.keyLoadsModels,
                      hint: "Paste a key to see the models it can use.")
            if let error = store.keyError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if let note = store.keyNote { Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2) }
            Button(store.isConnectingKey ? "Checking the key…" : "Connect") {
                Task { if await store.connectKey() { await mainModelChanged() } }
            }
            .buttonStyle(HButtonStyle(.primary)).disabled(store.key.isEmpty || store.isConnectingKey)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }
}
