#if os(iOS)
import HeronAvatar
import SwiftUI

/// The chat of a few bots, over the lake where they stand together: who has the word, what they still do, and whom the
/// next message is for.
struct TeamPanel: View {
    let model: PhoneModel
    let team: TeamChat
    /// The name of the bot the next message is for. Nil is everyone.
    let called: String?
    let call: (String?) -> Void
    let read: () -> Void

    private var needs: [Need] { model.needs.filter { $0.sessionId == team.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHead(team.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Working together", now)
            ForEach(needs) { NeedCard(model: model, need: $0) }
            PanelRow(spacing: 8) {
                Chip(text: "Everyone", isOn: called == nil) { call(nil) }
                ForEach(team.members, id: \.name) { one in Chip(text: one.name, isOn: called == one.name) { call(one.name) } }
            }
            .accessibilityElement(children: .contain).accessibilityLabel("Who your message is for")
            if !team.tasks.isEmpty {
                VStack(alignment: .leading, spacing: 10) { ForEach(team.tasks) { TaskRow(task: $0) } }
            }
            HStack(spacing: 10) {
                Button("Read along", action: read).buttonStyle(WideButton(quiet: true))
                if team.busy { Button("Stop") { Task { await model.stop(team.id) } }.buttonStyle(WideButton(quiet: true)).disabled(model.status != .awake) }
            }
        }
    }

    private var now: String {
        if model.status != .awake { return "Your computer doesn't answer now." }
        if let need = needs.first { return "\(model.who(need)) needs your answer." }
        if let who = team.speaker?.name {
            guard let live = model.live[team.id] else { return "\(who) has the word." }
            return live.doing.map { "\(who): \($0)" } ?? (live.text.isEmpty ? "\(who) is thinking." : "\(who) is writing.")
        }
        return switch team.status {
        case .working: "They are getting started."
        case .waiting: "They wait for you. Write your answer below."
        case .done: "They are done. Write if you want something changed."
        case .stopped: "They have stopped. Write to set them to work again."
        }
    }
}

private struct TaskRow: View {
    let task: TeamChat.Task

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: mark.symbol).foregroundStyle(mark.color).font(.body.weight(.semibold)).frame(width: 20).fixedPlace()
            Text(task.title).strikethrough(task.state == "dropped").foregroundStyle(task.state == "open" || task.state == "review" ? Look.ink : Look.ink2)
            Spacer(minLength: 0)
            Text(task.owner).font(.subheadline).foregroundStyle(Look.ink2).lines(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mark.words): \(task.title), \(task.owner)")
    }

    private var mark: (symbol: String, color: Color, words: String) {
        switch task.state {
        case "done": ("checkmark.circle.fill", Look.ok, "Done")
        case "review": ("eye.circle", Look.accent, "Being checked")
        case "dropped": ("minus.circle", Look.ink2, "Dropped")
        default: ("circle", Look.ink2, "To do")
        }
    }
}

/// Pick two to four bots and say what they should do. Whoever is picked comes to the lake at once.
struct GatherPanel: View {
    let model: PhoneModel
    /// Who is picked, by id, in the order they came.
    let picked: [String]
    let pick: ([String]) -> Void
    /// Shows the chat with this id.
    let show: (String) -> Void
    @State private var job = ""
    @State private var starts = false
    @State private var life = PanelLife()
    @FocusState private var writes: Bool

    static let sizes = 2...4

    private var words: String { job.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isReady: Bool { !starts && !words.isEmpty && Self.sizes.contains(picked.count) && model.status == .awake }

    private var whom: String {
        switch picked.count {
        case 0: "Pick two to four bots"
        case 1: "Pick one more beside \(model.name(of: picked[0]))"
        default: picked.map { model.name(of: $0) }.formatted(.list(type: .and))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHead("Bring bots together", writes ? nil : "Pick two to four. They share the work and check each other.")
            // The keyboard leaves room for little more than the words.
            if writes {
                Button { writes = false } label: { Label(whom, systemImage: "person.3").lineLimit(1).frame(minHeight: 44).contentShape(.rect) }
                    .accessibilityHint("Closes the keyboard, so you can pick bots.")
            } else {
                PanelRow {
                    ForEach(model.friends) { bot in
                        let isOn = picked.contains(bot.id)
                        Tile(name: bot.name, isOn: isOn, isOff: !isOn && picked.count >= Self.sizes.upperBound) {
                            Buzz.tap()
                            pick(isOn ? picked.filter { $0 != bot.id } : picked + [bot.id])
                        } picture: { AvatarStill(look: model.look(of: bot.id), framing: .portrait, pixels: 240) }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("What should they do?", text: $job, axis: .vertical).lineLimit(1...4).focused($writes)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Look.raised, in: .rect(cornerRadius: 22))
                Button(action: start) {
                    Group { if starts { ProgressView() } else { Image(systemName: "arrow.up").font(.body.weight(.bold)) } }.frame(width: 48, height: 48).fixedPlace()
                        .foregroundStyle(isReady ? Look.onAccent : Look.ink2).background(isReady ? Look.accent : Look.raised, in: .circle)
                }
                .disabled(!isReady).accessibilityLabel("Start")
            }
            if !writes {
                Text("They ask you before anything risky. Each one works with its own model.").font(.footnote).foregroundStyle(Look.ink2)
                if let teams = model.teams, !teams.isEmpty {
                    Text("Earlier").font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(teams.prefix(4)) { team in
                        Button { show(team.id) } label: {
                            HStack(spacing: 12) {
                                HStack(spacing: -12) { ForEach(team.members, id: \.name) { Face(look: $0.look, size: 34) } }
                                VStack(alignment: .leading) {
                                    Text(team.title ?? team.names).fontWeight(.semibold).lines(1)
                                    Text(team.names).font(.subheadline).foregroundStyle(Look.ink2).lines(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: 48).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .onDisappear { life.end() }
    }

    private func start() {
        (starts, writes) = (true, false)
        Task {
            // The owner may have gone on to something else meanwhile.
            if let id = await model.startTeam(words, bots: picked), !life.isOver { show(id) }
            starts = false
        }
    }
}
#endif
