#if os(iOS)
import HeronAvatar
import SwiftUI

/// Add someone to the team: say who is needed or start from a ready-made helper, change what isn't right, and add it.
struct NewBot: View {
    let model: PhoneModel
    let hire: (BotDraft, ModelPick) -> Void
    @State private var draft: BotDraft?
    @State private var starters: [Starter] = []
    @State private var chosen: Starter?
    @State private var nameEdited = false
    @State private var menu: ModelMenu?
    @State private var pick = ModelPick()
    @State private var isChoosing = false
    @State private var loadingStarters = false
    @State private var startersProblem: String?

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
        let preferred = Starter.prefilledName(current: draft?.name ?? "", userEdited: nameEdited && draft != nil, defaultName: starter.defaultName, fallback: fallback)
        var taken = Set(model.workers.map { $0.name.lowercased() })
        taken.insert(model.name(of: "heron").lowercased())
        let name = ([preferred] + (2..<100).map { "\(preferred) \($0)" }).first { !taken.contains($0.lowercased()) } ?? preferred
        chosen = starter
        nameEdited = false
        draft = BotDraft(name: name, title: starter.title, personality: starter.personality, expertise: starter.expertise, look: look(of: starter), starter: starter.id)
    }

    private func loadStarters() async {
        loadingStarters = true
        startersProblem = nil
        let previous = model.problem
        starters = await model.starters()
        loadingStarters = false
        if starters.isEmpty {
            startersProblem = model.problem
            if model.problem != previous { model.problem = previous }
        }
    }

    private func make(_ words: String) async -> String? {
        guard var made = await model.drawUp(words, from: draft) else { return nil }
        made.draft.starter = draft?.starter
        draft = made.draft
        return made.note ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let shown = draft { card(shown) } else {
                PanelHead("Who do you need?", "Say it in your own words, or start from one of these.")
                DescribeBox(hint: "A pirate cat for my bills", label: "Make this teammate", make: make)
                if loadingStarters {
                    HStack(spacing: 8) { ProgressView(); Text("Loading starter templates") }.foregroundStyle(Look.ink2)
                } else if let startersProblem {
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
        .task { await loadStarters() }
        .task { menu = await model.models(quietly: true) }
    }

    @ViewBuilder
    private func card(_ shown: BotDraft) -> some View {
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
                    draft?.name = String($0.prefix(24))
                    nameEdited = true
                }).font(.system(.title2, design: .serif, weight: .semibold)).submitLabel(.done).autocorrectionDisabled()
                Divider()
                if !shown.title.isEmpty { Text(shown.title).fontWeight(.semibold) }
                Text(shown.personality).font(.subheadline).foregroundStyle(Look.ink2)
            }
        }
        if let chosen { summary(chosen) }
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
        }
        Text("It asks you before anything risky, like the others. Only your computer can give it more freedom.").font(.footnote).foregroundStyle(Look.ink2)
        SideBySide {
            Button("Start over") { draft = nil; chosen = nil; nameEdited = false }.buttonStyle(WideButton(quiet: true))
            Button("Add to the team") {
                var bot = shown
                bot.name = shown.name.trimmingCharacters(in: .whitespacesAndNewlines)
                hire(bot, pick)
            }
            .buttonStyle(WideButton()).disabled(shown.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.status != .awake)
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
