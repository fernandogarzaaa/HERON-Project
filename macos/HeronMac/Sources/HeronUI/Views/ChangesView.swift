import HeronCore
import SwiftUI

/// Everything Heron changed, by day and by job, with Undo on what can be taken back. It needs only
/// its store, so it doesn't matter which screen holds it.
struct ChangesTimeline: View {
    @Bindable var store: ChangesStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s3) {
                Toggle("Only what can be undone", isOn: $store.onlyUndoable).toggleStyle(.checkbox)
                if store.run != nil {
                    Button("Show every job") { store.run = nil }.buttonStyle(HButtonStyle(.link))
                }
                Spacer()
                Text("The last 30 days").font(HeronFont.sub).foregroundStyle(theme.ink3)
            }
            .padding(.horizontal, Spacing.s6).padding(.vertical, Spacing.s2)
            ScreenScaffold(loading: store.loadState.isLoading, failure: store.changes.isEmpty ? store.loadState.failureText : nil,
                           isEmpty: store.changes.isEmpty && store.next == nil, empty: emptyState) {
                VStack(alignment: .leading, spacing: Spacing.s4) {
                    ForEach(store.days()) { day in
                        VStack(alignment: .leading, spacing: Spacing.s2) {
                            SectionLabel(Self.dayTitle(day.id))
                            ForEach(day.jobs) { job($0) }
                        }
                    }
                    if let failure = store.loadState.failureText {
                        Text(failure).font(HeronFont.sub).foregroundStyle(theme.danger)
                    }
                    if store.next != nil {
                        Button("Show older changes") { Task { await store.loadOlder() } }.buttonStyle(HButtonStyle(.secondary))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: store.onlyUndoable) { Task { await store.load() } }
        .onChange(of: store.run) { Task { await store.load() } }
        .modifier(UndoSheetHost(store: store))
    }

    private var emptyState: EmptyStateView {
        store.onlyUndoable
            ? EmptyStateView(title: "Nothing to undo", text: "Nothing Heron changed can be taken back right now.")
            : EmptyStateView(title: "No changes yet", text: "Files, tasks, reminders and anything else Heron changes are listed here, with Undo on what can be taken back.")
    }

    private func job(_ job: ChangesStore.Job) -> some View {
        RowGroup {
            HStack(spacing: Spacing.s3) {
                Text(job.title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: Spacing.s2)
                if job.offersUndoAll {
                    Button("Undo all…") { store.askAll(job) }.buttonStyle(HButtonStyle(.secondary))
                        .accessibilityLabel("Undo all in \(job.title)")
                }
            }
            .padding(.horizontal, Spacing.s4).padding(.vertical, Spacing.s2)
            ForEach(job.changes) { change in
                RowDivider()
                ChangeRowView(change: change) { Task { await store.ask(change) } }
            }
        }
    }

    static func dayTitle(_ day: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
        return Fmt.format("EEEE d MMMM", day)
    }
}

/// One change. Other screens that list what a job did use this same row, with ``UndoSheetHost`` around them.
struct ChangeRowView: View {
    let change: HeronChange
    let undo: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: Spacing.s3) {
            Image(systemName: ChangesStore.symbol(change.kind)).foregroundStyle(theme.ink3).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(change.title).foregroundStyle(theme.ink).lineLimit(2).help(change.path ?? change.title)
                Text(Self.under(change)).font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Spacing.s2)
            if change.outside { OutsideContentChip() }
            switch change.undo {
            case .available:
                Button("Undo…", action: undo).buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Undo: \(change.title)")
            case .undone:
                HTag("Undone", tone: .neutral)
            case .blocked, .never:
                EmptyView()
            }
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 8)
    }

    static func under(_ change: HeronChange) -> String {
        var parts = [Fmt.time(change.date)]
        if !change.finished { parts.append("Stopped before it finished") }
        if change.undo == .blocked || change.undo == .never, let why = change.why { parts.append(why) }
        return parts.joined(separator: ". ")
    }
}

/// Shows the undo question over whatever it is attached to.
struct UndoSheetHost: ViewModifier {
    let store: ChangesStore

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { store.asking != nil }, set: { if !$0 { store.close() } })) { UndoSheet(store: store) }
    }
}

struct UndoSheet: View {
    let store: ChangesStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(title).font(HeronFont.title3).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.s3) { detail }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 420)
            if let failure = store.failure {
                Text(failure).font(HeronFont.sub).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if store.outcome == nil {
                    Button("Keep it") { store.close() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                    Button(store.asking?.job == nil ? "Undo this change" : "Undo all") { Task { await store.confirm() } }
                        .buttonStyle(HButtonStyle(.primary)).disabled(!store.canConfirm)
                } else {
                    Button("Done") { store.close() }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
                }
            }
            .disabled(store.working)
        }
        .padding(Spacing.s5)
        .frame(width: 560)
    }

    private var title: String {
        guard let asking = store.asking else { return "" }
        if let job = asking.job { return "Undo what Heron did in “\(job)”?" }
        return "Undo “\(asking.changes.first?.title ?? "")”?"
    }

    @ViewBuilder private var detail: some View {
        if let outcome = store.outcome {
            Text(outcome).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
        } else if store.asking?.job != nil {
            Text("Newest first. Anything changed since is left alone.").foregroundStyle(theme.ink2)
            ForEach(store.asking?.changes ?? []) { Text($0.title).foregroundStyle(theme.ink) }
        } else if let preview = store.preview {
            Text(preview.text).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            ForEach(preview.files) { RunDiffCard(diff: $0) }
        } else if store.failure == nil {
            Text("Looking at what would change…").foregroundStyle(theme.ink3)
        }
    }
}
