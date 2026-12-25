import HeronGlance
import SwiftUI

/// A talk with one agent: its face, what is being said, and two buttons.
struct TalkView: View {
    let model: WatchModel
    let agent: String
    @State private var talk: TalkModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var still

    init(model: WatchModel, agent: String) {
        (self.model, self.agent) = (model, agent)
        _talk = State(initialValue: TalkModel(agent: agent))
    }

    private var who: Glance.Agent? { model.glance?.agents.first { $0.id == agent } }

    var body: some View {
        VStack(spacing: 6) {
            face
            Text(state).font(.footnote).foregroundStyle(talk.needsYou ? GlanceLook.gold : GlanceLook.ink2)
            ScrollView {
                Text(caption).font(.body).foregroundStyle(talk.isMine ? GlanceLook.ink2 : GlanceLook.ink)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    // With the wrist down others can see it.
                    .privacySensitive()
            }
            buttons
        }
        .containerBackground(GlanceLook.deep, for: .navigation)
        .navigationTitle(who?.name ?? "Heron")
        // Only its buttons leave a talk, so it never goes on unseen.
        .navigationBarBackButtonHidden(!isOver)
        .task { await talk.begin() }
        .onDisappear { if !isOver { talk.hangUp() } }
        .onChange(of: scene) { _, now in
            talk.isPaused = now != .active
            if now == .background, !isOver { talk.hangUp() }
        }
        .onChange(of: talk.phase) { _, now in if now == .over(nil) { dismiss() } }
    }

    private var isOver: Bool { if case .over = talk.phase { true } else { false } }

    private var face: some View {
        Group {
            if let who { GlanceFace(who, in: model.store, size: 54).id(model.pictures) } else { HeronGlyph().foregroundStyle(GlanceLook.ink).frame(width: 40, height: 43) }
        }
        .padding(4)
        .overlay { Circle().stroke(GlanceLook.accent, lineWidth: 3).scaleEffect(still ? 1 : 1 + talk.level * 0.18).opacity(talk.phase == .hearing ? 1 : 0) }
        .animation(still ? nil : .easeOut(duration: 0.12), value: talk.level)
    }

    private var state: String {
        if talk.needsYou, talk.phase != .hearing { return "Needs your yes on your iPhone" }
        return switch talk.phase {
        case .connecting: "Connecting"
        case .listening: talk.isPaused ? "Raise your wrist to talk" : "Listening"
        case .hearing: "Hearing you"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .over: "The talk is over"
        }
    }

    private var caption: String {
        if case .over(let why) = talk.phase { return why ?? "" }
        return talk.words
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if isOver {
                Button("Close") { dismiss() }
            } else {
                Button { talk.press() } label: { Image(systemName: talk.phase == .hearing ? "arrow.up" : talk.phase == .listening || talk.phase == .connecting ? "mic.fill" : "stop.fill").frame(maxWidth: .infinity) }
                    .disabled(talk.phase == .listening || talk.phase == .connecting)
                    .accessibilityLabel(talk.phase == .hearing ? "Send now" : talk.phase == .listening || talk.phase == .connecting ? "Listening" : "Stop the answer")
                Button { talk.hangUp() } label: { Image(systemName: "phone.down.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .accessibilityLabel("Hang up")
            }
        }
        .controlSize(.small)
    }
}
