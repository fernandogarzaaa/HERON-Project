import QuartzCore
import SwiftUI
import HeronText
import HeronAvatar
import HeronCore
import HeronPlaces
import HeronVisit

/// The Office page: the agents as characters in their room, each one doing what it is really doing. A chosen agent gets a
/// card over the room, to read what it does, answer it, open its chat or change its look.
struct OfficeView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var answering: ApprovalRequest?

    private static let cardWidth: CGFloat = 330

    private var store: OfficeStore { model.office }
    private var room: OfficeRoomStore { model.office.room }
    private var cardWidth: CGFloat { store.picked != nil || room.isEditing ? Self.cardWidth + Spacing.s4 : 0 }

    /// Set while the room is being changed: the furniture then answers to the pointer and the keys.
    private var hands: OfficeHands? {
        guard room.isEditing else { return nil }
        return OfficeHands(picked: room.picked, onPick: { room.pick($0) }, onMove: { id, place, wall in
            room.move(id, x: Double(place.x), z: Double(place.z), y: wall == nil ? nil : Double(place.y), wall: wall)
        }, onKey: { key in
            switch key {
            case .left: room.nudge(-1, 0)
            case .right: room.nudge(1, 0)
            case .up: room.nudge(0, -1)
            case .down: room.nudge(0, 1)
            case .turn: room.turn()
            case .remove: room.remove()
            case .done: room.pick(nil)
            }
        })
    }

    /// The two rooms next door: calls with other people, and rehearsals.
    private var doors: some View {
        HStack(spacing: Spacing.s1) {
            Button { model.go(.calls) } label: { Label("Meeting room", systemImage: Destination.calls.symbol) }
                .help("Send an agent to a Meet, Teams or Zoom call")
            Button { model.go(.practice) } label: { Label("Practice room", systemImage: Destination.practice.symbol) }
                .help("Rehearse an interview, a pitch or a hard talk")
        }
        .buttonStyle(ScenePillStyle())
        .padding(4)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(theme.hairline, lineWidth: 1))
        .fixedSize()
    }

    private var editButton: some View {
        Button { store.edit() } label: { Label("Edit team room", systemImage: "square.and.pencil") }
            .buttonStyle(ScenePillStyle())
            .padding(4)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(theme.hairline, lineWidth: 1))
            .fixedSize()
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let place = store.visibleVisit {
                MacVisitStage(visit: place, wardrobe: store.visit.wardrobe, still: reduceMotion, guests: store.guests, onGuest: { store.pickedID = $0 },
                              feedTick: store.visit.feedTick, treat: store.visit.lastTreat,
                              weather: model.lake.day?.weather,
                              speechLevel: { model.audio.mouth(for: NamedAgent.defaultID, at: CACurrentMediaTime() + 1 / 60)?.open ?? 0 }, // Seen a frame from now.
                              onProp: { model.runOfficeProp($0) })
            } else {
                OfficeSceneView(now: store.shown.hearing(model.agents.voices), picked: store.pickedID, cardWidth: cardWidth, plan: store.plan, hands: hands,
                                weather: model.lake.day?.weather, feedTick: store.visit.feedTick, treat: store.visit.lastTreat?.model, onPick: { store.pickedID = $0 }, onProp: { model.runOfficeProp($0) })
            }
            if !room.isEditing {
                CornerPair(spacing: Spacing.s2) {
                    MacVisitControls(store: store.visit)
                        .frame(maxWidth: 720)
                    if store.pickedID == nil {
                        HStack(spacing: Spacing.s2) {
                            doors
                            if room.plan != nil { editButton }
                        }
                    }
                }
                    .padding(Spacing.s4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                LivingWorldBar(model: model)
                    .padding(Spacing.s4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            if room.isEditing {
                OfficeDecorator(room: room, done: { store.finishEditing() })
                    .frame(width: Self.cardWidth)
                    .padding(Spacing.s4)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 12)))
                if let piece = room.pickedPiece {
                    OfficePieceBar(room: room, piece: piece)
                        .frame(maxWidth: 460)
                        .padding(Spacing.s4)
                        .padding(.trailing, cardWidth)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
            if !room.isEditing, let agent = store.shown.hearing(model.agents.voices).agents.first(where: { $0.id == store.pickedID }) {
                card(agent)
                    .frame(width: Self.cardWidth)
                    .padding(Spacing.s4)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 12)))
            }
            if !room.isEditing, let problem = room.saveFailure {
                HStack(spacing: Spacing.s3) {
                    Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { room.saveNow() }.buttonStyle(HButtonStyle(.secondary))
                }
                .padding(Spacing.s3)
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.raised))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(Spacing.s4)
            }
            if case .failed(let why) = store.loadState {
                Text("\(model.agentName) is not answering, so the office may be behind. \(why)")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .padding(Spacing.s3)
                    .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.raised))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(Spacing.s4)
            }
        }
        .animation(Motion.animation(Motion.spring, reduceMotion: reduceMotion), value: store.pickedID)
        .animation(Motion.animation(Motion.spring, reduceMotion: reduceMotion), value: room.isEditing)
        .onExitCommand(perform: stepBack)
        .task { await store.watch() }
        // A description belongs to the agent it was written for.
        .onChange(of: store.pickedID) { store.looks.undo() }
        .sheet(item: $answering) { request in
            ApprovalSheetView(request: request, avatarStyle: model.preferences.avatarStyle, agentName: store.picked?.name ?? model.agentName,
                              passwords: model.passwords, problem: model.approvals.error) { decision in
                Task {
                    await model.approvals.answer(request, decision)
                    await store.load()
                }
            }
        }
        .onChange(of: answering?.id) { _, asked in if asked != nil { model.approvals.clearError() } }
        // Answered, here or somewhere else, or it moved to the Inbox.
        .onChange(of: model.approvals.live) { _, live in
            if let request = answering, !live.contains(where: { $0.id == request.id }) { answering = nil }
        }
    }

    /// Escape closes one thing at a time: the chosen piece, then the panel, or the agent's card.
    private func stepBack() {
        if room.picked != nil { room.pick(nil) } else if room.isEditing { store.finishEditing() } else { store.pickedID = nil }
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
                if let title = agent.title, !title.isEmpty {
                    Text(title).font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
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
                if agent.saved { character(agent) }
                if agent.saved {
                    LookEditor(store: store.looks, agent: agent.id, name: agent.name, fallback: agent.look) {
                        await store.load()
                    }
                        .id(agent.id)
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

    /// What the agent is known for, and how it chats when it is free. Both are for fun and change nothing it may do.
    private func character(_ agent: OfficeNow.Agent) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Known for")
            Text(OfficeWords.known(agent.rank)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let manner = agent.manner {
                HPicker("Small talk", selection: Binding(get: { manner }, set: { new in Task { await store.setManner(new) } })) {
                    ForEach(OfficeWords.manners, id: \.id) { Text($0.name).tag($0.id) }
                }
                .fixedSize()
                if let failure = store.mannerFailure, failure.agent == agent.id {
                    Text("That was not saved. \(failure.text)").font(HeronFont.callout).foregroundStyle(theme.danger)
                }
            }
        }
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

/// Two things in the top corners. The second one goes below the first when a narrow window or larger text leaves no
/// room beside it, so neither covers the other.
struct CornerPair: Layout {
    var spacing: CGFloat

    static func isBeside(_ first: CGFloat, _ second: CGFloat, spacing: CGFloat, in width: CGFloat) -> Bool {
        first + spacing + second <= width
    }

    private func sizes(_ subviews: Subviews, in width: CGFloat) -> (first: CGSize, second: CGSize, beside: Bool) {
        let second = subviews.count > 1 ? subviews[1].sizeThatFits(.unspecified) : .zero
        let wanted = subviews[0].sizeThatFits(.unspecified).width
        let beside = subviews.count < 2 || Self.isBeside(wanted, second.width, spacing: spacing, in: width)
        let room = beside && subviews.count > 1 ? width - spacing - second.width : width
        return (subviews[0].sizeThatFits(ProposedViewSize(width: room, height: nil)), second, beside)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let width = proposal.width ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width + spacing }
        let (first, second, beside) = sizes(subviews, in: width)
        return CGSize(width: width, height: beside ? max(first.height, second.height) : first.height + spacing + second.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let (first, second, beside) = sizes(subviews, in: bounds.width)
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(first))
        guard subviews.count > 1 else { return }
        subviews[1].place(at: CGPoint(x: bounds.maxX - second.width, y: beside ? bounds.minY : bounds.minY + first.height + spacing),
                          proposal: ProposedViewSize(second))
    }
}
