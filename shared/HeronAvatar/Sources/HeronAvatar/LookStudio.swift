import Accessibility
import HeronText
import SwiftUI

#if os(iOS)
private enum LookTarget { case description }

private struct DescriptionHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

public extension View {
    func keepLookDescriptionVisible() -> some View {
        ScrollViewReader { scroll in
            self.onPreferenceChange(DescriptionHeight.self) { height in
                if height > 0 { scroll.scrollTo(LookTarget.description, anchor: .center) }
            }
        }
    }
}
#endif

public struct LookStudio: View {
    private let name: String
    private let saved: AgentLook
    private let hats: [CreatorHat]
    private let preview: (AgentLook) -> Void
    private let didSave: @MainActor () -> Void
    private let describe: @MainActor (String, AgentLook) async -> (AgentLook, String)?
    private let save: @MainActor (AgentLook, AgentLook?) async -> CreatorSave
    private let canReset: Bool
    @State private var draft: CreatorDraft
    @State private var part = CreatorPart.body
    @State private var angle = 20.0
    @State private var detail = false
    @State private var words = ""
    @State private var message = ""
    @State private var wide = false
    @FocusState private var typing: Bool
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric private var tile: CGFloat = 107

    public init(name: String, saved: AgentLook, hats: [CreatorHat] = AgentLook.hats.map { CreatorHat($0) },
                canReset: Bool = false, didSave: @escaping @MainActor () -> Void = {},
                preview: @escaping (AgentLook) -> Void = { _ in },
                describe: @escaping @MainActor (String, AgentLook) async -> (AgentLook, String)?,
                save: @escaping @MainActor (AgentLook, AgentLook?) async -> CreatorSave) {
        self.name = name
        self.saved = saved
        self.hats = hats
        self.canReset = canReset
        self.preview = preview
        self.didSave = didSave
        self.describe = describe
        self.save = save
        _draft = State(initialValue: CreatorDraft(saved))
    }

    private var look: AgentLook { draft.look }
    private var saving: Bool { draft.saving }
    private var selected: String { look[keyPath: part.field] }
    private var parts: [CreatorPart] { CreatorPart.available(look) }
    private var query: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var split: Bool { wide && !type.isAccessibilitySize }
    private let conflictMessage = "The saved look changed. Keep your draft to edit it further, or load the new look."

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let layout = split ? AnyLayout(HStackLayout(alignment: .top, spacing: 20)) : AnyLayout(VStackLayout(spacing: 12))
            layout {
                portrait
                VStack(alignment: .leading, spacing: 12) {
                    actions
                    browser
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            suggestions
        }
        .background {
            GeometryReader { proxy in
                Color.clear.onChange(of: proxy.size.width >= 640, initial: true) { _, value in wide = value }
            }
        }
        .disabled(saving)
        .onChange(of: message) { _, value in
            if !value.isEmpty { AccessibilityNotification.Announcement(value).post() }
        }
        .onChange(of: draft.conflict) { _, conflict in
            if conflict { AccessibilityNotification.Announcement(conflictMessage).post() }
        }
        .onChange(of: saved) { _, next in
            guard saving || next != draft.saved else { return }
            draft.receive(next)
            if !saving { message = "" }
        }
        .onChange(of: look) { old, next in
            if !parts.contains(part) { part = .body }
            if old.wear != next.wear || old.body != next.body {
                angle = part.previewAngle(for: next)
                detail = false
            }
            preview(next)
        }
        .onDisappear { draft.cancel() }
        .confirmationDialog("Replace this look with the original? This also discards the draft.",
                            isPresented: $draft.confirmingRestore, titleVisibility: .visible, presenting: draft.restoreTarget) { expected in
            Button("Restore original", role: .destructive) { commit(nil, expected: expected) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var portrait: some View {
        VStack(spacing: 6) {
            CreatorPreview(look: look, angle: angle, detail: detail, desk: part == .desk)
                .frame(height: split ? 360 : 236)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(name), 3D preview")
                .accessibilityValue(parts.map { "\($0.rawValue) \(label(look[keyPath: $0.field]))" }.joined(separator: ", "))
            HStack(spacing: 8) {
                Button { angle = 0 } label: {
                    Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }.accessibilityLabel("Face forward")
                Slider(value: $angle, in: -180...180, step: 5)
                    .accessibilityLabel("Rotate \(name)").accessibilityValue("\(Int(angle)) degrees")
                Button { detail.toggle() } label: {
                    Image(systemName: detail ? "minus.magnifyingglass" : "plus.magnifyingglass").frame(width: 44, height: 44).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }.accessibilityLabel(detail ? "Show full character" : "Show face close up")
            }.buttonStyle(.plain)
        }
        .frame(maxWidth: split ? 320 : .infinity)
    }

    @ViewBuilder private var actions: some View {
        if draft.conflict {
            Text(conflictMessage)
                .accessibilityAddTraits(.isHeader)
            Button(words: "Load new look") { draft.resolve(keepDraft: false); message = "" }.buttonStyle(.bordered)
            Button(words: "Keep my draft") { draft.resolve(keepDraft: true); message = "" }.buttonStyle(.bordered)
        } else {
            let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            row {
                Button(words: "Revert") { draft.resolve(keepDraft: false); message = "" }
                    .buttonStyle(.bordered).disabled(!draft.dirty && draft.question == nil)
                if !type.isAccessibilitySize { Spacer(minLength: 4) }
                Button(words: saving ? "Saving…" : "Save look") { commit(look, expected: draft.saved) }
                    .buttonStyle(.borderedProminent).disabled(!draft.dirty || draft.question != nil)
            }.controlSize(.large)
        }
        if !message.isEmpty {
            Text(message).font(HeronText.callout).fixedSize(horizontal: false, vertical: true)
        }
        if draft.dirty && !saving {
            Text("Unsaved changes").font(HeronText.callout).foregroundStyle(.secondary)
        }
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 10) {
            HPicker("Edit", selection: $part) {
                ForEach(parts, id: \.self) { item in
                    Text(item == .color && look.body == "person" ? "Hair colour" : item.rawValue).tag(item)
                }
            }
            .pickerStyle(.menu).controlSize(.large)
            .onChange(of: part) { _, next in
                detail = [.face, .glasses, .hair, .skin, .hat].contains(next)
                angle = next.previewAngle(for: look)
            }
            let choices = part.choices(hats)
            let values = choices.contains(selected) ? choices : choices + [selected]
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(tile, 194)), spacing: 8)], spacing: 8) {
                ForEach(values, id: \.self) { value in option(value, known: choices.contains(value)) }
            }
            if part == .color || part == .outfit {
                customColour(part)
            }
            if part == .outfit {
                Text("Clothes and accessories share this colour.").font(HeronText.footnote)
                if look.wear == "none" {
                    Button(words: "Add a scarf to see the colour") {
                        var next = look
                        next.wear = "scarf"
                        draft.edit(next)
                        message = ""
                    }.buttonStyle(.bordered)
                }
            } else if part == .color && look.body == "person" && look.hair == "bald" {
                Text("Choose a hairstyle to see this colour.").font(HeronText.footnote)
            } else if part == .desk {
                Text("Shown on the desk in the Mac office.").font(HeronText.footnote)
            }
        }
    }

    /// The same character with this one choice made, so a choice is seen before it is taken.
    @ViewBuilder private func thumb(_ value: String, known: Bool) -> some View {
        if part.showsPictures, known, AvatarPicture.canDraw {
            let shape = RoundedRectangle(cornerRadius: 10)
            AvatarStill(look: part.trying(value, on: look), pixels: 144)
                .frame(width: 64, height: 64)
                .background(Color.secondary.opacity(0.10), in: shape)
                .clipShape(shape)
        }
    }

    private func option(_ value: String, known: Bool) -> some View {
        let active = value == selected
        let lock = part == .hat ? hats.first(where: { $0.id == value })?.requirement : nil
        let text = label(value)
        return Button {
            var next = look
            next[keyPath: part.field] = value
            draft.edit(next)
            message = ""
        } label: {
            VStack(spacing: 4) {
                thumb(value, known: known)
                if [.skin, .color, .outfit].contains(part) {
                    swatch(value, part).frame(width: 26, height: 26).clipShape(Circle())
                        .overlay(Circle().stroke(.primary.opacity(0.4)))
                }
                HStack(spacing: 4) {
                    if active { Image(systemName: "checkmark.circle.fill") }
                    Text(text).font(HeronText.callout).fixedSize(horizontal: false, vertical: true)
                }
                if let lock { Text(lock).font(HeronText.caption) }
            }
            .padding(6).frame(maxWidth: .infinity, minHeight: 44)
            .background(active ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(active ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel([text, lock].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(active ? .isSelected : [])
        .disabled(lock != nil || !known)
    }

    private func customColour(_ target: CreatorPart) -> some View {
        ColorPicker("Custom colour", selection: Binding(
            get: { swatch(look[keyPath: target.field], target) },
            set: { colour in
                guard part == target, !saving else { return }
                let rgb = colour.resolve(in: EnvironmentValues())
                func byte(_ value: Float) -> Int { Int((max(0, min(1, value)) * 255).rounded()) }
                let hex = String(format: "#%02x%02x%02x", byte(rgb.red), byte(rgb.green), byte(rgb.blue))
                var next = look
                let applied = AgentLook.creatorColour(hex)
                next[keyPath: target.field] = applied
                draft.edit(next)
                message = applied == hex ? "" : "Adjusted to \(applied) to match the saved colour."
            }), supportsOpacity: false)
            .id(target)
            .frame(minHeight: 44)
    }

    private func swatch(_ value: String, _ target: CreatorPart) -> Color {
        let paint = target == .skin ? OfficeColor.skin(value) : OfficeColor.named(value)
        #if canImport(AppKit)
        return Color(nsColor: paint.platformColor)
        #else
        return Color(uiColor: paint.platformColor)
        #endif
    }

    private func label(_ value: String) -> String {
        let names = ["#c8473b": "Red", "#f2e13c": "Yellow", "#8a5f43": "Brown", "#f7f5f0": "White",
                     "s1": "Lightest", "s2": "Light", "s3": "Medium", "s4": "Deep", "s5": "Deepest",
                     "bowtie": "Bow tie", "tophat": "Top hat", "eyepatch": "Eye patch", "hardhat": "Hard hat",
                     "shades": "Sunglasses", "blush": "Rosy cheeks", "bolt": "Lightning", "graduate": "Mortarboard"]
        return names[value] ?? (value.hasPrefix("#") ? value : value.capitalized)
    }

    private var descriptionText: Binding<String> {
        #if os(iOS)
        Binding(get: { words }, set: { next in
            if next.contains(where: \.isNewline) {
                let prefix = words.commonPrefix(with: next).count
                let changed = next.dropFirst(prefix)
                if changed.first?.isNewline == true, changed.dropFirst() == words.dropFirst(prefix) {
                    typing = false
                    return
                }
            }
            words = next
        })
        #else
        $words
        #endif
    }

    @ViewBuilder
    private var otherLooks: some View {
        Button(words: "Surprise me") {
            var next = AgentLook.random()
            next.hat = hats.filter { $0.requirement == nil }.randomElement()?.id ?? "none"
            draft.edit(next)
            message = ""
        }
        if canReset { Button(words: "Restore original…") { draft.confirmingRestore = true }.disabled(draft.conflict || draft.question != nil) }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if os(iOS)
            otherLooks
            #endif
            TextField("Describe a look for \(name)", text: descriptionText, axis: .vertical)
                .lineLimit(1...4).textFieldStyle(.roundedBorder).focused($typing).submitLabel(.done)
                .accessibilityLabel("Describe a look for \(name)")
                .onChange(of: words) { draft.cancel() }
                #if os(iOS)
                .id(LookTarget.description)
                .background {
                    GeometryReader { box in
                        Color.clear.preference(key: DescriptionHeight.self, value: typing ? box.size.height : 0)
                    }
                }
                #endif
            if query.unicodeScalars.count > 600 { Text("Use up to 600 characters.") }
            if draft.question != nil {
                Button(words: "Cancel suggestion") { draft.cancel() }
            } else {
                Button(words: "Try description", action: ask).disabled(query.isEmpty || query.unicodeScalars.count > 600)
            }
            #if !os(iOS)
            otherLooks
            #endif
        }.buttonStyle(.bordered).controlSize(.large)
    }

    private func ask() {
        let token = draft.ask(), start = look, request = query
        message = ""
        Task {
            let answer = await describe(request, start)
            guard draft.question == token else { return }
            switch draft.accept(token, answer?.0, hats: hats) {
            case .used: message = answer?.1 ?? ""
            case .late: break
            case .locked: message = "That hat isn’t unlocked. Try another description."
            case .unsupported:
                message = answer == nil ? "Couldn’t make this look. Check the connection and try again." : "This app can’t draw that look. Try another description."
            }
        }
    }

    private func commit(_ next: AgentLook?, expected: AgentLook) {
        guard !saving, !draft.conflict, draft.question == nil, draft.saved == expected else { return }
        if let next, !next.isCreatorLook {
            message = "Choose a supported value for each part of this character."
            return
        }
        draft.beginSave()
        message = ""
        Task {
            let result = await save(expected, next?.creatorColours)
            switch draft.finishSave(result) {
            case .saved:
                message = "Look saved."
                didSave()
            case .changed:
                message = draft.conflict ? "" : "The saved look changed. Review it before saving again."
            case .failed(let reason):
                message = reason
            }
        }
    }
}
