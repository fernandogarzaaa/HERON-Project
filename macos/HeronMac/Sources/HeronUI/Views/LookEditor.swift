import SwiftUI
import AppKit
import HeronAvatar
import HeronCore

/// Changing how one agent looks: in the owner's own words first, and choice by choice below. A described look is only
/// shown until the owner keeps it. A choice is worn at once.
struct LookEditor: View {
    let store: LooksStore
    let agent: String
    /// What the character wears now, a described look that is not kept yet included.
    let look: AgentLook
    /// Saves a look. nil goes back to the first one.
    let onChange: (AgentLook?) -> Void
    @State private var words = ""
    @Environment(\.heronTheme) private var theme

    private static let names: [String: String] = [
        "none": "None", "s1": "Lightest", "s2": "Light", "s3": "Medium", "s4": "Deep", "s5": "Deepest",
        "party": "Party hat", "tophat": "Top hat", "wizard": "Wizard hat", "cowboy": "Cowboy hat", "hardhat": "Hard hat",
        "chef": "Chef's hat", "graduate": "Graduate", "santa": "Santa hat", "shades": "Sunglasses", "eyepatch": "Eye patch",
        "bowtie": "Bow tie", "bolt": "Lightning",
    ]
    static func name(_ value: String) -> String { names[value] ?? value.prefix(1).uppercased() + value.dropFirst() }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            describing
            HStack(spacing: Spacing.s2) {
                Button("Surprise me") { onChange(.random()) }.buttonStyle(HButtonStyle(.secondary))
                Button("Back to the first look") { onChange(nil) }.buttonStyle(HButtonStyle(.link))
            }
            choices("Character", AgentLook.bodies, \.body)
            if look.body == "person" {
                skins
                choices("Hair", AgentLook.hairs, \.hair)
            }
            colours("Colour", \.color)
            colours("Outfit", \.outfit)
            choices("Build", AgentLook.builds, \.build)
            choices("On the head", AgentLook.hats, \.hat)
            choices("Glasses", AgentLook.glassesKinds, \.glasses)
            choices("Face", AgentLook.faces, \.face)
            choices("Wears", AgentLook.wears, \.wear)
            choices("On the chest", AgentLook.marks, \.mark)
            choices("On the desk", AgentLook.desks, \.desk)
        }
    }

    // MARK: In words

    private var preview: LooksStore.Preview? { store.preview?.agent == agent ? store.preview : nil }

    @ViewBuilder private var describing: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Describe it")
            TextField("A red fox with round glasses and a green cape", text: $words, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .onSubmit(ask)
                .accessibilityLabel("Describe the look")
            HStack(spacing: Spacing.s2) {
                Button(preview == nil ? "Make this look" : "Make it again", action: ask)
                    .buttonStyle(HButtonStyle(preview == nil ? .primary : .secondary))
                    .disabled(store.asking != nil || words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if store.asking == agent {
                    ProgressView().controlSize(.small)
                    Text("Making the look…").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            }
            if let preview {
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    Text("This is a try-on. It is not saved yet.").font(HeronFont.callout).foregroundStyle(theme.ink)
                    if !preview.note.isEmpty {
                        Text(preview.note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: Spacing.s2) {
                        Button("Keep it") {
                            onChange(preview.look)
                            words = ""
                        }
                        .buttonStyle(HButtonStyle(.primary))
                        Button("Undo") { store.undo() }.buttonStyle(HButtonStyle(.secondary))
                    }
                }
                .padding(Spacing.s3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.accentSoft))
            }
            if let failure = store.failure(for: agent) {
                Text(failure).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func ask() {
        let asked = words
        Task { await store.describe(asked, for: agent) }
    }

    // MARK: Choice by choice

    private func pick(_ value: String, _ part: WritableKeyPath<AgentLook, String>) {
        var next = look
        next[keyPath: part] = value
        if next != look { onChange(next) }
    }

    private func choices(_ title: String, _ values: [String], _ part: WritableKeyPath<AgentLook, String>) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            SectionLabel(title)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: Spacing.s1)], alignment: .leading, spacing: Spacing.s1) {
                ForEach(values, id: \.self) { value in
                    let on = look[keyPath: part] == value
                    Button { pick(value, part) } label: {
                        Text(Self.name(value)).font(HeronFont.callout).lineLimit(1).minimumScaleFactor(0.85)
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

    private var skins: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            SectionLabel("Skin")
            HStack(spacing: Spacing.s2) {
                ForEach(AgentLook.skins, id: \.self) { swatch($0, \.skin, OfficeColor.skin($0)) }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Skin")
    }

    private func colours(_ title: String, _ part: WritableKeyPath<AgentLook, String>) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack {
                SectionLabel(title)
                Spacer()
                OwnColour(title: title, value: look[keyPath: part]) { pick($0, part) }
            }
            HStack(spacing: 5) {
                ForEach(AgentLook.colors, id: \.self) { swatch($0, part, OfficeColor.named($0)) }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }

    private func swatch(_ value: String, _ part: WritableKeyPath<AgentLook, String>, _ paint: OfficeColor) -> some View {
        let on = look[keyPath: part] == value
        return Button { pick(value, part) } label: {
            Circle().fill(Color(nsColor: paint.platformColor)).frame(width: 22, height: 22)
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

/// Any other colour. The colour panel sends a stream of colours while it is dragged; only the one it rests on is worn.
struct OwnColour: View {
    let title: String
    let value: String
    /// What a named colour looks like.
    var paint: (String) -> OfficeColor = { OfficeColor.named($0) }
    let onPick: (String) -> Void
    @State private var resting: Task<Void, Never>?
    @State private var dragged: Color?

    var body: some View {
        ColorPicker("Another colour", selection: Binding(get: { dragged ?? shown }, set: { choose($0) }), supportsOpacity: false)
            .labelsHidden()
            .help("Another colour")
            .accessibilityLabel("\(title): another colour")
            .onChange(of: value) { dragged = nil }
            .onDisappear { resting?.cancel() }
    }

    private var shown: Color { Color(nsColor: paint(value).platformColor) }

    private func choose(_ color: Color) {
        dragged = color
        resting?.cancel()
        resting = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let hex = Self.hex(color) else { return }
            onPick(hex)
        }
    }

    /// `#rrggbb`, as the core takes it.
    static func hex(_ color: Color) -> String? {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        func part(_ v: CGFloat) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", part(c.redComponent), part(c.greenComponent), part(c.blueComponent))
    }
}

/// Heron's own look in Settings › Appearance: the character beside everything that changes it.
struct HeronLookSection: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronSnapshotMode) private var snapshotMode

    private var store: LooksStore { model.looks }
    private var saved: AgentLook { store.shown.heron }
    private var trying: AgentLook? { store.preview?.agent == NamedAgent.defaultID ? store.preview?.look : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("How \(model.agentName) looks")
            HStack(alignment: .top, spacing: Spacing.s5) {
                figure
                    .frame(width: 210, height: 260)
                    .background(
                        RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                            .fill(LinearGradient(colors: [Color(red: 0.96, green: 0.90, blue: 0.78), Color(red: 0.90, green: 0.82, blue: 0.68)], startPoint: .top, endPoint: .bottom))
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(trying == nil ? "\(model.agentName)'s look" : "The described look, not saved yet")
                LookEditor(store: store, agent: NamedAgent.defaultID, look: trying ?? saved) { look in
                    Task { await store.wear(look, agent: NamedAgent.defaultID) }
                }
            }
        }
        .task { await store.load() }
        .onDisappear { store.undo() }
    }

    @ViewBuilder private var figure: some View {
        if snapshotMode {
            if let picture = AvatarPicture.image(look: trying ?? saved, framing: .full, pixels: 420) {
                Image(decorative: picture, scale: 2)
            }
        } else {
            AvatarFigure(look: trying ?? saved, mood: trying == nil ? .idle : .done, framing: .full)
        }
    }
}
