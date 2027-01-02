import SwiftUI
import HeronText
import AppKit
import HeronCore

/// On the first page of a conversation: work in a copy of a git project, so that others can work on it at the same time.
struct NewCopyChoice: View {
    @Bindable var store: CopiesStore
    let workspace: String

    var body: some View {
        VStack(spacing: Spacing.s2) {
            CopyChoice(isOn: $store.startsInCopy, folder: $store.folder, workspace: workspace,
                       note: "Choose any folder of a git project. The project stays as it is until you bring the changes in, and several conversations can work on it at once.",
                       alignment: .center)
            if store.startsInCopy { BranchChoice(store: store) }
        }
    }
}

/// Which branch the copy starts from. Nothing is shown for a folder without a choice.
private struct BranchChoice: View {
    @Bindable var store: CopiesStore
    @State private var branches: [String] = []

    var body: some View {
        Group {
            if let current = branches.first, branches.count > 1 {
                HPicker("Start from", selection: $store.branch) {
                    Text(current).tag(String?.none)
                    ForEach(branches.dropFirst(), id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .frame(maxWidth: 360)
            }
        }
        // A folder that can't be copied says why when the conversation starts.
        .task(id: store.folder) { branches = (try? await store.client.projectBranches(folder: store.folder?.path)) ?? [] }
    }
}

/// The choice to work in a copy of a git project, and which project.
struct CopyChoice: View {
    @Binding var isOn: Bool
    /// Nil is Heron's working folder.
    @Binding var folder: URL?
    let workspace: String
    let note: String
    var alignment: HorizontalAlignment = .leading
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: alignment, spacing: Spacing.s1) {
            HStack(spacing: Spacing.s3) {
                HCheckbox(isOn: $isOn, label: "Work in its own copy of a project")
                if isOn {
                    Button(folder?.lastPathComponent ?? (workspace as NSString).lastPathComponent, action: choose)
                        .buttonStyle(HButtonStyle(.secondary))
                        .help(folder?.path ?? workspace)
                        .accessibilityLabel("Project folder")
                        .accessibilityValue(folder?.path ?? workspace)
                }
            }
            if isOn {
                Text(note)
                    .font(HeronFont.callout).foregroundStyle(theme.ink2)
                    .multilineTextAlignment(alignment == .center ? .center : .leading).frame(maxWidth: 420, alignment: alignment == .center ? .center : .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.directoryURL = folder ?? URL(fileURLWithPath: (workspace as NSString).expandingTildeInPath)
        if panel.runModal() == .OK { folder = panel.url }
    }
}

/// Above a conversation with a copy: where it works, and what it changed so far.
struct CopyBar: View {
    let copy: ProjectCopy
    let store: CopiesStore
    let onReview: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(spacing: Spacing.s3) {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(theme.ink2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Own copy of \(copy.projectName)").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                Text(store.done ?? line).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(2)
            }
            .help("\(copy.path)\nBranch \(copy.branch)")
            Spacer(minLength: Spacing.s2)
            Button("Look at changes", action: onReview).buttonStyle(HButtonStyle(store.hasChanges ? .primary : .secondary))
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.raised))
        .frame(maxWidth: Spacing.chatColumn)
        .padding(.vertical, Spacing.s2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Own copy of \(copy.projectName)")
    }

    private var line: String {
        if !copy.conflicts.isEmpty { return copy.conflicts.count == 1 ? "1 file has conflicts to settle" : "\(copy.conflicts.count) files have conflicts to settle" }
        if let error = store.error, store.changes == nil { return error }
        return store.changes.map(CopiesStore.count) ?? "Looking at the changes…"
    }
}

/// Every copy, with the ones that need the owner first.
struct CopiesView: View {
    @Bindable var model: AppModel
    @State private var discarding: ProjectCopy?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme

    private var store: CopiesStore { model.copies }
    private var sorted: [ProjectCopy] {
        let order: [ProjectCopy.Doing] = [.waiting, .working, .idle]
        return order.flatMap { doing in store.copies.filter { $0.doing == doing } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HStack {
                Text("Project copies").font(HeronFont.title2).foregroundStyle(theme.ink)
                Spacer()
                Button(words: "Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Each conversation here works in its own copy of a project, on its own branch.").foregroundStyle(theme.ink2)
            if let error = store.error ?? store.listError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if store.copies.isEmpty {
                Text("No conversation has a copy now.").foregroundStyle(theme.ink3)
            } else {
                HScroll(maxHeight: 420) {
                    RowGroup {
                        ForEach(Array(sorted.enumerated()), id: \.element.id) { index, copy in
                            if index > 0 { RowDivider() }
                            row(copy)
                        }
                    }
                }
            }
        }
        .padding(Spacing.s6)
        .frame(width: 560)
        .task { await store.load() }
        .discardDialog($discarding, store: store) {}
    }

    private func row(_ copy: ProjectCopy) -> some View {
        HStack(spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(copy.title.isEmpty ? "New conversation" : copy.title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).lineLimit(1)
                if let whole = copy.partOf {
                    Text("Part of “\(whole)”").font(HeronFont.foot).foregroundStyle(theme.ink2).lineLimit(1)
                }
                Text("\(copy.projectName) · \(copy.branch) · \(Fmt.relative(copy.created))")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1).truncationMode(.middle).help(copy.path)
            }
            Spacer(minLength: Spacing.s2)
            switch copy.doing {
            case .waiting: HTag("Waiting for you", tone: .waiting)
            case .working: HTag("Working", tone: .accent)
            case .idle: EmptyView()
            }
            Button("Throw away…") { discarding = copy }
                .buttonStyle(HButtonStyle(.link)).disabled(copy.doing == .working || store.work != nil)
            Button("Open") {
                dismiss()
                Task { await model.openTeam(copy.sessionId) }
            }
            .buttonStyle(HButtonStyle(.secondary))
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
    }
}

/// What one copy changed, and what to do with it. Every button acts on exactly the changes shown here.
struct CopyReviewView: View {
    @Bindable var model: AppModel
    @State private var publishes = false
    @State private var reviewing: ProjectCopy?
    @State private var discarding: ProjectCopy?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.heronTheme) private var theme

    private var store: CopiesStore { model.copies }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            header
            notes
            if let pull = store.current?.pullRequest { care(pull) }
            HScroll {
                VStack(alignment: .leading, spacing: Spacing.s3) {
                    if let changes = store.changes {
                        if changes.files.isEmpty { Text("The project already has everything in this copy.").foregroundStyle(theme.ink2) }
                        ForEach(changes.diffs) { RunDiffCard(diff: $0) }
                        if !changes.skipped.isEmpty {
                            Text("Left out, because they are git projects of their own: \(changes.skipped.joined(separator: ", ")).")
                                .font(HeronFont.callout).foregroundStyle(theme.ink2)
                        }
                    } else if store.error == nil {
                        ProgressView().frame(maxWidth: .infinity).accessibilityLabel("Looking at the changes")
                    }
                }
            }
            .frame(maxHeight: .infinity)
            actions
        }
        .padding(Spacing.s6)
        .frame(minWidth: 680, idealWidth: 820, minHeight: 480, idealHeight: 640)
        .task { await store.refresh() }
        .sheet(item: $reviewing) { copy in
            FileReviewSheet(copy: copy, client: store.client)
        }
        .confirmationDialog("Publish this branch and open a pull request?", isPresented: $publishes) {
            Button("Publish") { Task { await store.publish() } }
            // Return cancels.
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: {
            Text("Heron pushes \(store.current?.branch ?? "the branch") to the project's remote with your own git sign-in. Everyone who can see that repository can see the changes.")
        }
        .discardDialog($discarding, store: store) { dismiss() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Changes in the copy of \(store.current?.projectName ?? "the project")").font(HeronFont.title2).foregroundStyle(theme.ink)
                if let changes = store.changes {
                    Text([CopiesStore.count(changes), store.current?.branch].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(theme.ink2)
                }
            }
            Spacer()
            Button(words: "Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder private var notes: some View {
        if let error = store.error {
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
        }
        if let done = store.done {
            HStack(spacing: Spacing.s3) {
                Label(done, systemImage: "checkmark.circle").foregroundStyle(theme.ok).fixedSize(horizontal: false, vertical: true)
                if let url = store.pullRequest { Button("Open the pull request") { openURL(url) }.buttonStyle(HButtonStyle(.link)) }
            }
        }
        if store.current?.doing == .working {
            Label("Work on this copy is still in progress. You can act on the changes when the reply is done.", systemImage: "info.circle").foregroundStyle(theme.ink2)
        }
        if !store.conflicts.isEmpty {
            HStack(alignment: .top, spacing: Spacing.s3) {
                Text("The project and this copy changed the same lines in \(store.conflicts.joined(separator: ", ")). Settle them, then save.")
                    .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                Button("Ask in chat to resolve conflicts") {
                    let request = CopiesStore.settleRequest(store.conflicts)
                    dismiss()
                    Task { await model.chat.send(request) }
                }
                .buttonStyle(HButtonStyle(.secondary)).disabled(store.isBusy)
            }
        } else if let behind = store.changes?.behind, behind > 0 {
            HStack(spacing: Spacing.s3) {
                Text(behind == 1 ? "The project has 1 newer commit." : "The project has \(behind) newer commits.").foregroundStyle(theme.ink)
                Button("Update the copy") { Task { await store.update() } }.buttonStyle(HButtonStyle(.secondary)).disabled(store.isBusy)
            }
        }
    }

    /// The copy's pull request, and how far Heron goes with it.
    private func care(_ pull: CopyPullRequest) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s3) {
                Text(pull.stage == "merged" ? "The pull request was merged." : pull.stage == "closed" ? "The pull request was closed." : "This copy has a pull request.").foregroundStyle(theme.ink)
                Button("Review files…") { reviewing = store.current }.buttonStyle(HButtonStyle(.secondary))
                if let url = URL(string: pull.url), url.scheme == "https" { Button("Open it") { openURL(url) }.buttonStyle(HButtonStyle(.link)) }
            }
            if !pull.ended {
                HCheckbox(isOn: switched(pull) { PullRequestCare(on: $0) }, label: "Fix failing checks and review comments")
                if pull.on {
                    HCheckbox(isOn: switched(pull, pull.push) { PullRequestCare(on: true, push: $0, merge: pull.merge) }, label: "Send the fixes without asking me")
                    HCheckbox(isOn: switched(pull, pull.merge != nil) { PullRequestCare(on: true, push: pull.push, merge: $0 ? "merge" : nil) }, label: "Merge it when everything passed")
                    if !pull.note.isEmpty { Text(pull.note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }
        .disabled(store.work == .caring)
    }

    private func switched(_ pull: CopyPullRequest, _ value: Bool? = nil, _ care: @escaping (Bool) -> PullRequestCare) -> Binding<Bool> {
        Binding(get: { value ?? pull.on }, set: { on in Task { await store.lookAfter(care(on)) } })
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(spacing: Spacing.s2) {
                Text("What changed").foregroundStyle(theme.ink2)
                TextField("What changed", text: Bindable(store).message).textFieldStyle(.roundedBorder).labelsHidden()
            }
            HStack(spacing: Spacing.s2) {
                Button("Throw away…") { discarding = store.current }.buttonStyle(HButtonStyle(.link)).disabled(store.isBusy)
                Spacer()
                if let work = store.work, work != .looking { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                Button("Save on the branch") { Task { await store.save() } }.buttonStyle(HButtonStyle(.secondary)).disabled(!store.canSave)
                Button("Publish…") { publishes = true }.buttonStyle(HButtonStyle(.secondary)).disabled(!store.canPublish)
                Button("Bring into the project") { Task { await store.bringIn() } }.buttonStyle(HButtonStyle(.primary)).disabled(!store.canBringIn)
            }
        }
    }
}

private extension View {
    /// Asks before a copy and its work go.
    func discardDialog(_ copy: Binding<ProjectCopy?>, store: CopiesStore, onGone: @escaping () -> Void) -> some View {
        confirmationDialog("Throw this copy away?", isPresented: Binding(get: { copy.wrappedValue != nil }, set: { if !$0 { copy.wrappedValue = nil } }),
                           presenting: copy.wrappedValue) { chosen in
            Button(words: "Throw away", role: .destructive) { Task { if await store.discard(chosen.sessionId) { onGone() } } }
        } message: { chosen in
            Text("“\(chosen.title)” can't go on after this. The project does not change, so what it lacks goes with the copy. git still keeps those changes, but getting them back takes a command in Terminal.")
        }
    }
}
