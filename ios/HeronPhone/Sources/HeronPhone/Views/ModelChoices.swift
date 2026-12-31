#if os(iOS)
import SwiftUI

/// Pick the model a bot answers with, from what is already set up on the computer.
struct ModelChoices: View {
    let model: PhoneModel
    let menu: ModelMenu
    @Binding var pick: ModelPick
    /// What an account offered when the computer asked it.
    @State private var asked: [String: [String]] = [:]
    @State private var search = ""
    @State private var isAsking = false

    private var chosen: ModelMenu.Choice? { menu.choices.first { $0.id == pick.account } }

    /// Every model but the usual one, which has a choice of its own.
    private func models(_ choice: ModelMenu.Choice) -> [String] {
        let known = choice.models.filter { $0 != choice.model }
        let all = known + (asked[choice.id] ?? []).filter { $0 != choice.model && !known.contains($0) }
        let found = search.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(search) }
        return Array((pick.model.isEmpty || found.contains(pick.model) || !search.isEmpty ? found : [pick.model] + found).prefix(40))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(menu.choices) { row($0) }
            if let chosen {
                if (asked[chosen.id]?.count ?? 0) > 12 {
                    TextField("Find a model", text: $search).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(.horizontal, 14).frame(minHeight: 44).background(Look.raised, in: .capsule)
                }
                PanelRow(spacing: 8) {
                    Chip(text: chosen.model.isEmpty ? "Its usual model" : "Usual: \(chosen.model)", isOn: pick.model.isEmpty) { pick.model = "" }
                    ForEach(models(chosen), id: \.self) { name in Chip(text: name, isOn: pick.model == name) { pick.model = name } }
                }
            }
            if let chosen, chosen.more, chosen.ready {
                Button { Task { await refresh(chosen.id) } } label: {
                    Label(isAsking ? "Getting the models" : "Refresh models", systemImage: "arrow.clockwise").font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(Look.accent).disabled(isAsking)
            }
            if let chosen {
                Label(chosen.company.map { "Its conversations go to \($0), and earlier ones do too when you continue them." } ?? "Its conversations stay on your computer.", systemImage: chosen.company == nil ? "house" : "arrow.up.right")
                    .font(.subheadline.weight(.semibold))
            }
            Text(menu.choices.count > 1 ? "These are set up on your computer. To add one or sign in, use Heron there." : "This is the only model set up on your computer. Add more in Heron there, and they show up here.")
                .font(.footnote).foregroundStyle(Look.ink2)
        }
        .task(id: pick.account) {
            search = ""
            guard let chosen, chosen.more, chosen.ready, asked[chosen.id] == nil else { return }
            await refresh(chosen.id)
        }
    }

    /// Has the computer ask the provider again. The list from before stays when it can't.
    private func refresh(_ account: String) async {
        isAsking = true
        if let found = await model.models(of: account) { asked[account] = found }
        isAsking = false
    }

    private func row(_ choice: ModelMenu.Choice) -> some View {
        let isOn = choice.id == pick.account
        return Button { if !isOn { pick = ModelPick(account: choice.id) } } label: {
            HStack(spacing: 12) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").foregroundStyle(isOn ? Look.accent : Look.ink2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.id.isEmpty ? "Same as \(model.mainName)" : choice.name).fontWeight(.semibold)
                    Text(!choice.ready ? "Finish setting it up on your computer" : choice.id.isEmpty ? choice.name : "On your computer").font(.subheadline).foregroundStyle(Look.ink2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 56).background(Look.raised, in: .rect(cornerRadius: 18)).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(!choice.ready).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// One bot's model, to look at and change.
struct ModelPanel: View {
    let model: PhoneModel
    let agent: String
    let done: () -> Void
    @State private var menu: ModelMenu?
    @State private var pick = ModelPick()
    @State private var isSaving = false
    @State private var loadFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHead("Who answers for \(model.name(of: agent))?", "It keeps its name, its look and its rules.")
            if let menu {
                ModelChoices(model: model, menu: menu, pick: $pick).disabled(isSaving)
                Button(isSaving ? "Changing" : "Use this model") {
                    guard !isSaving, let origin = model.line else { return }
                    isSaving = true
                    Task {
                        defer { isSaving = false }
                        guard model.isCurrent(origin) else { return }
                        if await model.switchModel(of: agent, to: pick) { done() }
                    }
                }
                .buttonStyle(WideButton()).disabled(isSaving || model.status != .awake || pick == menu.pick(of: agent))
            } else if loadFailed {
                Text("Could not load the models on your computer.").foregroundStyle(Look.ink2)
                Button("Try again") { Task { await load() } }
            } else { ProgressView().frame(maxWidth: .infinity, minHeight: 80) }
        }
        .task(id: model.chosen) { await load() }
    }

    private func load() async {
        menu = nil
        loadFailed = false
        guard let found = await model.models(quietly: true) else {
            loadFailed = true
            return
        }
        (menu, pick) = (found, found.pick(of: agent))
    }
}

/// The line in a bot's panel that says which model it answers with. It opens the choice for every bot but Heron.
struct ModelLine: View {
    let model: PhoneModel
    let agent: String
    let open: () -> Void
    @State private var menu: ModelMenu?
    @State private var loadFailed = false

    var body: some View {
        // A stack and not a group: a group with nothing in it never starts its task.
        VStack(alignment: .leading, spacing: 0) {
            if let menu, let words = menu.words(menu.pick(of: agent)) {
                if agent == "heron" { line(words, "Change it in Heron on your computer.") } else {
                    Button(action: open) {
                        HStack {
                            line(words, "On your computer")
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(Look.ink2)
                        }
                        .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain).disabled(model.status != .awake).accessibilityHint("Choose another model")
                }
            } else if loadFailed {
                Button("Reload model details") { Task { await load() } }.disabled(model.status != .awake)
            }
        }
        .task(id: agent) { await load() }
    }

    private func load() async {
        loadFailed = false
        menu = await model.models(quietly: true)
        loadFailed = menu == nil
    }

    private func line(_ words: String, _ more: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Answers with \(words)").fontWeight(.semibold)
            Text(more).font(.subheadline).foregroundStyle(Look.ink2)
        }
    }
}
#endif
