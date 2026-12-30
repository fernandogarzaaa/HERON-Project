import SwiftUI
import HeronCore

struct AwarenessPanel: View {
    let model: AppModel
    private var store: SettingsStore { model.settings }
    @Environment(\.scenePhase) private var phase
    @Environment(\.heronTheme) private var theme
    @State private var confirmsClear = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { clock in
            let stale = store.awarenessIsStale(at: clock.date)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                HStack {
                    if let status = store.awarenessStatus {
                        Toggle("Awareness", isOn: Binding(get: { status.enabled }, set: { value in
                            Task {
                                await store.setAwareness(value)
                                await model.offers.load()
                            }
                        }))
                        .disabled(store.awarenessBusy || model.offers.saving || stale)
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
                        .disabled(store.awarenessBusy)
                }
                Text("When Awareness is on, \(model.agentName) records file names and change times in your working folder, plus activity times for saved chats. If Reflection is enabled, it can resume sending file names to the model. Suggestions from selected sources work independently of Awareness.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                if let issue = store.awarenessIssue {
                    Text(issue).font(HeronFont.callout).foregroundStyle(theme.danger)
                }
                if let status = store.awarenessStatus {
                    if let evidence = status.evidence {
                        summary(evidence, stale: stale)
                        Button("Clear Awareness activity…") { confirmsClear = true }
                            .buttonStyle(HButtonStyle(.danger))
                            .disabled(stale || store.awarenessBusy)
                    } else {
                        Text("This core only reports the switch setting. Update Heron to see and clear Awareness activity.")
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
                if !confirmsClear && !model.offers.saving { await store.refreshAwareness() }
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .confirmationDialog("Clear Awareness activity?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Clear activity and memories", role: .destructive) { Task { await store.clearAwareness() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes file and chat activity records and all memories from Awareness, including confirmed ones. Your files, conversations and other memories stay. If Awareness is on, new activity can be recorded. This can't be undone.")
        }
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
