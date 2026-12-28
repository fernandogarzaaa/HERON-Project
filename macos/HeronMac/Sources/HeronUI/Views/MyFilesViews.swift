import SwiftUI
import AppKit
import HeronCore

/// Settings › Connections › Your files: the folders, what was left out of them and why.
struct MyFilesSheet: View {
    let onDone: () -> Void
    @State private var store: MyFilesStore
    @State private var showsCloud = false
    @State private var removing: FileFolder?
    /// Raised after every change, so the sheet follows the reading it started.
    @State private var changes = 0
    @Environment(\.heronTheme) private var theme

    init(client: any CoreClientProtocol, onDone: @escaping () -> Void) {
        _store = State(initialValue: MyFilesStore(client: client))
        self.onDone = onDone
    }

    var body: some View {
        if showsCloud {
            CloudFilesView(client: store.client) { showsCloud = false }
        } else {
            localFiles
        }
    }

    private var localFiles: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HStack {
                Text("Your files").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Search cloud files…") { showsCloud = true }
                    .buttonStyle(HButtonStyle(.secondary)).disabled(store.isWorking)
                    .help("Search OneDrive or Google Drive without adding a folder.")
            }
            Text("Heron answers from these folders and shows the passage behind each answer.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let state = store.state {
                if let progress = state.reading { reading(progress) }
                ScrollView { VStack(alignment: .leading, spacing: Spacing.s4) { folders(state); leftOut(state) } }
                    .frame(maxHeight: 320)
                Text(MyFilesStore.privacy(state)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            } else if store.error == nil {
                ProgressView().controlSize(.small)
            }
            if let error = store.error {
                Text(error).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Spacing.s2) {
                Button("Add folder…", action: chooseFolder).buttonStyle(HButtonStyle(.primary)).disabled(store.isWorking)
                Button("Look for changes") { change { await store.refresh() } }.buttonStyle(HButtonStyle(.secondary)).disabled(store.isWorking)
                if store.isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done", action: onDone).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
            }
        }
        .padding(Spacing.s6)
        .frame(width: 520, alignment: .leading)
        .background(theme.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Your files")
        .task(id: changes) { await store.watch() }
        .confirmationDialog("Stop using \(removing?.name ?? "this folder")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { folder in
            Button("Remove", role: .destructive) { change { await store.remove(folder) } }
        } message: { _ in
            Text("Heron forgets what it read there. Your files stay where they are.")
        }
    }

    private func change(_ body: @escaping @MainActor () async -> Void) {
        Task { await body(); changes += 1 }
    }

    private func reading(_ progress: ReadingProgress) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(MyFilesStore.reading(progress)).font(HeronFont.callout).foregroundStyle(theme.ink2)
            if progress.total > 0 {
                ProgressView(value: Double(min(progress.done, progress.total)), total: Double(progress.total)).tint(theme.accent)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func folders(_ state: FileFolders) -> some View {
        if !state.folders.isEmpty {
            RowGroup {
                ForEach(Array(state.folders.enumerated()), id: \.element.id) { i, folder in
                    if i > 0 { RowDivider() }
                    HStack(spacing: Spacing.s3) {
                        Image(systemName: "folder").foregroundStyle(theme.ink2)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(folder.name).foregroundStyle(theme.ink)
                            Text(MyFilesStore.count(of: folder)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: Spacing.s3)
                        Button("Remove") { removing = folder }.buttonStyle(HButtonStyle(.secondary)).disabled(store.isWorking)
                            .accessibilityLabel("Remove \(folder.name)")
                    }
                    .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                    .help(folder.path)
                }
            }
        }
    }

    @ViewBuilder private func leftOut(_ state: FileFolders) -> some View {
        if state.leftOut > 0 {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    ForEach(state.leftOutFiles) { file in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(file.name).foregroundStyle(theme.ink)
                            Text(file.why).font(HeronFont.callout).foregroundStyle(theme.ink2)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if state.leftOut > state.leftOutFiles.count {
                        Text("The first \(state.leftOutFiles.count) are listed.").font(HeronFont.callout).foregroundStyle(theme.ink3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, Spacing.s2)
            } label: {
                Text("\(countPhrase(state.leftOut, "file")) left out").font(HeronFont.subLabel).foregroundStyle(theme.ink)
            }
        }
    }

    private func chooseFolder() {
        guard let path = FolderPicker.choose() else { return }
        change { await store.add(path) }
    }
}

enum FolderPicker {
    /// The folder the owner picks for Heron to answer from.
    @MainActor static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder for Heron to answer from."
        panel.prompt = "Add"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

/// Under a reply: the passages it was taken from, one button each.
struct SourceList: View {
    let sources: [FileSource]
    let session: String?
    let client: any CoreClientProtocol
    @Environment(\.heronTheme) private var theme
    @State private var open: FileSource?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text("From your files").font(HeronFont.sub).foregroundStyle(theme.ink3)
            ForEach(sources) { source in
                Button { open = source } label: {
                    HStack(spacing: Spacing.s2) {
                        Text("\(source.number)").font(HeronFont.sub.weight(.semibold)).monospacedDigit().foregroundStyle(theme.accent)
                            .frame(minWidth: 18, minHeight: 18)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(theme.accentSoft))
                        Text(source.label).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1).truncationMode(.middle)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(source.name)
                .accessibilityLabel("Source \(source.number): \(source.label)")
                .popover(isPresented: Binding(get: { open == source }, set: { if !$0, open == source { open = nil } }), arrowEdge: .bottom) {
                    SourcePassage(source: source, session: session, client: client)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("From your files")
    }
}

private struct SourcePassage: View {
    let source: FileSource
    let session: String?
    let client: any CoreClientProtocol
    @Environment(\.heronTheme) private var theme
    @State private var error: String?

    private var placeLine: String {
        let isTable = source.place.hasPrefix("sheet") || source.place.hasPrefix("row")
        let heading = source.heading.isEmpty ? "" : isTable ? "Columns: \(source.heading)" : "Under “\(source.heading)”"
        return [source.place.prefix(1).uppercased() + source.place.dropFirst(), heading].filter { !$0.isEmpty }.joined(separator: ". ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(source.fileName).font(HeronFont.subLabel).foregroundStyle(theme.ink)
                if !placeLine.isEmpty { Text(placeLine).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
            }
            if source.quote.isEmpty {
                Text("Heron no longer keeps this passage, because its folder was removed or the file is now left out.")
                    .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    // Words from a file, not Heron's: they carry the colour of outside content and are never read as Markdown.
                    Text(verbatim: source.quote).foregroundStyle(theme.ink).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, Spacing.s3)
                        .overlay(alignment: .leading) { Rectangle().fill(theme.outside).frame(width: 3) }
                }
                .frame(maxHeight: 260)
                if let session {
                    Button("Show in Finder") {
                        Task {
                            do { _ = try await client.files(.reveal(session: session, mark: source.mark)); error = nil } catch { self.error = describe(error) }
                        }
                    }
                    .buttonStyle(HButtonStyle(.secondary))
                }
            }
            if let error { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(Spacing.s4)
        .frame(width: 400, alignment: .leading)
    }
}
