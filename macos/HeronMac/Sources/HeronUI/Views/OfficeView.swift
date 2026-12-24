import SwiftUI
import HeronCore

/// The Office page: the agents as characters in their room, each one doing what it is really doing. A chosen agent gets a
/// card over the room, to read what it does, answer it, open its chat or change its look.
struct OfficeView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var answering: ApprovalRequest?

    private static let cardWidth: CGFloat = 330

    private var store: OfficeStore { model.office }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            OfficeSceneView(now: store.now.hearing(model.agents.voices), picked: store.pickedID, cardWidth: store.picked == nil ? 0 : Self.cardWidth + Spacing.s4) { store.pickedID = $0 }
            if let agent = store.now.hearing(model.agents.voices).agents.first(where: { $0.id == store.pickedID }) {
                card(agent)
                    .frame(width: Self.cardWidth)
                    .padding(Spacing.s4)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 12)))
            }
            if case .failed(let why) = store.loadState {
                Text("Heron is not answering, so the office may be behind. \(why)")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .padding(Spacing.s3)
                    .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.raised))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(Spacing.s4)
            }
        }
        .animation(Motion.animation(Motion.std, reduceMotion: reduceMotion), value: store.pickedID)
        .onExitCommand { store.pickedID = nil }
        .task { await store.watch() }
        .sheet(item: $answering) { request in
            ApprovalSheetView(request: request, avatarStyle: model.preferences.avatarStyle, agentName: store.picked?.name ?? model.agentName, passwords: model.passwords) { decision in
                answering = nil
                Task {
                    await model.approvals.answer(request, decision)
                    await store.load()
                }
            }
        }
        // Answered somewhere else, or it moved to the Inbox.
        .onChange(of: model.approvals.live) { _, live in
            if let request = answering, !live.contains(where: { $0.id == request.id }) { answering = nil }
        }
    }

    // MARK: The card

    private func card(_ agent: OfficeNow.Agent) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(agent.name).font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { store.pickedID = nil } label: { Image(systemName: "xmark").foregroundStyle(theme.ink2) }
                        .buttonStyle(.plain).help("Close").accessibilityLabel("Close")
                }
                Text(OfficeWords.sentence(agent)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                if agent.state == .waiting { answer(agent) }
                HStack(spacing: Spacing.s2) {
                    if let session = agent.sessionID {
                        Button("Open the chat") { Task { await open(session, team: agent.team || store.now.board?.sessionID == session) } }
                            .buttonStyle(HButtonStyle(.secondary))
                    }
                    if agent.saved {
                        Button("Talk to \(agent.name)") { Task { await talk(to: agent.id) } }
                            .buttonStyle(HButtonStyle(.secondary)).lineLimit(1)
                    }
                }
                if agent.saved {
                    OfficeLookEditor(look: agent.look) { look in Task { await store.wear(look) } }
                    if let error = store.lookError {
                        Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("This is a model on its own, not a saved agent, so its look can't be changed.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Spacing.s4)
        }
        .scrollBounceBehavior(.basedOnSize)
        .fixedSize(horizontal: false, vertical: false)
        .background(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(agent.name)
    }

    /// The request opens in the same sheet as in the chat, with everything it would do shown before the buttons.
    @ViewBuilder private func answer(_ agent: OfficeNow.Agent) -> some View {
        if let request = model.approvals.live.first(where: { $0.sessionID == agent.sessionID }) {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                Text(request.summary).foregroundStyle(theme.ink).lineLimit(3)
                Button("Review and answer") { answering = request }.buttonStyle(HButtonStyle(.primary))
            }
            .padding(Spacing.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.waitingSoft))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.waitingMark, lineWidth: 1))
        } else if let parked = model.approvals.parked.first(where: { $0.sessionID == agent.sessionID }) {
            Button("Answer in the Inbox") { model.review(parked: parked.id) }.buttonStyle(HButtonStyle(.primary))
        }
    }

    private func open(_ session: String, team: Bool) async {
        if team { await model.openTeam(session) } else { await model.openConversation(session) }
    }

    private func talk(to id: String) async {
        model.newConversation()
        if !model.agents.agents.contains(where: { $0.id == id }) { await model.agents.load() }
        if let agent = model.agents.agents.first(where: { $0.id == id }) { model.chat.select(agent) }
    }
}

/// The choices for a look. Each one is worn at once.
struct OfficeLookEditor: View {
    let look: AgentLook
    /// nil goes back to the first look.
    let onChange: (AgentLook?) -> Void
    @Environment(\.heronTheme) private var theme

    private static let names: [String: String] = [
        "none": "None", "s1": "Lightest", "s2": "Light", "s3": "Medium", "s4": "Deep", "s5": "Deepest",
        "party": "Party hat", "tophat": "Top hat",
    ]
    static func name(_ value: String) -> String { names[value] ?? value.prefix(1).uppercased() + value.dropFirst() }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(spacing: Spacing.s2) {
                Button("Surprise me") { onChange(.random()) }.buttonStyle(HButtonStyle(.secondary))
                Button("Back to the first look") { onChange(nil) }.buttonStyle(HButtonStyle(.link))
            }
            words("Character", AgentLook.bodies, \.body)
            if look.body == "person" { colours("Skin", AgentLook.skins, \.skin) { OfficeColor.skin($0) } }
            colours("Colour", AgentLook.colors, \.color) { OfficeColor.named($0) }
            colours("Outfit", AgentLook.colors, \.outfit) { OfficeColor.named($0) }
            words("On the head", AgentLook.hats, \.hat)
            words("Glasses", AgentLook.glassesKinds, \.glasses)
            words("On the desk", AgentLook.desks, \.desk)
        }
    }

    private func pick(_ value: String, _ part: WritableKeyPath<AgentLook, String>) {
        var next = look
        next[keyPath: part] = value
        if next != look { onChange(next) }
    }

    private func words(_ title: String, _ values: [String], _ part: WritableKeyPath<AgentLook, String>) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            SectionLabel(title)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: Spacing.s1)], alignment: .leading, spacing: Spacing.s1) {
                ForEach(values, id: \.self) { value in
                    let on = look[keyPath: part] == value
                    Button { pick(value, part) } label: {
                        Text(Self.name(value)).font(HeronFont.callout).lineLimit(1)
                            .foregroundStyle(on ? theme.onAccent : theme.ink)
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(on ? theme.accent : theme.raised))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }

    private func colours(_ title: String, _ values: [String], _ part: WritableKeyPath<AgentLook, String>, _ paint: @escaping (String) -> OfficeColor) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            SectionLabel(title)
            HStack(spacing: Spacing.s2) {
                ForEach(values, id: \.self) { value in
                    let on = look[keyPath: part] == value
                    Button { pick(value, part) } label: {
                        Circle().fill(Color(nsColor: paint(value).nsColor)).frame(width: 24, height: 24)
                            .overlay(Circle().stroke(theme.ink.opacity(0.2), lineWidth: 1))
                            .padding(3)
                            .overlay(Circle().stroke(on ? theme.accent : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .help(Self.name(value))
                    .accessibilityLabel(Self.name(value))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}
