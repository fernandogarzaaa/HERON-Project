import SwiftUI
import HeronText
import HeronCore
import HeronInspector

struct JobModelPrivacy: View {
    let client: any CoreClientProtocol
    let schedule: Int?
    @Binding var selection: JobModelPolicy
    @Binding var review: JobModelReview?
    @Environment(\.heronTheme) private var theme
    @State private var error: String?
    @State private var reload = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if let review {
                HPicker("AI privacy", selection: $selection) {
                    Text(JobModelPolicy.configured.title).tag(JobModelPolicy.configured)
                    Text(JobModelPolicy.localOnly.title).tag(JobModelPolicy.localOnly)
                    Text(JobModelPolicy.zeroRetention.title).tag(JobModelPolicy.zeroRetention)
                    if selection == .unavailable {
                        Text(JobModelPolicy.unavailable.title).tag(JobModelPolicy.unavailable)
                    }
                }
                Text(explanation).foregroundStyle(theme.ink2)
                Text("Covers model requests, retries and follow-ups. Tool and network permissions are separate.")
                    .foregroundStyle(theme.ink3)
                destinations(review)
            } else if let error {
                Text(error).foregroundStyle(theme.danger)
                Button("Check again") { reload += 1 }.buttonStyle(HButtonStyle(.secondary))
            } else {
                ProgressView("Checking AI destinations…").controlSize(.small)
            }
        }
        .font(HeronFont.callout)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: reload) {
            error = nil
            do {
                let fresh = try await client.jobModelReview(schedule: schedule)
                try Task.checkCancellation()
                selection = fresh.policy
                review = fresh
            } catch {
                if !Task.isCancelled { self.error = "Could not check AI destinations. " + describe(error) }
            }
        }
    }

    private var explanation: String {
        switch selection {
        case .configured: return "Your existing routing rules apply. Providers can keep data under their own terms."
        case .localOnly: return "Send model requests only to a service on this Mac. Check whether the service itself forwards requests."
        case .zeroRetention: return "Stop before sending unless zero retention is verified for the account, endpoint and request."
        case .unavailable: return "Model requests are blocked until you save a valid setting."
        }
    }

    @ViewBuilder private func destinations(_ report: JobModelReview) -> some View {
        let policy = selection.combined(with: report.inherited)
        if policy != selection {
            Label("Earlier job data also requires \(policy.title).", systemImage: "lock.shield")
                .foregroundStyle(theme.waiting)
        }
        if !report.destinations.contains(where: { $0.allows(policy) }) {
            Label("This setting blocks all listed models. A step that needs AI will stop before sending.", systemImage: "hand.raised")
                .foregroundStyle(theme.waiting)
        }
        ForEach(Array(report.destinations.enumerated()), id: \.offset) { _, row in
            if let change = row.change {
                ModelChangeNotice(change)
            }
        }
        DisclosureGroup("Review possible AI destinations") {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                Text("The list includes configured alternatives. Each destination is checked again before sending.")
                    .foregroundStyle(theme.ink2)
                ForEach(Array(report.destinations.enumerated()), id: \.offset) { _, row in
                    let allowed = row.allows(policy)
                    HStack(alignment: .top, spacing: Spacing.s2) {
                        Image(systemName: allowed ? "circle" : "lock.fill").accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: row.model.map { "\(row.name) · \($0)" } ?? row.name)
                                .font(HeronFont.callout.weight(.semibold)).foregroundStyle(theme.ink)
                            Text("\(allowed ? "Allowed by this setting" : "Blocked") · \(row.retentionText)")
                                .foregroundStyle(theme.ink2)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Spacing.s2)
        }
    }
}

struct ScheduleModelPrivacy: View {
    let schedule: ScheduleItem
    let schedules: SchedulesStore
    @State private var editing = false

    var body: some View {
        Button {
            editing = true
        } label: {
            Label(schedule.modelPolicy.map { "AI privacy · \($0.title)" } ?? "Review AI privacy", systemImage: "lock.shield")
                .font(HeronFont.callout)
        }
        .buttonStyle(.link)
        .sheet(isPresented: $editing) {
            SchedulePrivacySheet(schedule: schedule, schedules: schedules)
        }
    }
}

private struct SchedulePrivacySheet: View {
    let schedule: ScheduleItem
    let schedules: SchedulesStore
    @Environment(\.heronTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var selection: JobModelPolicy = .unavailable
    @State private var review: JobModelReview?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text(verbatim: schedule.name).font(HeronFont.title2).foregroundStyle(theme.ink)
            HScroll {
                JobModelPrivacy(client: schedules.client, schedule: schedule.id, selection: $selection, review: $review)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(saving)
            }
            Text("Changes apply to future runs. Each conversation keeps the limits it started with.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2)
            if let error { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger) }
            HStack(spacing: Spacing.s2) {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction).disabled(saving)
                Button("Save setting") { save() }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(saving || review == nil || selection == .unavailable || selection == review?.policy)
            }
        }
        .padding(Spacing.s6)
        .frame(width: 530, height: 435)
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        guard !saving, let review, selection != .unavailable else { return }
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await schedules.client.setJobModelPolicy(schedule: schedule.id, expected: review.policy, policy: selection)
                await schedules.load()
                dismiss()
            } catch {
                self.error = describe(error)
            }
        }
    }
}
