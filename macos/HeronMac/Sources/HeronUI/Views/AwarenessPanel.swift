import SwiftUI
import HeronCore

struct AwarenessPanel: View {
    let model: AppModel
    private var store: SettingsStore { model.settings }
    @Environment(\.scenePhase) private var phase
    @Environment(\.heronTheme) private var theme
    @Environment(\.openWindow) private var openWindow
    @State private var confirmsClear = false
    @State private var sharingEdit: SettingsStore.AwarenessEdit?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { clock in
            let stale = store.awarenessIsStale(at: clock.date)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                HStack {
                    if let status = store.awarenessStatus {
                        Toggle("Awareness", isOn: Binding(get: { status.enabled }, set: { value in
                            choose(.awareness, to: value, reviewing: status)
                        }))
                        .disabled(store.awarenessBusy || model.offers.saving || stale || (!status.enabled && !store.canReviewReflection))
                        .accessibilityHint("Notice file changes in the working folder and activity in saved chats.")
                        badge(status, stale: stale)
                    } else {
                        SectionLabel("Awareness")
                        if store.awarenessIssue == nil {
                            ProgressView().controlSize(.small).accessibilityLabel("Loading Awareness activity")
                        }
                    }
                    Spacer()
                    Button(store.awarenessIssue == nil ? "Refresh" : "Retry") { Task { await store.refreshAwareness() } }
                        .buttonStyle(HButtonStyle(.link))
                        .accessibilityLabel("Refresh Awareness activity")
                        .disabled(store.awarenessBusy || model.offers.saving)
                }
                Text("When Awareness is on, \(model.agentName) records file names and change times in your working folder, plus activity times for saved chats. Work suggestions from selected sources are separate.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                if let issue = store.awarenessIssue {
                    Text(issue).font(HeronFont.callout).foregroundStyle(theme.danger)
                }
                if let status = store.awarenessStatus {
                    if let evidence = status.evidence {
                        reflectionControl(status, evidence: evidence, stale: stale)
                        summary(evidence, stale: stale)
                        Button("Clear Awareness activity…") { confirmsClear = true }
                            .buttonStyle(HButtonStyle(.danger))
                            .disabled(stale || store.awarenessBusy)
                    } else {
                        Text("Update Heron to check memory sharing before turning on Awareness, or to see and clear activity.")
                            .font(HeronFont.callout).foregroundStyle(theme.ink2)
                    }
                }
                if store.awarenessCleared {
                    Text("Awareness history was cleared. The switch setting stayed the same.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                if !confirmsClear && sharingEdit == nil && !model.offers.saving { await store.refreshAwareness() }
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .alert("Share activity with your AI model?",
               isPresented: Binding(get: { sharingEdit != nil }, set: { if !$0 { sharingEdit = nil } }),
               presenting: sharingEdit) { edit in
            Button(edit.setting == .reflection ? "Turn on memory suggestions" : "Turn on Awareness and resume sharing") {
                save(edit, sharingConfirmed: true)
            }
            // Return cancels.
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { edit in
            let action = edit.setting == .reflection ? "Reflection works in the background." : "Reflection is still on. Turning on Awareness resumes it."
            Text("\(action) Your AI model can receive file and folder names, your Git branch and earlier Awareness memories, including suggestions still awaiting review. This can use paid tokens. Review suggestions in Memory.")
        }
        .confirmationDialog("Clear Awareness activity?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Clear activity and memories", role: .destructive) { Task { await store.clearAwareness() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes file and chat activity records and all memories from Awareness, including confirmed ones. Your files, conversations and other memories stay. If Awareness is on, new activity can be recorded. This can't be undone.")
        }
    }

    private func choose(_ setting: SettingsStore.AwarenessEdit.Setting, to enabled: Bool, reviewing status: AwarenessStatus) {
        guard !model.offers.saving, let edit = store.awarenessEdit(setting, to: enabled, reviewing: status) else { return }
        if edit.requiresConsent { sharingEdit = edit } else { save(edit) }
    }

    private func save(_ edit: SettingsStore.AwarenessEdit, sharingConfirmed: Bool = false) {
        Task {
            guard !model.offers.saving else { return }
            await store.saveAwareness(edit, sharingConfirmed: sharingConfirmed)
            await model.offers.load()
        }
    }

    private func reflectionControl(_ status: AwarenessStatus, evidence: AwarenessStatus.Evidence, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Toggle("Suggest memories from activity", isOn: Binding(get: { evidence.reflectionEnabled }, set: { value in
                choose(.reflection, to: value, reviewing: status)
            }))
            .disabled(store.awarenessBusy || model.offers.saving || stale || !store.canReviewReflection ||
                      (!status.enabled && !evidence.reflectionEnabled))
            .accessibilityHint("Let your AI model use activity details to suggest memories for review. This can use paid tokens.")
            if !store.canReviewReflection {
                Text("Update Heron to review memory sharing before turning on Awareness or changing Reflection.")
            } else if !stale && !status.enabled && evidence.reflectionEnabled {
                Text("Reflection is inactive. Switch it off here to use Awareness without sharing activity for memory suggestions.")
            } else {
                Text("With Awareness on, Reflection can send file names and other activity details to your AI model. This can use paid tokens. Switching it off keeps existing memories.")
            }
        }
        .font(HeronFont.callout).foregroundStyle(theme.ink2)
    }

    @ViewBuilder private func badge(_ status: AwarenessStatus, stale: Bool) -> some View {
        if stale {
            HTag("Out of date", tone: .waiting)
        } else if !status.enabled {
            HTag("Off")
        } else if let evidence = status.evidence {
            if evidence.paused {
                HTag("Paused", tone: .waiting)
            } else if !evidence.backgroundOwner {
                HTag("Waiting for background work", tone: .waiting)
            } else if let last = evidence.scan.attemptedAt, evidence.asOf - last > 300 {
                HTag("No recent scan", tone: .waiting)
            } else if evidence.backgroundEligible {
                switch evidence.scan.result {
                case .error: HTag("Scan failed", tone: .danger)
                case .partial: HTag("Partial scan", tone: .waiting)
                case .unknown: HTag("Scan result unknown", tone: .waiting)
                case .never: HTag("Waiting for a scan")
                case .success: HTag("Recent scan", tone: .ok)
                }
            }
        }
    }

    private func summary(_ evidence: AwarenessStatus.Evidence, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(stale ? "Last known activity as of \(stamp(evidence.asOf))" : "Activity as of \(stamp(evidence.asOf))")
                .foregroundStyle(theme.ink2)
            row("Last folder scan", scanDescription(evidence.scan))
            row("File changes kept", retained(evidence.files))
            row("Saved chat activity records", retained(evidence.chats))
            let attempt = evidence.reflectionAttemptedAt.map { "Last attempt \(stamp($0))" } ?? "No attempt recorded"
            let reflection = evidence.reflectionEnabled ? (evidence.backgroundEligible ? "Enabled" : "Inactive") : "Off"
            row("Reflection", "\(reflection) · \(attempt)")
            row("Memories awaiting confirmation", retained(evidence.pendingMemories))
            row("Confirmed Awareness memories", evidence.confirmedMemories.formatted())
            if !stale && evidence.backgroundEligible && evidence.reflectionEnabled && evidence.reflectionAttemptedAt == nil {
                Text("Reflection needs at least 15 recent file changes, a model available for background work and a token budget. It waits six hours between attempts.")
                    .foregroundStyle(theme.ink2)
            }
            if !stale && (evidence.pendingMemories.count > 0 || evidence.confirmedMemories > 0) {
                let memory = TourLink.page(.memory)
                if !model.showsSetup && memory.unavailableReason(in: model) == nil {
                    Button("Review in Memory") {
                        memory.open(on: model, settings: {}, window: { openWindow(id: $0) })
                    }
                    .buttonStyle(HButtonStyle(.link))
                } else {
                    Text("Open Memory to review these suggestions.").foregroundStyle(theme.ink2)
                }
            }
        }
        .font(HeronFont.callout).foregroundStyle(theme.ink).monospacedDigit()
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) { Text(value).multilineTextAlignment(.trailing) }
            .accessibilityElement(children: .combine)
    }

    private func retained(_ records: AwarenessStatus.Retained) -> String {
        guard let last = records.lastAt else { return "0" }
        return "\(records.count.formatted()) · Latest \(stamp(last))"
    }

    private func stamp(_ seconds: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .shortened)
    }

    private func scanDescription(_ scan: AwarenessStatus.Scan) -> String {
        guard let when = scan.attemptedAt else { return "No scan recorded" }
        let outcome = switch scan.result {
        case .never: "No scan recorded"
        case .unknown: "Result unknown"
        case .error: "Failed"
        case .success: "Complete"
        case .partial: "Partial"
        }
        let recorded = scan.recorded.map { " · \($0.formatted()) new" } ?? ""
        return "\(outcome)\(recorded) · \(stamp(when))"
    }
}
