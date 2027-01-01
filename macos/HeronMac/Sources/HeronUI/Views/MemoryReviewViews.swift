import SwiftUI
import HeronCore

/// The review sheet opened from the Memory screen: one memory at a time, with Confirm, Edit, Forget and Skip, its
/// earlier wordings, and Confirm all (which asks first).
struct MemoryReviewView: View {
    let store: MemoryReviewStore
    let agentName: String
    let onDone: () -> Void
    @Environment(\.heronTheme) private var theme
    @State private var confirmingAll = false
    @State private var selected: Memory?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HStack {
                Text("Review what \(agentName) remembers").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Show", selection: Bindable(store).scope) {
                    ForEach(MemoryReviewStore.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(store.isWorking || store.isEditing)
                .onChange(of: store.scope) { Task { await store.start() } }
            }
            Text(store.scope == .expired ? "These facts have expired. They stay here until you renew or forget them." : MemoryReviewCopy.intro(agentName: agentName))
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let message = store.error {
                Text(message).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Couldn't change this memory. \(message)")
            }
            if store.draftDetached {
                MemoryDraftRecovery(text: Bindable(store).draft) { store.cancelEdit() }
            } else if let m = store.current {
                card(m)
            } else {
                Text(MemoryReviewCopy.finished(reviewed: store.reviewed)).foregroundStyle(theme.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Spacing.s4)
            }
            HStack {
                if !store.isEditing, store.waitingCount > 1 {
                    Button(MemoryReviewCopy.confirmAllLabel(waiting: store.waitingCount, outside: store.waitingOutsideCount)) { confirmingAll = true }
                        .buttonStyle(HButtonStyle(.secondary)).disabled(store.isWorking)
                }
                Spacer()
                Button("Done", action: onDone).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
            }
        }
        .padding(Spacing.s6)
        .frame(width: 560, alignment: .leading)
        .background(theme.surface)
        .task { await store.start() }
        .task(id: store.nextExpiry) {
            guard let until = store.nextExpiry else { return }
            do { try await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow))) } catch { return }
            await store.refreshIfOpen()
        }
        .onChange(of: store.queue) { confirmingAll = false }
        .sheet(item: $selected) { memory in
            MemoryImpactSheet(memory: memory, client: store.client) { _ in
                Task { await store.refreshIfOpen() }
            }
        }
        .confirmationDialog("Confirm \(store.waitingCount) memories?", isPresented: $confirmingAll, titleVisibility: .visible) {
            Button("Confirm all") { Task { await store.confirmAllWaiting() } }
            // Return cancels.
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: {
            Text(MemoryReviewCopy.confirmAllMessage(outside: store.waitingOutsideCount, agentName: agentName))
        }
    }

    private func card(_ m: Memory) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(spacing: Spacing.s2) {
                if !m.confirmed { HTag("Not used until you confirm", tone: .waiting) }
                Text("\(MemoryReviewCopy.source(m, agentName: agentName)) · \(m.kind)").font(HeronFont.sub).foregroundStyle(theme.ink3)
                Spacer()
                Text("\(store.remaining) left").font(HeronFont.sub).foregroundStyle(theme.ink3).monospacedDigit()
            }
            if let until = m.validUntil {
                let last = until.addingTimeInterval(-1).formatted(date: .long, time: .omitted)
                Text(store.scope == .expired ? "Expired after \(last)" : "Valid through \(last)").font(HeronFont.sub).foregroundStyle(theme.ink2)
            }
            if store.isEditing {
                TextField("Memory", text: Bindable(store).draft, axis: .vertical).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("New wording").disabled(store.isWorking)
                HStack {
                    Button("Save wording") { Task { await store.saveEdit() } }.buttonStyle(HButtonStyle(.primary)).disabled(store.isWorking)
                    Button("Cancel") { store.cancelEdit() }.buttonStyle(HButtonStyle(.secondary)).disabled(store.isWorking)
                }
            } else {
                Text(m.content).font(HeronFont.body).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let old = m.corrects {
                VStack(alignment: .leading, spacing: 2) {
                    SectionLabel("Confirming replaces")
                    Text(old).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !store.history.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    SectionLabel("Earlier wording")
                    ForEach(Array(store.history.enumerated()), id: \.offset) { _, old in
                        Text(old).font(HeronFont.callout).foregroundStyle(theme.ink2).strikethrough()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !store.isEditing {
                HStack(spacing: Spacing.s2) {
                    if store.scope != .expired {
                        Button(m.confirmed ? "Keep" : "Confirm") { Task { await store.confirm() } }
                            .buttonStyle(HButtonStyle(.primary)).disabled(store.isWorking)
                        Button("Edit…") { store.beginEdit() }.buttonStyle(HButtonStyle(.secondary)).disabled(store.isWorking)
                    }
                    Button(store.scope == .expired ? "Renew or forget…" : (m.confirmed ? "End date or forget…" : "Forget…")) { selected = m }
                        .buttonStyle(HButtonStyle(.secondary)).disabled(store.isWorking)
                    Spacer()
                    Button("Skip") { Task { await store.skip() } }.buttonStyle(HButtonStyle(.link))
                }
            }
        }
        .padding(Spacing.s4)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
        .accessibilityElement(children: .contain)
    }
}

/// The review sheet's words. Public so tests check them directly.
public enum MemoryReviewCopy {
    public static func intro(agentName: String) -> String {
        "\(agentName) uses confirmed memories when they are relevant. Facts from email, documents or the web wait for your approval. Editing one keeps the previous wording and leaves it waiting."
    }

    public static func confirmAllLabel(waiting: Int, outside: Int) -> String {
        outside == 0 ? "Confirm all \(waiting) waiting…"
            : "Confirm all \(waiting) waiting (\(outside) from \(outside == 1 ? "an outside source" : "outside sources"))…"
    }

    public static func confirmAllMessage(outside: Int, agentName: String) -> String {
        let warning = "\(agentName) will use each of them in every conversation. You can still edit or forget any of them later."
        return outside == 0 ? warning
            : "\(outside) of them came from outside sources such as email, documents or your calendar, so someone other than you may have written them. \(warning)"
    }

    public static func finished(reviewed: Int) -> String {
        reviewed == 0 ? "Nothing is waiting for you." : "All done. You went through \(reviewed) memor\(reviewed == 1 ? "y" : "ies")."
    }

    public static func source(_ m: Memory, agentName: String) -> String {
        switch m.source {
        case "user": "You told \(agentName)"
        case "email": "From email"
        case "calendar": "From your calendar"
        case "documents": "From documents"
        case "agent", "auto": "\(agentName) noticed"
        default: "From \(m.source)"
        }
    }
}

struct MemoryDraftRecovery: View {
    @Binding var text: String
    let discard: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("The original memory changed or is no longer in this list. Copy your draft before discarding it.")
                .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            TextField("Unsaved wording", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...4)
            Button("Discard draft", action: discard).buttonStyle(HButtonStyle(.secondary))
        }
    }
}
