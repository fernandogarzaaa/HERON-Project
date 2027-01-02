import AppKit
import SwiftUI
import HeronPlaces
import HeronText

/// Focus timer and morning briefing, over the Office page.
struct LivingWorldBar: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s2) {
                Text(model.focus.clock).font(HeronFont.title3).monospacedDigit().foregroundStyle(theme.ink)
                Text(model.focus.phase.words).font(HeronFont.callout).foregroundStyle(theme.ink2)
                Spacer(minLength: 8)
                focusButtons
            }
            HStack(spacing: Spacing.s2) {
                Button { Task { await model.speakMorningBriefing() } } label: { Label("Read my morning brief", systemImage: "sun.max").lineLimit(1).fixedSize() }
                    .buttonStyle(ScenePillStyle())
                Button { model.runOfficeProp(.inbox) } label: { Label("Inbox", systemImage: "tray").lineLimit(1).fixedSize() }
                    .buttonStyle(ScenePillStyle())
                Button { model.runOfficeProp(.schedules) } label: { Label("Schedules", systemImage: "calendar").lineLimit(1).fixedSize() }
                    .buttonStyle(ScenePillStyle())
            }
            if let day = model.lake.day, !["clear", "rainbow"].contains(day.weather) {
                Text("\(day.weatherName) outside. \(day.why)").font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let note = model.briefingNote {
                Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .sceneBar()
        .frame(maxWidth: HeronText.room(460))
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active else { return }
            model.focus.refresh()
            Task { await model.focus.send(to: model.lake) }
        }
        .task { await model.lake.watch() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            model.focus.refresh()
        }
    }

    @ViewBuilder private var focusButtons: some View {
        switch model.focus.phase {
        case .idle, .finished:
            Button("Start Focus") { model.focus.start() }.buttonStyle(ScenePillStyle(strong: true))
        case .focusing, .breakTime:
            Button("Pause") { model.focus.pause() }.buttonStyle(ScenePillStyle())
            Button("Reset") { model.focus.reset() }.buttonStyle(ScenePillStyle())
        case .paused:
            Button("Resume") { model.focus.resume() }.buttonStyle(ScenePillStyle(strong: true))
            Button("Reset") { model.focus.reset() }.buttonStyle(ScenePillStyle())
        }
    }
}
