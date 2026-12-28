#if os(iOS)
import HeronAvatar
import SwiftUI

/// The title of a panel, with a line under it.
struct PanelHead: View {
    let title: String
    let more: String?

    init(_ title: String, _ more: String?) { (self.title, self.more) = (title, more) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Look.panelTitle).accessibilityAddTraits(.isHeader)
            if let more { Text(more).foregroundStyle(Look.ink2) }
        }
        .padding(.trailing, 48)
    }
}

/// A box for the owner's words, and what the model said about them.
struct DescribeBox: View {
    let hint: String
    let label: String
    /// Makes something from the words. Nil when nothing came of it, else what could not be done.
    let make: (String) async -> String?
    @State private var words = ""
    @State private var note = ""
    @State private var isMaking = false
    @FocusState private var writes: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 10) {
                TextField(hint, text: $words, axis: .vertical).lineLimit(1...3).focused($writes)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Look.raised, in: .rect(cornerRadius: 22))
                Button(action: start) {
                    Group { if isMaking { ProgressView() } else { Image(systemName: "wand.and.stars") } }.frame(width: 46, height: 46).background(Look.raised, in: .circle)
                }
                .disabled(isMaking || text.isEmpty).accessibilityLabel(label)
            }
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Look.ink2) }
        }
        // The computer reads no more than this.
        .onChange(of: words) { if words.count > 600 { words = String(words.prefix(600)) } }
    }

    private var text: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func start() {
        (isMaking, note) = (true, "")
        // What is made needs the room that the keyboard takes.
        writes = false
        Task {
            if let said = await make(text) { (words, note) = ("", said) }
            isMaking = false
        }
    }
}

/// A row that scrolls sideways to the edges of the panel.
struct PanelRow<Content: View>: View {
    var spacing = 10.0
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { LazyHStack(alignment: .top, spacing: spacing, content: content).padding(.horizontal, 16).padding(.vertical, 3) }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, -16)
    }
}

/// One of several short choices.
struct Chip: View {
    let text: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text).font(.subheadline.weight(.semibold)).padding(.horizontal, 15).frame(minHeight: 44)
                .foregroundStyle(isOn ? Look.window : Look.ink).background(isOn ? Look.ink : Look.raised, in: .capsule)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct ColorDot: View {
    let color: Color
    let name: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle().fill(color).frame(width: 44, height: 44).overlay { Circle().stroke(Look.hairline) }
                .padding(4).overlay { if isOn { Circle().stroke(Look.accent, lineWidth: 2.5) } }
        }
        .buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A picture to choose, with its name under it.
struct Tile<Picture: View>: View {
    let name: String
    let isOn: Bool
    var isOff = false
    var size = CGSize(width: 80, height: 80)
    let action: () -> Void
    @ViewBuilder let picture: () -> Picture

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                picture().frame(width: size.width, height: size.height).background(Look.raised).clipShape(.rect(cornerRadius: 18))
                    .saturation(isOff ? 0 : 1).opacity(isOff ? 0.35 : 1)
                    .overlay { if isOn { RoundedRectangle(cornerRadius: 18).stroke(Look.accent, lineWidth: 2.5) } }
                Text(name).font(.footnote).foregroundStyle(isOn ? Look.ink : Look.ink2).lineLimit(2).multilineTextAlignment(.center).frame(width: size.width)
            }
        }
        .buttonStyle(.plain).disabled(isOff).accessibilityLabel(name).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Change how someone looks, by tapping or in words. The character itself wears each choice at once, and keeps it only when told to.
struct LookEditor: View {
    let model: PhoneModel
    let agent: String
    let tryOn: (AgentLook) -> Void
    let keep: (AgentLook) -> Void
    @State private var look: AgentLook
    @State private var tab = Part.body

    init(model: PhoneModel, agent: String, tryOn: @escaping (AgentLook) -> Void, keep: @escaping (AgentLook) -> Void) {
        (self.model, self.agent, self.tryOn, self.keep) = (model, agent, tryOn, keep)
        _look = State(initialValue: model.look(of: agent))
    }

    enum Part: String, CaseIterable, Identifiable {
        case body = "Who", color = "Colour", outfit = "Clothes", hat = "Hats", glasses = "Glasses", wear = "Wearing", face = "Face", mark = "Badge", build = "Shape"
        var id: String { rawValue }

        var path: WritableKeyPath<AgentLook, String> {
            switch self {
            case .body: \.body
            case .color: \.color
            case .outfit: \.outfit
            case .hat: \.hat
            case .glasses: \.glasses
            case .wear: \.wear
            case .face: \.face
            case .mark: \.mark
            case .build: \.build
            }
        }

        var choices: [String] {
            switch self {
            case .body: AgentLook.bodies
            // Four more than the named ones. None is close to gold or violet, which mean something in Heron.
            case .color, .outfit: AgentLook.colors + ["#c8473b", "#f2e13c", "#8a5f43", "#f7f5f0"]
            case .hat: AgentLook.hats
            case .glasses: AgentLook.glassesKinds
            case .wear: AgentLook.wears
            case .face: AgentLook.faces
            case .mark: AgentLook.marks
            case .build: AgentLook.builds
            }
        }
    }

    private static let names = ["#c8473b": "Red", "#f2e13c": "Yellow", "#8a5f43": "Brown", "#f7f5f0": "White", "bowtie": "Bow tie", "blush": "Rosy cheeks", "s1": "Lightest skin", "s2": "Light skin", "s3": "Medium skin", "s4": "Dark skin", "s5": "Darkest skin"]
    private static func name(_ choice: String) -> String { names[choice] ?? (choice.hasPrefix("#") ? "Your own colour" : choice.capitalized) }

    private func pick(_ path: WritableKeyPath<AgentLook, String>, _ value: String) {
        var next = look
        next[keyPath: path] = value
        wear(next)
    }

    private func wear(_ next: AgentLook) {
        look = next
        tryOn(next)
    }

    var body: some View {
        let done = model.finished.byAgent[agent] ?? 0, saved = model.look(of: agent)
        VStack(alignment: .leading, spacing: 14) {
            PanelHead(model.name(of: agent), done == 1 ? "1 job finished" : "\(done) jobs finished")
            DescribeBox(hint: "Describe a new look", label: "Make this look") { words in
                let start = look
                guard let made = await model.describe(words, agent: agent, from: start),
                      look == start, model.look(of: agent) == saved else { return nil }
                wear(made.look)
                return made.note ?? ""
            }
            PanelRow(spacing: 8) { ForEach(Part.allCases) { part in Chip(text: part.rawValue, isOn: tab == part) { tab = part } } }
            choices(done)
            SideBySide {
                Button("Put back") { wear(saved) }.buttonStyle(WideButton(quiet: true)).disabled(look == saved)
                Button("Keep it") { keep(look) }.buttonStyle(WideButton()).disabled(look == saved)
            }
        }
        .onChange(of: saved) { _, now in wear(now) }
        .onChange(of: model.visitSelection) { wear(model.look(of: agent)) }
    }

    @ViewBuilder
    private func choices(_ done: Int) -> some View {
        switch tab {
        case .color, .outfit:
            let now = look[keyPath: tab.path], known = tab.choices
            dots(tab.path, known.contains(now) ? known : known + [now]) { OfficeColor.named($0) }
            if tab == .color, look.body == "person" { dots(\.skin, AgentLook.skins) { OfficeColor.skin($0) } }
        case .hat:
            PanelRow {
                tile(\.hat, "none")
                ForEach(Hats.of(agent)) { hat in
                    let earned = done >= hat.jobs
                    Tile(name: earned ? hat.name : "At \(hat.jobs) jobs", isOn: look.hat == hat.id, isOff: !earned) { pick(\.hat, hat.id) } picture: { AvatarStill(look: look.with(hat: hat.id), framing: .portrait, pixels: 240) }
                }
            }
        default:
            PanelRow { ForEach(tab.choices, id: \.self) { tile(tab.path, $0) } }.id(tab)
            if tab == .body, look.body == "person" { PanelRow { ForEach(AgentLook.hairs, id: \.self) { tile(\.hair, $0) } } }
        }
    }

    private func tile(_ path: WritableKeyPath<AgentLook, String>, _ value: String) -> some View {
        var worn = look
        worn[keyPath: path] = value
        let whole = [.wear, .mark, .build].contains(tab)
        return Tile(name: Self.name(value), isOn: look[keyPath: path] == value) { pick(path, value) } picture: { AvatarStill(look: worn, framing: whole ? .full : .portrait, pixels: 240) }
    }

    private func dots(_ path: WritableKeyPath<AgentLook, String>, _ all: [String], _ color: @escaping (String) -> OfficeColor) -> some View {
        PanelRow(spacing: 6) {
            ForEach(all, id: \.self) { one in ColorDot(color: Color(uiColor: color(one).platformColor), name: Self.name(one), isOn: look[keyPath: path] == one) { pick(path, one) } }
        }
    }
}
#endif
