import SwiftUI
import AppKit
import HeronCore

/// Settings › Agent Link (agent-link.md §12): the one switch, what it is doing, the permissions macOS did not give,
/// the enrollment line, and the addresses smart triage always treats as urgent.
struct AgentLinkTab: View {
    @Bindable var model: AppModel
    @State private var newSender = ""
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener

    private var link: AgentLinkStore { model.link }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Agent Link lets \(model.agentName) use this Mac's camera and microphone. The camera checks whether someone is at the desk. The microphone listens only then, on this Mac. Nothing is recorded.")
                .foregroundStyle(theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            switchRow
            if !link.isOn {
                Text(AgentLinkStore.permissionLine).font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if link.isOn {
                stateRow
                identityRow
            }
            if !link.missingPermissions.isEmpty { missingRow }
            if link.isOn && link.screenRecordingOff { meetRuleRow }
            if let note = link.handsFreeNote {
                Text("Hands-free listening is off: \(note)").font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = link.error {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if let problem = link.listener.sendError {
                Text("Couldn't send your last voice message. \(problem)").font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            urgentSenders
            Button("Voice settings…") { model.openSettings(.voice) }.buttonStyle(HButtonStyle(.link))
        }
        .sheet(isPresented: Binding(get: { link.showsConsent }, set: { if !$0 { link.cancelConsent() } })) {
            AgentLinkConsentView(name: model.agentName,
                                 onCancel: { link.cancelConsent() },
                                 onContinue: { Task { await link.confirmConsent() } })
        }
        .task { await model.link.load() }
    }

    private var switchRow: some View {
        Toggle("Agent Link", isOn: Binding(get: { link.isOn || link.showsConsent || link.isTurningOn },
                                           set: { on in Task { await link.setSwitch(on) } }))
            .disabled(link.isTurningOn)
            .accessibilityHint("Turns the camera and microphone on or off for \(model.agentName)")
    }

    private var stateRow: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Label(link.statusText, systemImage: link.status == .listening ? "ear" : link.status == .speaking ? "speaker.wave.2" : "eye")
                .foregroundStyle(theme.ink)
            if let line = link.sensesLine {
                Text(line).font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if link.status != .steppingAside, link.observer.problem == nil, let seen = link.deskPresence {
                Text(seen.faces == 0 ? "Nobody is at the desk." : seen.faces == 1 ? "Someone is at the desk." : "\(seen.faces) people are at the desk.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            if let error = link.pauseError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger)
                Button("Retry pause sync") { Task { await link.tellCoreAboutPause() } }.buttonStyle(HButtonStyle(.link))
            }
            if let error = link.muteError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger)
            }
            if let line = link.mutedLine {
                HStack {
                    Text(line).font(HeronFont.callout).foregroundStyle(theme.ink2)
                    Button("Unmute") { Task { await link.clearNotNow() } }.buttonStyle(HButtonStyle(.link))
                        .disabled(link.isUpdatingMute)
                }
            }
            HStack(spacing: Spacing.s2) {
                Button(link.isPaused ? "Resume Agent Link" : "Pause Agent Link") { Task { await link.setPaused(!link.isPaused) } }
                    .buttonStyle(HButtonStyle(.secondary))
                Button("Not now") { Task { await link.notNow() } }
                    .disabled(link.isUpdatingMute)
                    .buttonStyle(HButtonStyle(.secondary))
                    .help("Mutes what \(model.agentName) says on its own for an hour")
            }
        }
    }

    private var identity: IdentityStore { link.identity }

    /// Enrollment (agent-link.md §7): enroll, re-enroll when stale, delete, and "Trust my verified voice".
    private var identityRow: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(identity.statusLine)
                .font(HeronFont.callout)
                .foregroundStyle(identity.isEnrolled && !identity.needsReenroll ? theme.ink2 : theme.outside)
                .fixedSize(horizontal: false, vertical: true)
            switch identity.step {
            case .idle:
                EmptyView()
            case .face(let collected):
                Text("Look at the camera… (\(collected) of \(EnrollmentSession.minimumFaces))")
                    .font(HeronFont.callout).foregroundStyle(theme.ink)
            case .sentence(let index, let text):
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text("Read aloud (\(index + 1) of \(EnrollmentSession.sentences.count)):").font(HeronFont.callout).foregroundStyle(theme.ink2)
                    Text("“\(text)”").foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                    Button("Done reading") { Task { await identity.finishSentence() } }.buttonStyle(HButtonStyle(.secondary)).disabled(identity.isScoring)
                }
            case .saving:
                Text("Saving…").font(HeronFont.callout).foregroundStyle(theme.ink2)
            case .failed(let reason):
                Text(reason).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if identity.unavailable == nil {
                if identity.step == .idle || isFailed, let block = link.enrollBlock {
                    Text(block).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Spacing.s2) {
                    if identity.step == .idle || isFailed {
                        Button(identity.isEnrolled ? "Re-enroll" : "Enroll my face and voice") { link.beginEnrollment() }
                            .disabled(link.enrollBlock != nil)
                            .buttonStyle(HButtonStyle(identity.needsReenroll || !identity.isEnrolled ? .primary : .secondary))
                    } else if identity.step != .saving {
                        Button("Cancel") { identity.cancelEnrollment() }.buttonStyle(HButtonStyle(.secondary))
                    }
                    if identity.isEnrolled {
                        Button("Delete my face and voice data") { Task { await identity.deleteEnrollment() } }
                            .buttonStyle(HButtonStyle(.link))
                    }
                }
            }
            if identity.isEnrolled {
                Toggle("Trust my verified voice", isOn: Binding(get: { identity.trustVerifiedVoice },
                                                                 set: { on in Task { await identity.setTrustVerifiedVoice(on) } }))
                    .disabled(!identity.canTrustVerifiedVoice && !identity.trustVerifiedVoice)
                Text(identity.measuredRates ?? "Off until this Mac's false-accept and false-reject rates have been measured.")
                    .font(HeronFont.foot).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let error = identity.error {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var isFailed: Bool { if case .failed = identity.step { true } else { false } }

    private var missingRow: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            ForEach(link.missingPermissions, id: \.self) { permission in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Text("Agent Link needs \(permission.title). Turn it on in System Settings, then switch Agent Link on again.")
                        .font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Spacing.s2)
                    if let url = permission.settingsURL {
                        Button("Open System Settings") { opener.open(url) }.buttonStyle(HButtonStyle(.secondary))
                    }
                }
            }
        }
    }

    /// Screen Recording is off: Agent Link works, and only the Google Meet rule does not.
    private var meetRuleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
            Text(AgentLinkStore.meetRuleOffLine)
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Spacing.s2)
            if let url = LinkPermission.screenRecording.settingsURL {
                Button("Open System Settings") { opener.open(url) }.buttonStyle(HButtonStyle(.secondary))
            }
        }
    }

    private var urgentSenders: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Urgent senders")
            Text("Optional. \(model.agentName) already decides which email is urgent on its own. Mail from these addresses is always treated as urgent when the sender checks out, and \(model.agentName) says one line about it. The message is never read aloud.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            ForEach(link.urgentSenders, id: \.self) { address in
                HStack {
                    Text(address).font(HeronFont.mono).foregroundStyle(theme.ink)
                    Spacer()
                    Button("Remove") { Task { await link.removeUrgentSender(address) } }
                        .buttonStyle(HButtonStyle(.secondary))
                        .accessibilityLabel("Remove \(address)")
                }
            }
            HStack(spacing: Spacing.s2) {
                TextField("name@example.com", text: $newSender)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                    .onSubmit(addSender)
                    .accessibilityLabel("Urgent sender address")
                Button("Add", action: addSender).buttonStyle(HButtonStyle(.secondary))
                    .disabled(newSender.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let error = link.urgentError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func addSender() {
        let text = newSender
        Task { if await link.addUrgentSender(text), newSender == text { newSender = "" } }
    }
}

/// What the sheet says before anything is switched on: what is used, what is kept, and what leaves the Mac.
struct AgentLinkConsentView: View {
    let name: String
    let onCancel: () -> Void
    let onContinue: () -> Void
    @Environment(\.heronTheme) private var theme

    /// The sentences of the consent, one per line, so a test can see each one is there.
    static func lines(name: String) -> [String] {
        [
            "The camera checks whether someone is at the desk. Only a face count is used. No picture is kept.",
            "The microphone listens only while someone is at the desk, and turns what it hears into text on this Mac. No audio is recorded.",
            "\(name) answers out loud, and says a few things on its own: your morning brief, a meeting five minutes before it starts, and urgent email. You can turn each off in Settings › General.",
            "Screen Recording is used only to read browser window titles, so \(name) can notice a Google Meet call and stop listening. It never captures the screen, and no title is kept or sent anywhere. It is optional: without it Agent Link works, and only that rule is off.",
            "What \(name) hears is treated as outside content until it can tell it is you. Anything that changes or sends something still asks you first, and nothing you say can approve it.",
            "Pause, Not now and the off switch are in the menu bar. Everything stops when the screen locks.",
        ]
    }

    /// What macOS will ask next, under the sentences of the consent.
    static let promptLine = "macOS will ask to use the Camera, the Microphone, Speech Recognition and Screen Recording next. If you say no to one of the first three, Agent Link stays off."

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Turn on Agent Link?").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                ForEach(Self.lines(name: name), id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                        Text("•").foregroundStyle(theme.ink3).accessibilityHidden(true)
                        Text(line).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text(Self.promptLine)
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Continue", action: onContinue).buttonStyle(HButtonStyle(.primary))
            }
        }
        .padding(Spacing.s6)
        .frame(width: 520, alignment: .leading)
        .background(theme.surface)
        .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Turn on Agent Link?")
    }
}
