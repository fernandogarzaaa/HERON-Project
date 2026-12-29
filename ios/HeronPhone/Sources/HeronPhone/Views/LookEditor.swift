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
    let didSave: () -> Void
    @State private var visible = false

    var body: some View {
        let selection = model.visitSelection
        let name = model.name(of: agent)
        let done = model.finished.byAgent[agent] ?? 0
        let current = model.look(of: agent)
        let options = Hats.choices(for: agent, jobs: done, saved: current.hat)
        VStack(alignment: .leading, spacing: 12) {
            PanelHead(name, done == 1 ? "1 job finished" : "\(done) jobs finished")
            // Four more than the named ones. None is close to gold or violet, which mean something in Heron.
            LookStudio(name: name, saved: current, hats: options, preview: tryOn) { words, start in
                guard selection == model.visitSelection,
                      let reply = await model.describe(words, agent: agent, from: start),
                      selection == model.visitSelection else { return nil }
                return (reply.look, reply.note ?? "")
            } save: { expected, next in
                guard let next else { return .failed("Choose a look first.") }
                let result = await model.saveCreator(next, agent: agent, expected: expected, selection: selection)
                if case .saved = result, visible, selection == model.visitSelection { didSave() }
                return result
            }
            .id(selection)
        }
        .id(agent)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task(id: selection) { await model.refreshCreator() }
    }
}
#endif
