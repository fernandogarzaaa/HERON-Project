import SwiftUI
import HeronCore

/// Context pressure, the session chain, and the feedback loop, shown while a persistent run is live.
struct OrganismContinuityBar: View {
    @Bindable var store: OrganismStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s3) {
                ContextPressureMeter(utilization: store.continuity.utilization, threshold: store.continuity.threshold)
                Text(store.continuity.pressureLabel)
                    .font(HeronFont.caption)
                    .foregroundStyle(theme.ink2)
                Spacer(minLength: Spacing.s2)
                let runID = store.continuity.runID
                let paused = store.continuity.isPaused
                FeedbackLoopStatus(iteration: store.continuity.iteration, verdict: store.continuity.verdict,
                                   paused: paused, canChange: store.continuity.canChangeStatus) {
                    Task {
                        guard store.continuity.runID == runID else { return }
                        if paused { await store.resume() } else { await store.pause() }
                    }
                }
                .disabled(store.isChanging)
            }
            if let error = store.commandError {
                Text(error).font(HeronFont.caption).foregroundStyle(theme.danger)
            }
            if !store.continuity.handoffs.isEmpty {
                SessionHandoffBanner(chain: store.continuity.chainLabel, reason: store.continuity.lastReason,
                                     expanded: store.continuity.expanded, tainted: store.continuity.handoffs.last?.tainted ?? false,
                                     summary: store.continuity.handoffs.last.map { "\($0.fromSession) → \($0.toSession)" } ?? "",
                                     toggle: { store.toggleCapsule() })
            }
        }
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, Spacing.s3)
        .background(theme.surface)
    }
}

struct ContextPressureMeter: View {
    var utilization: Double
    var threshold: Double
    @Environment(\.heronTheme) private var theme

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(theme.hairline)
                Capsule().fill(utilization >= threshold ? theme.waiting : theme.accent)
                    .frame(width: max(0, min(1, utilization)) * width)
                Rectangle()
                    .fill(theme.ink3)
                    .frame(width: 1)
                    .offset(x: max(0, min(1, threshold)) * width)
            }
        }
        .frame(width: 72, height: 6)
        .accessibilityLabel("Context pressure")
        .accessibilityValue(Text("\(Int((utilization * 100).rounded())) percent"))
    }
}

struct SessionHandoffBanner: View {
    var chain: String
    var reason: String
    var expanded: Bool
    var tainted: Bool
    var summary: String
    var toggle: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Button(action: toggle) {
                HStack(spacing: Spacing.s2) {
                    Image(systemName: "arrow.triangle.branch")
                    Text(chain.isEmpty ? "Session handoff" : chain)
                        .font(HeronFont.caption.weight(.semibold))
                    if tainted {
                        Text("Outside")
                            .font(HeronFont.caption.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(theme.outsideSoft))
                            .foregroundStyle(theme.outside)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(HeronFont.caption)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.ink)
            if expanded {
                Text(reason.isEmpty ? "Handed off" : reason)
                    .font(HeronFont.caption)
                    .foregroundStyle(theme.ink2)
                if !summary.isEmpty {
                    Text(summary)
                        .font(HeronFont.caption)
                        .foregroundStyle(theme.ink3)
                        .textSelection(.enabled)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Session handoff")
        .accessibilityValue(Text(chain))
    }
}

struct FeedbackLoopStatus: View {
    var iteration: Int
    var verdict: String
    var paused: Bool
    var canChange: Bool
    var change: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(spacing: Spacing.s2) {
            Circle()
                .fill(verdict == "error" ? theme.danger : verdict == "success" ? theme.ok : theme.waiting)
                .frame(width: 8, height: 8)
            Text(iteration == 0 ? "Feedback" : "Loop \(iteration)")
                .font(HeronFont.caption)
                .foregroundStyle(theme.ink)
            if !verdict.isEmpty {
                Text(verdict)
                    .font(HeronFont.caption)
                    .foregroundStyle(theme.ink3)
            }
            if canChange {
                Button(paused ? "Resume" : "Pause", action: change)
                    .font(HeronFont.caption.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.accent)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
