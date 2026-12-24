import AppKit
import SwiftUI
import HeronCore

extension CallStore.Phase {
    /// What the call says under the agent's name.
    var line: String {
        switch self {
        case .connecting: "Calling…"
        case .listening: "Listening"
        case .hearing: "Hearing you"
        case .thinking: "Thinking…"
        case .speaking: "Speaking. Talk to interrupt."
        case .muted: "You're muted"
        }
    }

    var avatar: AvatarState {
        switch self {
        case .connecting, .thinking: .thinking
        case .speaking: .speaking
        case .listening, .hearing, .muted: .idle
        }
    }
}

/// How long the call has gone on, ticking.
private struct CallClock: View {
    let since: Date
    @Environment(\.heronSnapshotMode) private var snapshotMode

    var body: some View {
        if snapshotMode {
            Text("0:00").monospacedDigit()
        } else {
            Text(timerInterval: since...Date.distantFuture, countsDown: false).monospacedDigit()
        }
    }
}

/// A voice call, over the whole window: who is on it, whose turn it is, what was just said, and mute, voice and hang up.
struct CallView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var call: CallStore { model.call }

    var body: some View {
        VStack(spacing: Spacing.s6) {
            HStack {
                Spacer()
                Button { call.isMinimized = true } label: { Label("Keep talking in a bar", systemImage: "arrow.down.right.and.arrow.up.left") }
                    .labelStyle(.iconOnly).buttonStyle(HButtonStyle(.secondary))
                    .help("Keep talking while you use the rest of Heron (Esc)")
                    .keyboardShortcut(.cancelAction)
                    .disabled(call.isConnecting)
            }
            Spacer(minLength: 0)
            AvatarView(style: style, state: call.phase.avatar, name: model.callName, size: 168, image: style == .image ? NSImage(contentsOf: DisplayPreferences.avatarImageURL) : nil)
                .accessibilityHidden(true)
            VStack(spacing: Spacing.s1) {
                Text(model.callName).font(HeronFont.large).foregroundStyle(theme.ink)
                HStack(spacing: Spacing.s2) {
                    Text(call.phase.line)
                    if let since = call.startedAt { CallClock(since: since).foregroundStyle(theme.ink3) }
                }
                .font(HeronFont.body).foregroundStyle(theme.ink2)
            }
            captions
            notes
            Spacer(minLength: 0)
            controls
            Text("Audio stays on this Mac and is not saved. \(LiveVoiceSession.outsideContentLine).")
                .font(HeronFont.foot).foregroundStyle(theme.ink3).multilineTextAlignment(.center)
        }
        .padding(Spacing.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.surface)
        .animation(reduceMotion ? Motion.crossfade : Motion.std, value: call.phase)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Call with \(model.callName)")
    }

    /// The heron and the owner's own picture are Heron's. Another agent shows its first letter.
    private var style: AvatarStyle { call.agentID == NamedAgent.defaultID ? model.preferences.avatarStyle : .monogram }

    /// What is being said now, or was said last. The whole answer is in the conversation.
    private var captions: some View {
        VStack(spacing: Spacing.s2) {
            if let saying = model.audio.saying {
                Text(saying).font(HeronFont.title3).foregroundStyle(theme.ink)
            } else if !call.hearing.isEmpty {
                Text(call.hearing).font(HeronFont.title3).foregroundStyle(theme.ink2)
            } else if !call.lastHeard.isEmpty {
                Text("You: \(call.lastHeard)").font(HeronFont.callout).foregroundStyle(theme.ink3)
            }
        }
        .multilineTextAlignment(.center)
        .lineLimit(4)
        .frame(maxWidth: 520, minHeight: 88, alignment: .top)
    }

    @ViewBuilder private var notes: some View {
        VStack(spacing: Spacing.s2) {
            if let waiting = model.approvals.live.last {
                HStack(spacing: Spacing.s2) {
                    Label("Waiting for your OK: \(waiting.summary)", systemImage: "hand.raised").foregroundStyle(theme.ink).lineLimit(2)
                    Button("Show it") {
                        call.isMinimized = true
                        model.go(.inbox)
                    }
                    .buttonStyle(HButtonStyle(.primary))
                }
            }
            if let problem = call.problem ?? model.voice.sendError {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.danger)
            }
            if let line = model.voice.echoLine {
                Label("\(line) Headphones help.", systemImage: "speaker.wave.2").foregroundStyle(theme.danger)
            }
            if let line = model.audio.voiceLine {
                Text(line).foregroundStyle(theme.ink3)
            }
        }
        .font(HeronFont.callout)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 520)
    }

    private var controls: some View {
        HStack(spacing: Spacing.s3) {
            Button { call.setMuted(!call.isMuted) } label: {
                Label(call.isMuted ? "Unmute" : "Mute", systemImage: call.isMuted ? "mic.slash.fill" : "mic.fill")
            }
            .buttonStyle(HButtonStyle(.secondary))
            VoiceMenu(voice: model.callVoice, options: VoiceOptions(listing: model.settings.voiceListing)) { voice in
                Task { await model.setCallVoice(voice) }
            }
            Button { call.hangUp() } label: { Label("Hang up", systemImage: "phone.down.fill") }
                .buttonStyle(HButtonStyle(.danger))
        }
        .disabled(call.isConnecting)
    }
}

/// The voices as a menu, by accent, with the one in use ticked.
struct VoiceMenu: View {
    let voice: AgentVoice
    let options: VoiceOptions
    let choose: (AgentVoice) -> Void

    var body: some View {
        Menu {
            ForEach(options.engines, id: \.self) { engine in
                ForEach(options.groups(for: engine)) { group in
                    Menu(group.title.isEmpty ? engine.title : group.title) {
                        ForEach(group.voices, id: \.id) { choice in
                            Button { choose(choice.voice) } label: {
                                if choice.voice == voice { Label(choice.name, systemImage: "checkmark") } else { Text(choice.name) }
                            }
                        }
                    }
                }
            }
        } label: {
            Label("Voice", systemImage: "waveform")
        }
        .fixedSize()
        .help("Choose the voice, and hear it")
    }
}

/// The call while the owner uses the rest of the app.
struct CallBar: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    private var call: CallStore { model.call }

    var body: some View {
        HStack(spacing: Spacing.s3) {
            Image(systemName: "phone.fill").foregroundStyle(theme.accent).accessibilityHidden(true)
            Text("On a call with \(model.callName)").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            if let since = call.startedAt { CallClock(since: since).foregroundStyle(theme.ink3) }
            Text(call.phase.line).foregroundStyle(theme.ink2).lineLimit(1)
            Spacer(minLength: Spacing.s2)
            Button(call.isMuted ? "Unmute" : "Mute") { call.setMuted(!call.isMuted) }.buttonStyle(HButtonStyle(.secondary))
            Button("Open call") { call.isMinimized = false }.buttonStyle(HButtonStyle(.secondary))
            Button("Hang up") { call.hangUp() }.buttonStyle(HButtonStyle(.danger))
        }
        .font(HeronFont.callout)
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, Spacing.s2)
        .background(theme.raised)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
    }
}
