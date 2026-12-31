import SwiftUI
import HeronCore

/// Agents › Second opinion: ask several AIs the same question, and the ones asked before.
struct OpinionsSection: View {
    let model: AppModel
    @Environment(\.heronTheme) private var theme

    private var store: OpinionStore { model.opinions }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            SectionLabel("Second opinion")
            Text("Ask several AIs the same question. They answer on their own, read each other's answers and argue, and \(model.agentName) shows you where they still disagree.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let error = store.listError { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger) }
            if !store.list.isEmpty {
                RowGroup {
                    ForEach(Array(store.list.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { RowDivider() }
                        row(item)
                    }
                }
            }
            Button("Ask several AIs…") { Task { await store.ask() } }.buttonStyle(HButtonStyle(.secondary))
        }
        .task { await store.load() }
    }

    private func row(_ item: OpinionSummary) -> some View {
        HStack(spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.question).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).lineLimit(2)
                Text(item.line).font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            Spacer(minLength: Spacing.s2)
            Button("Open") { store.show(item.id) }.buttonStyle(HButtonStyle(.secondary))
        }
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, 10)
    }
}

extension View {
    /// The sheet that asks for a second opinion and shows it.
    func opinionSheet(_ model: AppModel) -> some View {
        sheet(isPresented: Binding(get: { model.opinions.step != nil }, set: { if !$0 { model.opinions.close() } })) {
            OpinionSheet(model: model)
        }
    }
}

struct OpinionSheet: View {
    let model: AppModel
    @Environment(\.heronTheme) private var theme

    private var store: OpinionStore { model.opinions }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Second opinion").font(HeronFont.title2).foregroundStyle(theme.ink)
                Spacer()
                Button("Close") { store.close() }.keyboardShortcut(.cancelAction)
            }
            switch store.step {
            case .asking(let session): OpinionForm(model: model, session: session)
            case .showing(let id): OpinionResult(model: model).task(id: id) { await store.follow(id) }
            case nil: EmptyView()
            }
        }
        .padding(Spacing.s6)
        .frame(minWidth: 560, idealWidth: 680, minHeight: 480, idealHeight: 660, alignment: .topLeading)
    }
}

private struct OpinionForm: View {
    let model: AppModel
    let session: String?
    /// The accounts and agents have been read, so a pick that isn't listed is not one the owner can see.
    @State private var hasCandidates = false
    @Environment(\.heronTheme) private var theme

    private var store: OpinionStore { model.opinions }

    private var originalAnswer: String {
        store.given == .heron ? "\(model.agentName)'s answer" : "the original answer"
    }

    /// Everyone who can be asked. In a conversation, the one that answered takes part already.
    private var candidates: [TeamsStore.Candidate] {
        model.teams.candidates(agents: model.agents.agents, heronModel: model.state?.model ?? "").filter { $0.pick != store.given }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HScroll {
                VStack(alignment: .leading, spacing: Spacing.s3) {
                    note(session == nil ? "Several AIs answer your question on their own. Then they argue, and you see where they disagree."
                                        : "Other AIs answer the same question without seeing \(originalAnswer). Then they all argue, and you see where they disagree.")
                    TextField("What do you want to know?", text: Bindable(store).question, axis: .vertical)
                        .lineLimit(3...8).textFieldStyle(.roundedBorder).accessibilityLabel("Question")
                    SectionLabel(session == nil ? "Who to ask" : "Who else to ask")
                    ForEach(candidates) { candidate in
                        HCheckbox(isOn: Binding(get: { store.picks.contains(candidate.pick) }, set: { on in Task { await store.setPicked(candidate.pick, on) } }),
                                  label: "\(candidate.name) (\(candidate.blocked ?? candidate.note))")
                            .disabled(candidate.blocked != nil)
                    }
                    if candidates.filter({ $0.blocked == nil }).count < store.allowed.lowerBound {
                        note("Add another model account on the Agents page first. An API key or a subscription both work.")
                    }
                    Picker("Arguing", selection: Binding(get: { store.rounds }, set: { count in Task { await store.setRounds(count) } })) {
                        Text("Don't argue, only compare").tag(0)
                        Text("One round").tag(1)
                        Text("Up to two rounds").tag(2)
                    }
                    .fixedSize()
                    note("\(session == nil ? "The question goes" : "The question and \(originalAnswer) go") to every AI you tick. They answer from what they know: they can't search or open your files.")
                    if let plan = store.plan {
                        Text(plan.price).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                    } else if !store.allowed.contains(store.picks.count) {
                        note(session == nil ? "Choose two to four AIs." : "Choose one to three AIs.")
                    }
                    if let problem = store.plan?.forecast.blocked ?? store.error {
                        Text(problem).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(store.isStarting ? "Starting…" : "Ask them") { Task { await store.start() } }
                .buttonStyle(HButtonStyle(.primary))
                .disabled(!store.canStart || !store.picks.allSatisfy { pick in candidates.contains { $0.pick == pick && $0.blocked == nil } })
        }
        .task {
            await model.agents.load()
            await model.teams.load()
            hasCandidates = true
            await store.keepPicks(among: candidates)
        }
        .onChange(of: store.picks) { _, _ in
            if hasCandidates { Task { await store.keepPicks(among: candidates) } }
        }
        .task(id: store.question) {
            // A long question changes the price. Wait until the typing pauses.
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled, !store.picks.isEmpty, store.plan?.question != store.question.trimmingCharacters(in: .whitespacesAndNewlines) { await store.replan() }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }
}

private struct OpinionResult: View {
    let model: AppModel
    /// The AIs whose full answers are open, by name.
    @State private var open: Set<String> = []
    @Environment(\.heronTheme) private var theme

    private var store: OpinionStore { model.opinions }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HScroll {
                VStack(alignment: .leading, spacing: Spacing.s4) {
                    if let opinion = store.opinion { content(opinion) } else if store.error == nil { ProgressView().accessibilityLabel("Opening") }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = store.error { Text(error).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
            if let opinion = store.opinion { actions(opinion) }
        }
    }

    @ViewBuilder private func content(_ opinion: Opinion) -> some View {
        Text(opinion.question).foregroundStyle(theme.ink2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        if !opinion.stage.isOver {
            HStack(spacing: Spacing.s2) {
                ProgressView().controlSize(.small)
                Text(opinion.stage.sentence).foregroundStyle(theme.ink2)
            }
            .accessibilityElement(children: .combine)
        } else if opinion.stage == .stopped {
            Text(opinion.stage.sentence).foregroundStyle(theme.ink2)
        }
        if let error = opinion.error { Text(error).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
        if let comparison = opinion.comparison {
            MarkdownText(markdown: comparison.answer)
            SectionLabel("Where they disagree")
            if comparison.differ.isEmpty {
                Text("On nothing that matters. AIs can still be wrong together, so check what is important.").foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(comparison.differ.enumerated()), id: \.offset) { _, difference in card(difference) }
            if !comparison.agree.isEmpty {
                SectionLabel("Where they agree")
                bullets(comparison.agree)
            }
            if !opinion.changes.isEmpty {
                SectionLabel("Who changed their mind")
                bullets(opinion.changes)
            }
        }
        SectionLabel("What each one said")
        ForEach(Array(opinion.voices.enumerated()), id: \.offset) { _, voice in answers(of: voice, isOver: opinion.stage.isOver) }
        if !opinion.footnote.isEmpty {
            Text(opinion.footnote).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card(_ difference: Opinion.Difference) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(difference.about).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            Grid(alignment: .topLeading, horizontalSpacing: Spacing.s3, verticalSpacing: Spacing.s2) {
                ForEach(Array(difference.sides.enumerated()), id: \.offset) { _, side in
                    GridRow {
                        Text(side.who.joined(separator: ", ")).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                            .frame(width: 130, alignment: .leading)
                        Text(side.says).foregroundStyle(theme.ink).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !difference.settle.isEmpty {
                Text("What would settle it: \(difference.settle)").font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
        .accessibilityElement(children: .combine)
    }

    private func bullets(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Text("•").foregroundStyle(theme.ink3).accessibilityHidden(true)
                    Text(line).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
    }

    private func answers(of voice: Opinion.Voice, isOver: Bool) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { open.contains(voice.name) }, set: { if $0 { open.insert(voice.name) } else { open.remove(voice.name) } })) {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                ForEach(Array(voice.said.enumerated()), id: \.offset) { round, said in
                    if voice.said.count > 1 {
                        Text(round == 0 ? "At first" : voice.said.count > 2 ? "After arguing, round \(round)" : "After arguing").font(HeronFont.callout).foregroundStyle(theme.ink3)
                    }
                    MarkdownText(markdown: said.text)
                }
                if let left = voice.left {
                    Text("Why it stopped: \(left)").font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Spacing.s2)
        } label: {
            Text(label(of: voice, isOver: isOver)).foregroundStyle(theme.ink)
        }
    }

    private func label(of voice: Opinion.Voice, isOver: Bool) -> String {
        let state = voice.left != nil ? "could not go on" : !voice.said.isEmpty ? nil : isOver ? "no answer" : "thinking"
        return [voice.name, voice.model.isEmpty ? nil : voice.model, state].compactMap { $0 }.joined(separator: " · ")
    }

    private func actions(_ opinion: Opinion) -> some View {
        HStack(spacing: Spacing.s2) {
            if opinion.comparison != nil {
                Button("Discuss in chat") { Task { if let chat = await store.toChat() { await model.openTeam(chat) } } }
                    .buttonStyle(HButtonStyle(.primary))
            }
            if opinion.stage.isOver {
                Button("Delete") { Task { await store.remove() } }.buttonStyle(HButtonStyle(.secondary))
            } else {
                Button("Stop") { Task { await store.stop() } }.buttonStyle(HButtonStyle(.secondary))
            }
        }
        .disabled(store.isWorking)
    }
}
