import SwiftUI
import HeronText
import AppKit
import UniformTypeIdentifiers
import HeronCore

/// Everything the bots made and keep, as cards, and the reader for the one that is open.
struct ArtifactsView: View {
    @Bindable var model: AppModel
    @State private var deleting: Artifact?
    @Environment(\.heronTheme) private var theme

    private var store: ArtifactsStore { model.artifacts }

    var body: some View {
        Group {
            if let open = store.opened { ArtifactReader(model: model, reading: open, delete: { deleting = $0 }) } else { list }
        }
        .confirmationDialog(deleting.map { "Delete “\($0.title)”?" } ?? "Delete this?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let a = deleting { Task { await store.delete(a.id) } }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("This deletes it with all its versions. It can't be undone.") }
    }

    private var list: some View {
        ScreenScaffold(loading: store.loadState.isLoading, failure: store.loadState.failureText, isEmpty: store.artifacts.isEmpty,
                       empty: EmptyStateView(title: "Nothing made yet",
                                             text: "Ask for a document, a tracker or a page. What the bots make is kept here, with its earlier versions.",
                                             actionTitle: "Start a conversation") { model.newConversation() }) {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                HStack(spacing: Spacing.s2) {
                    filter("All", nil)
                    ForEach([Artifact.Kind.document, .tracker, .page], id: \.self) { filter($0.plural, $0) }
                    Spacer()
                    TextField("Search", text: Bindable(store).search).textFieldStyle(.roundedBorder).frame(maxWidth: 220).accessibilityLabel("Search what was made")
                }
                if let error = store.listError { Text(error).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
                let pinned = store.shown.filter(\.pinned), rest = store.shown.filter { !$0.pinned }
                if store.shown.isEmpty {
                    Text("Nothing matches.").foregroundStyle(theme.ink3)
                } else if pinned.isEmpty {
                    grid(rest)
                } else {
                    SectionLabel("Pinned")
                    grid(pinned)
                    if !rest.isEmpty { SectionLabel("Everything else"); grid(rest) }
                }
            }
        }
    }

    private func grid(_ artifacts: [Artifact]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: HeronText.room(220), maximum: HeronText.room(220)), spacing: Spacing.s4)], alignment: .leading, spacing: Spacing.s5) {
            ForEach(artifacts) { card($0) }
        }
    }

    private func filter(_ title: String, _ kind: Artifact.Kind?) -> some View {
        Button { store.kind = kind } label: {
            Text(title).font(HeronFont.sub).foregroundStyle(store.kind == kind ? theme.accent : theme.ink2)
                .padding(.horizontal, Spacing.s3).padding(.vertical, 5)
                .background(Capsule().fill(store.kind == kind ? theme.accentSoft : theme.raised))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(store.kind == kind ? .isSelected : [])
    }

    private func card(_ a: Artifact) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            ArtifactCard(artifact: a, size: CGSize(width: HeronText.room(220), height: HeronText.room(160))) { Task { await model.openArtifact(a.id) } }
            HStack(spacing: Spacing.s1) {
                if a.pinned { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
                Text(a.agent.map { "By \($0)" } ?? a.kind.title).lineLimit(1)
            }
            .font(HeronFont.foot).foregroundStyle(theme.ink3).padding(.leading, Spacing.s1)
        }
        .contextMenu {
            Button(a.pinned ? "Unpin" : "Pin") { Task { await store.setPinned(a.id, !a.pinned) } }
            Divider()
            Button("Delete…", role: .destructive) { deleting = a }
        }
    }
}

/// One artifact: what it says, its versions, and what the owner can do with it.
private struct ArtifactReader: View {
    @Bindable var model: AppModel
    let reading: ArtifactReading
    let delete: (Artifact) -> Void
    @State private var link: ArtifactLink?
    @State private var renaming = false
    @State private var name = ""
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener

    private var store: ArtifactsStore { model.artifacts }
    private var artifact: Artifact { reading.artifact }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, Spacing.s6).padding(.vertical, Spacing.s4)
            Rectangle().fill(theme.hairline).frame(height: 1)
            notes
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(item: $link) { asked in ArtifactLinkQuestion(link: asked, close: { link = nil }, open: { opener.open(asked.url); link = nil }) }
        .alert("Rename", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Rename") { Task { await store.rename(to: name) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Top

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s2) {
                Button { Task { if fromProject == nil { await store.close() } else { await model.backToProject() } } } label: {
                    Label(fromProject?.name ?? Destination.artifacts.title, systemImage: "chevron.left").lineLimit(1)
                }
                .buttonStyle(.plain).foregroundStyle(theme.accent)
                Spacer()
                actions
            }
            Text(reading.shownTitle).font(HeronFont.title).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: Spacing.s2) {
                Text(line).font(HeronFont.sub).foregroundStyle(theme.ink2)
                if artifact.outside {
                    HTag("Uses outside content", tone: .outside, symbol: "globe").help("It was written in a conversation that had read a web page, an email or a file from outside.")
                }
                if artifact.secret { HTag("May hold a password or key", symbol: "key") }
            }
        }
    }

    private var fromProject: ProjectInfo? { model.projects.leadsBack }
    /// The project this is the one page of.
    private var puttingTogether: Int? {
        guard let page = model.projects.page, page.project.id == fromProject?.id, page.together?.artifactId == artifact.id else { return nil }
        return page.project.id
    }

    private var line: String {
        let when = "updated \(Fmt.relative(artifact.updated))"
        return [artifact.agent.map { "\(artifact.kind.title) by \($0)" } ?? artifact.kind.title, when].joined(separator: ", ")
    }

    @ViewBuilder private var actions: some View {
        if store.draft != nil {
            Button("Cancel") { store.cancelEditing() }.buttonStyle(HButtonStyle(.secondary)).disabled(store.isSaving)
            Button("Save") { Task { await store.saveDocument() } }.buttonStyle(HButtonStyle(.primary)).disabled(store.isSaving)
        } else {
            if let project = puttingTogether {
                Button("Update") { Task { await model.putTogether(project) } }.buttonStyle(HButtonStyle(.secondary)).help("Look through the project again and bring this page up to date")
            }
            if artifact.kind == .document { Button("Edit") { store.beginEditing() }.buttonStyle(HButtonStyle(.secondary)).disabled(!store.canEdit) }
            Button("Ask for a change") { Task { await model.askToChange(artifact) } }.buttonStyle(HButtonStyle(.secondary))
            Button { Task { await store.setPinned(artifact.id, !artifact.pinned) } } label: {
                Image(systemName: artifact.pinned ? "pin.fill" : "pin")
            }
            .buttonStyle(HButtonStyle(.secondary)).help(artifact.pinned ? "Unpin" : "Keep it first in the list").accessibilityLabel(artifact.pinned ? "Unpin" : "Pin")
            versions
            more
        }
    }

    private var versions: some View {
        Menu {
            ForEach(reading.versions.sorted { $0.version > $1.version }) { v in
                Button { Task { await store.show(version: v.version) } } label: {
                    let text = "Version \(v.version), \(v.byOwner ? "by you" : "by a bot"), \(Fmt.relative(v.created))"
                    if v.version == reading.shownVersion { Label(text, systemImage: "checkmark") } else { Text(text) }
                }
            }
        } label: { Label("Version \(reading.shownVersion)", systemImage: "clock.arrow.circlepath").nativeWords() }
            .fixedSize().help("Earlier versions")
    }

    private var more: some View {
        Menu {
            ForEach(ArtifactsStore.formats(for: artifact.kind), id: \.self) { format in
                Button(Self.exportTitle(format)) { Task { await export(format) } }
            }
            Divider()
            Button("Rename…") { name = reading.shownTitle; renaming = true }.disabled(!store.canEdit)
            if !(artifact.sessionTitle ?? "").isEmpty { Button("Open the conversation") { Task { await model.openConversation(artifact.sessionID) } } }
            Divider()
            Button("Delete…", role: .destructive) { delete(artifact) }
        } label: { Label("Export", systemImage: "square.and.arrow.up").nativeWords() }
            .fixedSize().help("Export, rename or delete")
    }

    static func exportTitle(_ format: String) -> String {
        switch format {
        case "docx": "Export for Word…"
        case "pdf": "Export as PDF…"
        case "md": "Export as Markdown…"
        case "csv": "Export for Excel or Numbers…"
        case "html": "Export as a web page…"
        default: "Export…"
        }
    }

    private func export(_ format: String) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ArtifactFile.name(for: reading.shownTitle, format: format)
        if let type = UTType(filenameExtension: format) { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        if artifact.outside { panel.message = "This uses content from outside. The file won't say so, so check it before you share it or give it back to Heron." }
        guard await panel.begin() == .OK, let place = panel.url, let data = await store.file(format) else { return }
        do { try ArtifactFile.write(data, to: place, marked: ArtifactFile.needsMark(artifact, format: format)) } catch { store.report(error) }
    }

    // MARK: Notes above the content

    @ViewBuilder private var notes: some View {
        if store.hasConflict {
            note("It was changed somewhere else since you opened it.", symbol: "exclamationmark.triangle") {
                Button(words: "Drop my changes and show it") { Task { await store.reload() } }
            }
        } else if let problem = store.problem {
            note(problem, symbol: "exclamationmark.triangle") { EmptyView() }
        }
        if !reading.isLatest {
            note("This is version \(reading.shownVersion). The latest is version \(artifact.version).", symbol: "clock.arrow.circlepath") {
                Button(words: "Show the latest") { Task { await store.show(version: artifact.version) } }
                Button(words: "Restore this version") { Task { await store.restoreShown() } }.disabled(store.isSaving)
            }
        }
    }

    private func note<Actions: View>(_ text: String, symbol: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: Spacing.s3) {
            Label(text, systemImage: symbol).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer()
            actions().buttonStyle(HButtonStyle(.secondary))
        }
        .padding(.horizontal, Spacing.s6).padding(.vertical, Spacing.s2).background(theme.raised)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if store.draft != nil {
            TextEditor(text: Binding(get: { store.draft ?? "" }, set: { store.draft = $0 }))
                .font(HeronFont.mono).scrollContentBackground(.hidden).padding(Spacing.s4).background(theme.surface).accessibilityLabel("Document text")
        } else {
            switch artifact.kind {
            case .document:
                HScroll {
                    ArtifactDocumentView(markdown: reading.content, title: reading.shownTitle, onLink: { link = $0 })
                        .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
                        .padding(.horizontal, Spacing.s6).padding(.vertical, Spacing.s5).frame(maxWidth: .infinity)
                }
            case .tracker where store.table != nil:
                ArtifactTableView(store: store)
            case .page:
                ArtifactPageView(html: reading.content, onLink: { number in
                    if reading.links.indices.contains(number) { link = ArtifactLink(reading.links[number]) }
                })
                // One view for each version of each page, so a view only ever loads once.
                .id("\(artifact.id)-\(reading.shownVersion)")
            case .tracker, .other:
                HScroll {
                    Text(reading.content).font(HeronFont.mono).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(Spacing.s6)
                }
            }
        }
    }
}

/// Where a link goes, before it is opened. The site stands alone, so a long address can't hide it.
private struct ArtifactLinkQuestion: View {
    let link: ArtifactLink
    let close: () -> Void
    let open: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Open this site in your browser?").font(HeronFont.title3).foregroundStyle(theme.ink)
            Text(link.host).font(HeronFont.title2).foregroundStyle(theme.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text("A bot wrote this link. Opening it sends the whole address below to the site, with anything that was put in it.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            HScroll(maxHeight: 160) {
                Text(link.shown).font(HeronFont.mono).foregroundStyle(theme.ink).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(Spacing.s3)
            }
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
            HStack {
                Spacer()
                Button("Cancel", action: close).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Open", action: open).buttonStyle(HButtonStyle(.primary))
            }
        }
        .padding(Spacing.s6).frame(width: 460)
    }
}

/// A tracker the owner can fill in. Changes are saved a moment after the last one.
private struct ArtifactTableView: View {
    let store: ArtifactsStore
    @Environment(\.heronTheme) private var theme

    private var table: ArtifactTable { store.table ?? ArtifactTable(columns: [], rows: []) }

    private static func width(_ column: ArtifactTable.Column) -> CGFloat {
        switch column.type {
        case "check": 76
        case "number": 110
        case "date": 130
        case "choice": 150
        default: 230
        }
    }

    var body: some View {
        HScroll(axes: [.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                Section {
                    ForEach(table.rows.indices, id: \.self) { row($0) }
                    if store.canEdit {
                        Button { store.addRow() } label: { Label("Add a row", systemImage: "plus") }
                            .buttonStyle(.plain).foregroundStyle(theme.accent).padding(Spacing.s3)
                    }
                } header: { head }
            }
            .padding(Spacing.s5)
        }
    }

    private var head: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(table.columns.enumerated()), id: \.offset) { _, c in
                    Text(c.name).font(HeronFont.subLabel).foregroundStyle(theme.ink2).lineLimit(2)
                        .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2).frame(width: Self.width(c), alignment: .leading)
                }
            }
            Rectangle().fill(theme.hairline).frame(height: 1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .background(theme.window)
    }

    private func row(_ r: Int) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ForEach(Array(table.columns.enumerated()), id: \.offset) { c, column in
                    cell(r, c, column).padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2).frame(width: Self.width(column), alignment: .leading)
                }
            }
            Rectangle().fill(theme.hairline).frame(height: 1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .contentShape(Rectangle())
        .contextMenu { if store.canEdit { Button("Delete row", role: .destructive) { store.removeRow(r) } } }
    }

    private func text(_ r: Int, _ c: Int) -> String {
        guard table.rows.indices.contains(r), table.rows[r].indices.contains(c) else { return "" }
        return table.rows[r][c]
    }

    @ViewBuilder private func cell(_ r: Int, _ c: Int, _ column: ArtifactTable.Column) -> some View {
        let words = Binding(get: { text(r, c) }, set: { store.setCell(row: r, column: c, to: $0) })
        let label = "\(column.name), row \(r + 1)"
        switch column.type {
        case "check":
            HCheckbox(isOn: Binding(get: { text(r, c) == "true" }, set: { store.setCell(row: r, column: c, to: $0 ? "true" : "false") }), label: "")
                .accessibilityLabel(label).disabled(!store.canEdit)
        case "choice" where store.canEdit:
            Menu {
                Button("None") { words.wrappedValue = "" }
                ForEach(column.options ?? [], id: \.self) { option in Button(option) { words.wrappedValue = option } }
            } label: { Text(text(r, c).isEmpty ? "Choose" : text(r, c)).lineLimit(1).nativeWords() }
                .menuStyle(.borderlessButton).accessibilityLabel(label).accessibilityValue(text(r, c))
        default:
            if store.canEdit {
                TextField("", text: words, axis: .vertical).textFieldStyle(.plain).foregroundStyle(theme.ink).accessibilityLabel(label)
            } else {
                Text(text(r, c)).foregroundStyle(theme.ink).textSelection(.enabled)
            }
        }
    }
}
