import HeronCore
import SwiftUI
import HeronText

struct SlackTaskComposer: View {
    let tasks: TasksStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme
    @State private var title = ""
    @State private var link = ""
    @State private var saving = false
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Add a task from Slack").font(HeronFont.title2)
            Text("Choose Copy link on the exact message or reply in your paired workspace. Heron checks it with Slack and saves the reference without copying the thread.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            TextField("Your task title", text: $title).disabled(saving)
            TextField("Paste the Slack message link", text: $link).disabled(saving)
            if unavailable {
                Text("Slack message unavailable. Check the link and your paired Slack connection.")
                    .foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(words: "Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(words: saving ? "Checking Slack…" : "Add task") { Task { await create() } }
                    .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Spacing.s6)
        .frame(width: 460)
        .interactiveDismissDisabled(saving)
    }

    private func create() async {
        guard !saving else { return }
        saving = true
        unavailable = false
        defer { saving = false }
        do {
            _ = try await tasks.client.addSlackTask(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                                    permalink: link.trimmingCharacters(in: .whitespacesAndNewlines))
            await tasks.load()
            dismiss()
        } catch {
            unavailable = true
        }
    }
}

struct SlackTaskButton: View {
    let task: TaskItem
    let model: AppModel
    @State private var checking = false
    @State private var unavailable = false

    var body: some View {
        if task.slackSource {
            Button(checking ? "Checking…" : unavailable ? "Slack unavailable · Retry" : "Open in Slack") {
                checking = true
            }
            .buttonStyle(HButtonStyle(.link))
            .disabled(checking)
            .task(id: checking) {
                guard checking else { return }
                defer { checking = false }
                do {
                    let url = try await model.tasks.client.slackTaskLink(id: task.id)
                    guard !Task.isCancelled else { return }
                    unavailable = false
                    WebLink.ask(url, opener: model.urlOpener)
                } catch {
                    if !Task.isCancelled { unavailable = true }
                }
            }
        }
    }
}
