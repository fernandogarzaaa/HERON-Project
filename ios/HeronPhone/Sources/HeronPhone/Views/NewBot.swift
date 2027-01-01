/// A bot and its model are saved separately. After creation, a retry only changes that bot's model.
@MainActor
final class BotAddition {
    private let model: PhoneModel
    private let origin: (any HeronLink)?
    let draft: BotDraft
    let pick: ModelPick
    private(set) var createdID: String?
    private var saving = false
    private var finished = false
    var canRetry: Bool {
        guard let origin else { return false }
        return createdID != nil && !finished && model.isCurrent(origin)
    }

    init(model: PhoneModel, draft: BotDraft, pick: ModelPick) {
        self.model = model
        self.origin = model.line
        self.draft = draft
        self.pick = pick
    }

    func save() async -> String? {
        guard !saving, !finished, let origin, model.isCurrent(origin) else { return nil }
        saving = true
        defer { saving = false }
        if createdID == nil { createdID = await model.add(draft) }
        guard let id = createdID, model.isCurrent(origin) else { return nil }
        if pick != ModelPick(), await !model.switchModel(of: id, to: pick) { return nil }
        guard model.isCurrent(origin) else { return nil }
        finished = true
        return id
    }
}

#if os(iOS)
import HeronAvatar
import SwiftUI

/// Add someone to the team: say who is needed or start from a ready-made helper, change what isn't right, and add it.
struct NewBot: View {
    let model: PhoneModel
    let hired: (String) -> Void
    @State private var saving = false
    @State private var retry: BotAddition?
    @State private var visible = false
    @State private var draft: BotDraft?
    @State private var note: String?
    @State private var starters: [Starter] = []
    @State private var chosen: Starter?
    @State private var nameEdited = false
    @State private var menu: ModelMenu?
    @State private var loadingModels = true
    @State private var pick = ModelPick()
    @State private var isChoosing = false
    @State private var loadingStarters = false

    /// A name and a face for each ready-made helper an older computer still sends. One this app doesn't know gets a face by chance.
    private static let faces: [String: (name: String, look: AgentLook)] = {
        func look(_ body: String, _ color: String, _ outfit: String, _ edit: (inout AgentLook) -> Void) -> AgentLook {
            var look = AgentLook()
            (look.body, look.color, look.outfit, look.wear) = (body, color, outfit, "none")
            edit(&look)
            return look
        }
        return [
            "planner": ("Juniper", look("owl", "#8a5f43", "reed") { ($0.glasses, $0.wear) = ("round", "bowtie") }),
            "builder": ("Bolt", look("dragon", "lagoon", "clay") { ($0.mark, $0.wear) = ("bolt", "scarf") }),
            "reviewer": ("Sage", look("rabbit", "cream", "slate") { ($0.glasses, $0.wear) = ("monocle", "tie") }),
            "researcher": ("Scout", look("dog", "cream", "lagoon") { $0.wear = "backpack" }),
            "writer": ("Quill", look("cat", "night", "rose") { ($0.wear, $0.mark) = ("scarf", "heart") }),
        ]
    }()

    private func look(of starter: Starter) -> AgentLook {
        starter.look ?? Self.faces[starter.id]?.look ?? AgentLook()
    }

    private func begin(_ starter: Starter) {
        let fallback = Self.faces[starter.id]?.name ?? starter.title
        let name = model.starterName(current: draft?.name ?? "", userEdited: nameEdited, defaultName: starter.defaultName, fallback: fallback)
        chosen = starter
        nameEdited = false
        note = nil
        draft = BotDraft(name: name, title: starter.title, personality: starter.personality, expertise: starter.expertise, look: look(of: starter), starter: starter.id)
    }

    private func loadStarters() async {
        guard !loadingStarters else { return }
        loadingStarters = true
        defer { loadingStarters = false }
        starters = await model.starters(quietly: true)
    }

    private func make(_ words: String) async -> String? {
        let previous = draft
        guard var made = await model.drawUp(words, from: previous), draft == previous, !saving else { return nil }
        made.draft.starter = previous?.starter
        (draft, note) = (made.draft, made.note)
        return ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let retry {
                PanelHead("\(retry.draft.name) joined the team", "Your computer couldn't confirm the model. Try again or change it later in the bot's panel.")
                if let words = menu?.words(retry.pick) { Text(words).fontWeight(.semibold) }
                Button(saving ? "Saving model" : "Retry model") { save(retry) }
                    .buttonStyle(WideButton()).disabled(model.status != .awake)
            } else if let draft { card(draft) } else {
                PanelHead("Who do you need?", "Say it in your own words, or start from one of these.")
                DescribeBox(hint: "A pirate cat for my bills", label: "Make this teammate", make: make)
                if loadingStarters {
                    HStack(spacing: 8) { ProgressView(); Text("Loading starter templates") }.foregroundStyle(Look.ink2)
                } else if let startersProblem = model.startersProblem {
                    Text(startersProblem).font(.subheadline).foregroundStyle(Look.danger)
                    Button("Try again") { Task { await loadStarters() } }
                } else if starters.isEmpty {
                    Text("No starter templates came from your computer.").font(.subheadline).foregroundStyle(Look.ink2)
                    Button("Try again") { Task { await loadStarters() } }
                } else {
                    PanelRow {
                        ForEach(starters) { one in
                            Tile(name: one.title, isOn: false, size: CGSize(width: 96, height: 112)) { begin(one) } picture: {
                                AvatarStill(look: look(of: one), framing: .full, pixels: 300)
                                    .background(LinearGradient(colors: [Color(hex: 0xF6E8CC), Color(hex: 0xE8D3AE)], startPoint: .top, endPoint: .bottom))
                            }
                        }
                    }
                }
            }
        }
        .disabled(saving)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task { await loadStarters() }
        .task { await loadModels() }
    }

    private func loadModels() async {
        loadingModels = true
        menu = await model.models(quietly: true)
        loadingModels = false
    }

    private func save(_ addition: BotAddition) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            let id = await addition.save()
            guard visible else { return }
            if let id { hired(id) }
            else if addition.canRetry { retry = addition }
        }
    }

    @ViewBuilder
    private func card(_ shown: BotDraft) -> some View {
        let name = shown.name.trimmingCharacters(in: .whitespacesAndNewlines)
        PanelHead("Your new teammate", "Change anything you like.")
        HStack(alignment: .top, spacing: 14) {
            Button { draft?.look = .random() } label: {
                AvatarStill(look: shown.look, framing: .full, pixels: 420).frame(width: 108, height: 126)
                    .background(LinearGradient(colors: [Color(hex: 0xF6E8CC), Color(hex: 0xE8D3AE)], startPoint: .top, endPoint: .bottom), in: .rect(cornerRadius: 22))
                    .overlay(alignment: .bottomTrailing) { Image(systemName: "dice").font(.footnote.weight(.semibold)).padding(8).background(Look.window, in: .circle).padding(5) }
            }
            .buttonStyle(.plain).accessibilityLabel("Another look")
            VStack(alignment: .leading, spacing: 6) {
                TextField("Name", text: Binding {
                    draft?.name ?? ""
                } set: {
                    draft?.name = $0
                    nameEdited = true
                }).font(.system(.title2, design: .serif, weight: .semibold)).submitLabel(.done).autocorrectionDisabled()
                if name.utf8.count > 40 {
                    Text("Shorten this name. Some characters take more space than others.").font(.footnote).foregroundStyle(Look.danger)
                }
                Divider()
                if !shown.title.isEmpty { Text(shown.title).fontWeight(.semibold) }
                Text(shown.personality).font(.subheadline).foregroundStyle(Look.ink2)
            }
        }
        if let chosen { summary(chosen) }
        if let note, !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Look.ink2) }
        DescribeBox(hint: "Make it blue, call it Max", label: "Change this teammate", make: make)
        if let menu, let words = menu.words(pick) {
            Button { withAnimation { isChoosing.toggle() } } label: {
                HStack {
                    Text("Answers with \(words)").fontWeight(.semibold)
                    Spacer(minLength: 0)
                    Image(systemName: isChoosing ? "chevron.up" : "chevron.down").foregroundStyle(Look.ink2)
                }
                .frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint("Choose another model")
            if isChoosing { ModelChoices(model: model, menu: menu, pick: $pick) }
        } else if loadingModels {
            ProgressView("Loading models")
        } else {
            Text("The model list is unavailable. New teammates use \(model.mainName)'s model by default.")
                .font(.subheadline).foregroundStyle(Look.ink2)
            Button("Reload models") { Task { await loadModels() } }
        }
        Text("It asks you before anything risky, like the others. Only your computer can give it more freedom.").font(.footnote).foregroundStyle(Look.ink2)
        SideBySide {
            Button("Start over") {
                (draft, note) = (nil, nil)
                chosen = nil
                nameEdited = false
                pick = ModelPick()
                isChoosing = false
            }.buttonStyle(WideButton(quiet: true))
            Button(saving ? "Adding" : "Add to the team") {
                var bot = shown
                bot.name = name
                save(BotAddition(model: model, draft: bot, pick: pick))
            }
            .buttonStyle(WideButton()).disabled(name.isEmpty || name.utf8.count > 40 || model.status != .awake)
        }
    }

    @ViewBuilder
    private func summary(_ starter: Starter) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !starter.skills.isEmpty {
                Text("Skills: \(starter.skills.joined(separator: ", "))").font(.footnote).foregroundStyle(Look.ink2)
            }
            if let ceiling = starter.safeSuggestedCeiling {
                Text(ceiling == "readonly" ? "Ceiling: read only" : "Ceiling: asks first").font(.footnote).foregroundStyle(Look.ink2)
            }
            if let harness = starter.suggestedHarness, !harness.isEmpty {
                Text("Suggested harness (preview): \(harness)").font(.footnote).foregroundStyle(Look.ink2)
            }
            if let room = starter.roomStyle?.trimmingCharacters(in: .whitespacesAndNewlines), !room.isEmpty {
                Text("Office room: \(room.capitalized)").font(.footnote).foregroundStyle(Look.ink2)
            }
            if !starter.suggestedRules.isEmpty {
                Text("Suggested rules (preview): \(starter.suggestedRules.map(\.line).joined(separator: ", "))").font(.footnote).foregroundStyle(Look.ink2)
            }
            if !starter.suggestedApps.isEmpty {
                Text("Suggested apps — connect later: \(starter.suggestedApps.joined(separator: ", "))").font(.footnote).foregroundStyle(Look.ink2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
