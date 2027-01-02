import AppKit
import SwiftUI
import HeronText
import HeronAvatar
import HeronCore
import HeronLake
import HeronPlaces

extension AppModel {
    var callAvatarStyle: AvatarStyle {
        if call.agentID == NamedAgent.defaultID { return preferences.avatarStyle }
        return callLook == nil ? .monogram : .figure
    }
}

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

    /// What the character on the call does.
    var mood: AvatarMood {
        switch self {
        case .connecting, .muted: .idle
        case .listening, .hearing: .listening
        case .thinking: .thinking
        case .speaking: .speaking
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

/// Words over the picture, readable on any sky.
private struct OnPicture: ViewModifier {
    func body(content: Content) -> some View {
        content.foregroundStyle(.white)
            .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2)
            .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// The agent on the call as its 3D character, which listens, thinks and says every word along with its voice.
private struct CallFigure: View {
    let look: AgentLook
    let mood: AvatarMood
    let framing: AvatarFraming
    let voice: any AvatarVoice
    @Environment(\.heronSnapshotMode) private var snapshotMode

    /// The lake in 3D at this hour, behind the character and around it.
    private static func lake() -> AvatarScenery? {
        let hour = LakeSky.at(hour: Calendar.current.component(.hour, from: .now)).rawValue
        guard let scene = PlaceBook.shared.scenes[HeronPlace.lake], let colors = scene.colors[hour] ?? scene.colors["day"] else { return nil }
        return AvatarScenery(scene: HeronPlace.lake, hour: hour, colors: colors)
    }

    var body: some View {
        // A picture of the page can't hold the live 3D view.
        if snapshotMode, let still = AvatarPicture.image(look: look, mood: mood, framing: framing, pixels: 1024) {
            Image(decorative: still, scale: 2).resizable().scaledToFit()
        } else {
            AvatarFigure(look: look, mood: mood, framing: framing, voice: voice, scenery: Self.lake())
        }
    }
}

/// Where the character is: by the lake, at this hour, out of focus as behind someone on a video call.
private struct CallBackdrop: View {
    @Environment(\.heronSnapshotMode) private var snapshotMode

    var body: some View {
        let hour = snapshotMode ? 13 : Calendar.current.component(.hour, from: .now)
        let lake = LakeSky.at(hour: hour).palette
        Canvas { context, size in
            let shore = size.height * 0.62
            func fill(_ path: Path, _ colors: [Color], from top: CGFloat, to bottom: CGFloat) {
                context.fill(path, with: .linearGradient(Gradient(colors: colors), startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bottom)))
            }
            func hills(_ height: CGFloat, waves: CGFloat, shift: CGFloat) -> Path {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: shore))
                    for x in stride(from: 0, through: size.width + 12, by: 12) {
                        path.addLine(to: CGPoint(x: x, y: shore - height * (0.55 + 0.45 * sin(x / size.width * waves + shift))))
                    }
                    path.addLine(to: CGPoint(x: size.width + 12, y: shore))
                    path.closeSubpath()
                }
            }
            fill(Path(CGRect(origin: .zero, size: size)), [lake.skyTop, lake.skyLow], from: 0, to: shore)
            let sun = size.height * 0.16
            let sunAt = CGPoint(x: size.width * 0.72 + sun / 2, y: size.height * 0.14 + sun / 2)
            // The sun has a glow around it, so the sky is not one flat colour.
            let glow = sun * 2.6
            context.fill(Path(ellipseIn: CGRect(x: sunAt.x - glow, y: sunAt.y - glow, width: glow * 2, height: glow * 2)),
                         with: .radialGradient(Gradient(colors: [lake.sun.opacity(0.38), lake.sun.opacity(0)]), center: sunAt, startRadius: sun * 0.4, endRadius: glow))
            context.fill(Path(ellipseIn: CGRect(x: sunAt.x - sun / 2, y: sunAt.y - sun / 2, width: sun, height: sun)), with: .color(lake.sun.opacity(0.85)))
            fill(hills(size.height * 0.2, waves: 7, shift: 0.6), [lake.far, lake.far], from: 0, to: shore)
            // Haze between the far hills and the near ones sets them apart.
            let haze = size.height * 0.16
            fill(Path(CGRect(x: 0, y: shore - haze, width: size.width, height: haze)), [lake.skyLow.opacity(0), lake.skyLow.opacity(0.5)], from: shore - haze, to: shore)
            fill(hills(size.height * 0.1, waves: 11, shift: 2.4), [lake.near, lake.near], from: 0, to: shore)
            fill(Path(CGRect(x: 0, y: shore, width: size.width, height: size.height - shore)), [lake.waterTop, lake.waterLow], from: shore, to: size.height)
            // The sun lies on the water below it, in a few broken lines that widen towards the viewer.
            let water = size.height - shore
            for step in 0..<7 {
                let t = CGFloat(step) / 6
                let width = sun * (0.9 + 1.7 * t) * (step.isMultiple(of: 2) ? 1 : 0.72)
                let line = CGRect(x: sunAt.x - width / 2 + (step.isMultiple(of: 3) ? sun * 0.12 : -sun * 0.08), y: shore + water * (0.06 + 0.8 * t * t),
                                  width: width, height: max(2, water * (0.012 + 0.02 * t)))
                context.fill(Path(roundedRect: line, cornerRadius: line.height / 2), with: .color(lake.sun.opacity(0.34 - 0.2 * t)))
            }
            // The corners are a little darker, which draws the eye to the face.
            let middle = CGPoint(x: size.width / 2, y: size.height * 0.45), far = hypot(size.width, size.height) * 0.62
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .radialGradient(Gradient(colors: [.black.opacity(0), .black.opacity(0.2)]), center: middle, startRadius: far * 0.55, endRadius: far))
        }
        .blur(radius: 14, opaque: true)
        .accessibilityHidden(true)
    }
}

/// A voice call, over the whole window, as a video call looks: the agent fills the picture, its words are written below it,
/// and mute, voice and hang up are at hand.
struct CallView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var call: CallStore { model.call }

    var body: some View {
        ZStack {
            CallBackdrop()
            agent
            VStack(spacing: Spacing.s3) {
                HStack(alignment: .top) {
                    who
                    Spacer()
                    Button { call.isMinimized = true } label: { Label("Keep talking in a bar", systemImage: "arrow.down.right.and.arrow.up.left") }
                        .labelStyle(.iconOnly).buttonStyle(HButtonStyle(.secondary))
                        .help("Keep talking while you use the rest of Heron (Esc)")
                        .keyboardShortcut(.cancelAction)
                        .disabled(call.isConnecting)
                }
                Spacer(minLength: 0)
                captions
                notes
                controls
                Text("Audio stays on this Mac and is not saved. \(LiveVoiceSession.outsideContentLine).")
                    .font(HeronFont.foot).multilineTextAlignment(.center).modifier(OnPicture())
            }
            .padding(Spacing.s4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(reduceMotion ? Motion.crossfade : Motion.std, value: call.phase)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Call with \(model.callName)")
    }

    /// Something of this agent's that waits for a click on the screen has it wave.
    private var mood: AvatarMood {
        call.phase != .speaking && !model.approvals.live.isEmpty ? .waiting : call.phase.mood
    }

    /// The 3D character, unless the owner gave Heron another kind of picture or this Mac can't draw one.
    @ViewBuilder private var agent: some View {
        if style == .figure, let look = model.callLook, AvatarPicture.canDraw {
            CallFigure(look: look, mood: mood, framing: .call, voice: call)
        } else {
            AvatarView(style: style == .figure ? .ripple : style, state: call.phase.avatar, name: model.callName, size: 220,
                       image: style == .image ? DisplayPreferences.avatarImage() : nil)
                .accessibilityHidden(true)
        }
    }

    private var style: AvatarStyle { model.callAvatarStyle }

    private var who: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(model.callName).font(HeronFont.title2)
            HStack(spacing: Spacing.s2) {
                Text(call.phase.line)
                if let since = call.startedAt { CallClock(since: since) }
            }
            .font(HeronFont.callout)
        }
        .modifier(OnPicture())
    }

    /// What is being said now, or was said last, as subtitles. The whole answer is in the conversation.
    @ViewBuilder private var captions: some View {
        if let line = caption {
            Text(line).font(HeronFont.title3).multilineTextAlignment(.center).lineLimit(3)
                .modifier(OnPicture())
                .frame(maxWidth: 620)
        }
    }

    private var caption: String? {
        if call.phase == .speaking, let saying = model.audio.saying { return saying }
        if !call.hearing.isEmpty { return "You: \(call.hearing)" }
        return call.lastHeard.isEmpty ? nil : "You: \(call.lastHeard)"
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
                let fine = model.voice.sparesHeadset
                Label(fine ? line : "\(line) Headphones help.", systemImage: "speaker.wave.2").foregroundStyle(fine ? theme.ink3 : theme.danger)
            }
            if let line = model.audio.voiceLine {
                Text(line).foregroundStyle(theme.ink3)
            }
        }
        .font(HeronFont.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(hasNotes ? Spacing.s3 : 0)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: 560)
    }

    private var hasNotes: Bool {
        !model.approvals.live.isEmpty || call.problem != nil || model.voice.sendError != nil || model.voice.echoLine != nil || model.audio.voiceLine != nil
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
        .padding(Spacing.s2)
        .background(theme.surface.opacity(0.94), in: RoundedRectangle(cornerRadius: 14))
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
            Label("Voice", systemImage: "waveform").nativeWords()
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
            let style = model.callAvatarStyle
            if style == .figure, let look = model.callLook, AvatarPicture.canDraw {
                CallFigure(look: look, mood: call.phase.mood, framing: .portrait, voice: call)
                    .frame(width: 40, height: 40).background(theme.surface).clipShape(Circle())
            } else {
                AvatarView(style: style == .figure ? .ripple : style, state: call.phase.avatar, name: model.callName, size: 40,
                           image: style == .image ? DisplayPreferences.avatarImage() : nil)
                    .accessibilityHidden(true)
            }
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
