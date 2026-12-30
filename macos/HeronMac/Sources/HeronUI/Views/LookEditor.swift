import SwiftUI
import AppKit
import HeronAvatar
import HeronCore

/// Changing how one agent looks: in the owner's own words first, and choice by choice below. A described look is only
/// shown until the owner keeps it. A choice is worn at once.
struct LookEditor: View {
    let store: LooksStore
    let agent: String
    let name: String
    /// What the character wears now, a described look that is not kept yet included.
    let fallback: AgentLook
    /// Saves a look. nil goes back to the first one.
    let refresh: @MainActor () async -> Void

    var body: some View {
        // MARK: In words
        LookStudio(name: name, saved: store.look(of: agent) ?? fallback, canReset: true, preview: { _ in }) { words, from in
            do {
                let data = try await store.client.office(.describe(agent: agent, words: words, from: from))
                let answer = try JSONDecoder().decode(DescribedLook.self, from: data)
                return (answer.look, answer.note)
            } catch { return nil }
        // MARK: Choice by choice
        } save: { expected, next in
            await save(expected: expected, next: next)
        }
        .task(id: agent) { await store.load() }
    }

    func save(expected: AgentLook, next: AgentLook?) async -> CreatorSave {
        let result = await store.saveCreator(agent: agent, expected: expected, next: next)
        await refresh()
        return result.checked(against: store.look(of: agent))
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

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("How \(model.agentName) looks")
            LookEditor(store: model.looks, agent: NamedAgent.defaultID, name: model.agentName,
                       fallback: model.looks.shown.heron) {}
        }
    }
}
