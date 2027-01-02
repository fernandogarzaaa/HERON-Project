import AppKit
import HeronCore
import SwiftUI

struct LibraryDetails: View {
    let status: LibraryStatus
    let store: LibraryStore
    let agentName: String
    let draftIssue: String?
    let openSessions: (() -> Void)?
    let draft: @MainActor (String) -> Bool
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            if status.enabled {
                HStack(alignment: .top, spacing: Spacing.s3) {
                    metric(status.roots, "Available locations")
                    metric(status.unreadable, "Failed reads")
                    metric(status.omitted, "Excluded or unavailable")
                    metric(status.cloudOnly, "Cloud-only items")
                }
                .padding(Spacing.s3)
                .background(theme.raised, in: RoundedRectangle(cornerRadius: Radius.control))
                if let finished = status.finishedAt, status.state != .scanning {
                    Text("Scan ended \(libraryDate(finished)). Counts reflect the last reported scan.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2)
                } else if let started = status.startedAt {
                    Text("Scan started \(libraryDate(started)). Counts may change as files are read.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            }
            if status.sources.isEmpty {
                Text("No source status was reported.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            ForEach(Array(status.sources.enumerated()), id: \.offset) { index, source in
                if index > 0 { RowDivider() }
                sourceRow(source)
            }
            if draftIssue == nil, let problem = store.draftProblem {
                Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func metric(_ count: Int, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(count.formatted()).font(HeronFont.title3).monospacedDigit().foregroundStyle(theme.ink)
            Text(title).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func sourceRow(_ source: LibrarySourceStatus) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            Image(systemName: LibrarySource(rawValue: source.id)?.symbol ?? "square.grid.2x2")
                .foregroundStyle(theme.ink2).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                HStack(spacing: Spacing.s2) {
                    Text(verbatim: source.id == "email" ? LibrarySource.email.label : source.name)
                        .font(HeronFont.subLabel).foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    sourceTag(source.state)
                }
                if !source.detail.isEmpty {
                    Text(verbatim: source.detail).font(HeronFont.callout).foregroundStyle(theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if source.canAskInChat {
                    let guidance = draftIssue ?? "Enter a query above to draft a new chat with \(agentName). You decide whether to send it."
                    Text(verbatim: status.enabled ? guidance : "This app answers only when you ask in chat.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                } else if source.count != nil || source.updatedAt != nil {
                    Text([source.count.map { countPhrase($0, "item") }, source.updatedAt.map { "Updated \(libraryDate($0))" }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(HeronFont.foot).foregroundStyle(theme.ink2).monospacedDigit()
                }
            }
            Spacer(minLength: Spacing.s1)
            if source.id == "history" {
                Button("AI sessions") { openSessions?() }
                    .buttonStyle(HButtonStyle(.secondary)).disabled(openSessions == nil)
                    .accessibilityLabel("Open AI sessions")
            } else if status.enabled && source.canAskInChat {
                let hint = draftIssue ?? "Open a new draft using only this query and the app name. Nothing is sent."
                Button(store.drafting == source.id ? "Checking access…" : "Review in chat") { store.prepareDraft(for: source, using: draft) }
                    .buttonStyle(HButtonStyle(.secondary))
                    .disabled(draftIssue != nil || store.drafting != nil || LibraryQuery(store.query) == nil)
                    .accessibilityLabel(Text(verbatim: "Review a new chat draft for \(source.name)"))
                    .accessibilityHint(Text(verbatim: hint))
                    .help(hint)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func sourceTag(_ value: LibrarySourceStatus.State) -> HTag {
        switch value {
        case .indexed: HTag("Indexed", tone: .ok)
        case .ready: HTag("Ready", tone: .ok)
        case .off: HTag("Off")
        case .partial: HTag("Partial", tone: .waiting)
        case .needsSignIn: HTag("Needs sign-in", tone: .waiting)
        case .unavailable: HTag("Unavailable", tone: .waiting)
        case .onRequest: HTag("On request", tone: .outside)
        case .unknown: HTag("Unknown", tone: .waiting)
        }
    }
}

struct LibraryResultsView: View {
    let page: LibraryResults
    let openSessions: ((LibraryMatch?) -> Void)?
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            RowDivider()
            if page.matches.isEmpty && page.issues.isEmpty {
                Text("No matches found.")
                    .foregroundStyle(theme.ink)
            } else if !page.matches.isEmpty {
                Text("\(countPhrase(page.matches.count, "match", "matches")) shown")
                    .font(HeronFont.subLabel).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            }
            if page.limited {
                Text("Results are limited. Try a more specific query or choose a source.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            ForEach(Array(page.issues.enumerated()), id: \.offset) { _, issue in
                Label { Text(verbatim: issue) } icon: { Image(systemName: "exclamationmark.triangle") }
                    .font(HeronFont.callout).foregroundStyle(theme.waiting)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(page.matches.enumerated()), id: \.offset) { index, match in
                if index > 0 { RowDivider() }
                LibraryResultRow(match: match, openSessions: openSessions)
            }
        }
    }
}

struct LibraryResultRow: View {
    let match: LibraryMatch
    let openSessions: ((LibraryMatch?) -> Void)?
    @Environment(\.heronTheme) private var theme
    @State private var copied = false

    var copyLabel: String {
        switch match.kind {
        case .file, .folder, .document: "Copy location"
        case .history, .email, .calendar, .chat: "Copy source"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            Image(systemName: match.kind.symbol).foregroundStyle(theme.accent)
                .frame(width: 26, height: 26)
                .background(theme.accentSoft, in: RoundedRectangle(cornerRadius: Radius.control))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                HStack {
                    Text(verbatim: match.title).font(HeronFont.body.weight(.medium)).foregroundStyle(theme.ink)
                        .lineLimit(2).textSelection(.enabled)
                    Spacer(minLength: Spacing.s1)
                    HTag(match.kind.label)
                }
                if !match.excerpt.isEmpty {
                    Text(verbatim: match.excerpt).font(HeronFont.callout).foregroundStyle(theme.ink)
                        .lineLimit(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if !match.location.isEmpty {
                    Text(verbatim: match.location).font(HeronFont.callout).foregroundStyle(theme.ink2)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        .help(Text(verbatim: match.location))
                }
                HStack(spacing: Spacing.s3) {
                    if let updated = match.updatedAt {
                        Text(libraryDate(updated)).font(HeronFont.foot).foregroundStyle(theme.ink2)
                    }
                    Spacer(minLength: Spacing.s1)
                    if match.kind == .history {
                        Button("Show in Coding tools") { openSessions?(match) }
                            .buttonStyle(HButtonStyle(.link)).disabled(openSessions == nil)
                            .accessibilityLabel(Text(verbatim: "Show \(match.title) in Coding tools"))
                    }
                    if !match.location.isEmpty {
                        Button {
                            NSPasteboard.general.clearContents()
                            copied = NSPasteboard.general.setString(match.location, forType: .string)
                        } label: {
                            Label(copied ? "Copied" : copyLabel, systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(HButtonStyle(.link))
                        .accessibilityLabel(Text(verbatim: copied ? "Copied" : "\(copyLabel) for \(match.title)"))
                        .task(id: copied) {
                            guard copied else { return }
                            do { try await Task.sleep(for: .seconds(2)) } catch { return }
                            copied = false
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private func libraryDate(_ seconds: Int) -> String {
    Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .shortened)
}

private extension LibrarySource {
    var symbol: String {
        switch self {
        case .all: "magnifyingglass"
        case .mac: "desktopcomputer"
        case .email: "envelope"
        case .calendar: "calendar"
        case .documents: "folder"
        case .history: "rectangle.stack"
        case .chats: "bubble.left"
        }
    }
}

private extension LibraryMatch.Kind {
    var label: String {
        switch self {
        case .file: "File"
        case .folder: "Folder"
        case .document: "Selected folder"
        case .email: LibrarySource.email.label
        case .calendar: "Calendar"
        case .history: "AI session"
        case .chat: "Heron chat"
        }
    }

    var symbol: String {
        switch self {
        case .file, .document: "doc.text"
        case .folder: "folder"
        case .email: LibrarySource.email.symbol
        case .calendar: LibrarySource.calendar.symbol
        case .history: LibrarySource.history.symbol
        case .chat: LibrarySource.chats.symbol
        }
    }
}
