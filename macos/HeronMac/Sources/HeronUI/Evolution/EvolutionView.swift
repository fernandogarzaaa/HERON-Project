import SwiftUI
import HeronCore

/// Sensed limitations, the candidates Heron drafted from them, and the upgrades that landed or rolled back.
struct EvolutionView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    private var store: EvolutionStore { model.evolution }

    var body: some View {
        ScreenScaffold(loading: store.loadState.isLoading, failure: store.loadState.failureText,
                       isEmpty: store.signals.isEmpty && store.candidates.isEmpty && store.history.isEmpty,
                       empty: EmptyStateView(title: "Nothing to evolve yet", text: "When Heron hits a limit it can't get past, it shows up here with a diagnosis. You accept it on this Mac.")) {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                if !store.progress.isEmpty {
                    Text(store.progress).font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                if let error = store.actionError {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                section("Sensed limitations") { signals }
                section("Evolution candidates") { candidates }
                section("History") { history }
            }
        }
        .task { await store.load() }
    }

    private var signals: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            if store.signals.isEmpty {
                Text("No limitations sensed.").foregroundStyle(theme.ink3)
            }
            ForEach(store.signals) { signal in
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    HStack {
                        Text(signal.summary).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Spacing.s2)
                        Text("×\(signal.count)").font(HeronFont.sub).monospacedDigit().foregroundStyle(theme.ink3)
                    }
                    Text("\(signal.kind) · \(signal.location)").font(HeronFont.sub).foregroundStyle(theme.ink3)
                    if signal.originTainted { badge("Outside content", color: theme.outside, soft: theme.outsideSoft) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .heronCard()
            }
        }
    }

    private var candidates: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            if store.candidates.isEmpty {
                Text("No candidates yet.").foregroundStyle(theme.ink3)
            }
            ForEach(store.candidates) { candidate in
                candidateCard(candidate)
            }
        }
    }

    private func candidateCard(_ candidate: EvolutionCandidate) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(alignment: .firstTextBaseline) {
                Text(candidate.title).font(HeronFont.title3).foregroundStyle(theme.ink)
                Spacer(minLength: Spacing.s2)
                badge(candidate.fence.title, color: candidate.fence.allowsAccept ? theme.ok : theme.danger, soft: candidate.fence.allowsAccept ? theme.okSoft : theme.dangerSoft)
            }
            Text(candidate.diagnosis).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if candidate.researchTainted {
                badge("Research is outside content", color: theme.outside, soft: theme.outsideSoft)
            }
            if !candidate.references.isEmpty {
                Text("Sources & references").font(HeronFont.subLabel).foregroundStyle(theme.ink)
                ForEach(candidate.references) { reference in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(reference.title).foregroundStyle(theme.ink)
                        Text(reference.url).font(HeronFont.sub).foregroundStyle(theme.accent).textSelection(.enabled)
                        if !reference.summary.isEmpty {
                            Text(reference.summary).font(HeronFont.sub).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if !candidate.regressionTestSummary.isEmpty {
                Text(candidate.regressionTestSummary).font(HeronFont.sub).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
            DiffBlock(diff: candidate.diffPatch)
            HStack(spacing: Spacing.s2) {
                if candidate.isReady {
                    Button("Accept & Upgrade") { Task { await store.accept(candidate) } }
                        .buttonStyle(HButtonStyle(.primary))
                        .accessibilityLabel("Accept and upgrade \(candidate.title)")
                }
                Button("Reject") { Task { await store.reject(candidate) } }
                    .buttonStyle(HButtonStyle(.secondary))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heronCard()
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            if store.history.isEmpty {
                Text("No upgrades yet.").foregroundStyle(theme.ink3)
            }
            ForEach(store.history) { item in
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text(item.title).foregroundStyle(theme.ink)
                    Text(item.status).font(HeronFont.sub).foregroundStyle(item.status == "RolledBack" ? theme.danger : theme.ink3)
                    if !item.rollbackReason.isEmpty {
                        Text(item.rollbackReason).font(HeronFont.sub).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .heronCard()
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text(title).font(HeronFont.title3).foregroundStyle(theme.ink)
            content()
        }
    }

    private func badge(_ text: String, color: Color, soft: Color) -> some View {
        Text(text).font(HeronFont.subLabel).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(soft))
    }
}

/// A unified diff, added lines in the ok colour and removed lines in the danger colour.
struct DiffBlock: View {
    let diff: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                Text(String(line))
                    .font(HeronFont.foot.monospaced())
                    .foregroundStyle(color(String(line)))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(Spacing.s2)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
        .accessibilityLabel("Proposed diff")
    }

    private func color(_ line: String) -> Color {
        if line.hasPrefix("+"), !line.hasPrefix("+++") { return theme.ok }
        if line.hasPrefix("-"), !line.hasPrefix("---") { return theme.danger }
        return theme.ink3
    }
}
