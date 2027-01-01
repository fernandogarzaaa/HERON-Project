import AppKit
import SwiftUI
import HeronPlaces

/// Focus timer, morning briefing, and the companion cue, over the Office page.
struct LivingWorldBar: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s2) {
                Text(model.focus.clock).font(HeronFont.title3).monospacedDigit().foregroundStyle(theme.ink)
                Text(model.focus.cue.mood.capitalized).font(HeronFont.callout).foregroundStyle(theme.ink2)
                Text(model.focus.cue.posture.capitalized).font(HeronFont.callout).foregroundStyle(theme.ink2)
                Spacer(minLength: 8)
                focusButtons
            }
            HStack(spacing: Spacing.s2) {
                Button("Voice Morning Briefing") { Task { await model.speakMorningBriefing() } }
                    .buttonStyle(HButtonStyle(.secondary))
                Button("Inbox") { model.runOfficeProp(.inbox) }
                    .buttonStyle(HButtonStyle(.secondary))
                Button("Schedules") { model.runOfficeProp(.schedules) }
                    .buttonStyle(HButtonStyle(.secondary))
            }
            if let note = model.briefingNote {
                Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Spacing.s3)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.raised.opacity(0.92)))
        .frame(maxWidth: 420)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { model.focus.refresh() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            model.focus.refresh()
        }
    }

    @ViewBuilder private var focusButtons: some View {
        switch model.focus.phase {
        case .idle, .finished:
            Button("Start Focus") { model.focus.start() }.buttonStyle(HButtonStyle(.primary))
        case .focusing, .breakTime:
            Button("Pause") { model.focus.pause() }.buttonStyle(HButtonStyle(.secondary))
            Button("Reset") { model.focus.reset() }.buttonStyle(HButtonStyle(.secondary))
        case .paused:
            Button("Resume") { model.focus.resume() }.buttonStyle(HButtonStyle(.primary))
            Button("Reset") { model.focus.reset() }.buttonStyle(HButtonStyle(.secondary))
        }
    }
}
