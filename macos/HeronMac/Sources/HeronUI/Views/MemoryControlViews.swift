import SwiftUI
import HeronText
import HeronCore

struct MemoryImpactSheet: View {
    let memory: Memory
    let client: any CoreClientProtocol
    let applied: (MemoryChange) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme
    @State private var impact: MemoryImpact?
    @State private var day = Date.now
    @State private var failure: String?
    @State private var busy = false
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HStack {
                Text("Memory #\(memory.id)").font(HeronFont.title2).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(words: "Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            if let impact {
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.s4) {
                        Text(verbatim: impact.content).textSelection(.enabled)
                        if impact.confirmed { validity(impact) }
                        Divider()
                        consequences(impact)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 362)
                HStack {
                    Button("Forget this memory…", role: .destructive) { confirming = true }
                        .buttonStyle(HButtonStyle(.danger))
                    if busy { ProgressView().controlSize(.small) }
                }
                .disabled(busy)
            } else if failure == nil {
                ProgressView("Checking linked records…")
            }
            if let failure {
                Text(failure).foregroundStyle(theme.danger)
                Button(words: "Refresh details") { Task { await load() } }
            }
        }
        .foregroundStyle(theme.ink)
        .padding(Spacing.s6)
        .frame(width: 490, alignment: .leading)
        .background(theme.surface)
        .interactiveDismissDisabled(busy)
        .task(id: memory.id) { await load() }
        .confirmationDialog("Forget memory #\(memory.id) and its earlier wording?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Forget memory", role: .destructive) { Task { await save(.forget) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Other memories and the original chats, files and email will stay in place.")
        }
    }

    private func validity(_ details: MemoryImpact) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if let date = details.validThrough {
                let label = date.formatted(date: .long, time: .omitted)
                Text(details.expired ? "Expired after \(label)" : "Valid through \(label)").font(HeronFont.callout)
            } else {
                Text("No end date").font(HeronFont.callout)
            }
            Text("After this date the memory stays on this Mac for review. New prompts will exclude this entry.")
                .font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            DatePicker("Valid through", selection: $day, in: Calendar.current.startOfDay(for: .now)..., displayedComponents: .date)
            HStack {
                Button(details.expired ? "Renew through date" : "Set end date") { Task { await save(.validThrough(day)) } }
                    .buttonStyle(HButtonStyle(.primary))
                if details.validUntil != nil {
                    Button(details.expired ? "Renew indefinitely" : "Clear end date") { Task { await save(.noEndDate) } }
                        .buttonStyle(HButtonStyle(.secondary))
                }
            }
        }
        .disabled(busy)
    }

    private func consequences(_ details: MemoryImpact) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("What forgetting changes").font(HeronFont.callout.bold())
            Text("Removes #\(details.id) from \(details.source) and its earlier wording.")
            ForEach(details.history) { entry in
                Text("Earlier memory #\(entry.id) · \(entry.source)")
            }
            ForEach(details.proposals) { proposal in
                let ids = proposal.members.map { "#\($0)" }.joined(separator: ", ")
                Text("\(proposal.kind.capitalized) proposal · \(proposal.status) · \(ids)")
            }
            if !details.proposals.isEmpty {
                Text("Pending suggestions using this fact stop working. Past decisions keep their status without this wording.")
            }
            if !details.corrections.isEmpty {
                Text("Retires linked corrections \(details.corrections.map { "#\($0)" }.joined(separator: ", ")).")
            }
            Text("What stays").font(HeronFont.callout.bold())
            ForEach(details.independent) { entry in
                Text("Memory #\(entry.id) · \(entry.source) has the same wording. Its review status and end date stay the same.")
            }
            if details.answerReferences > 0 {
                Text("Answers that received this fact or an earlier version will stay in chat (\(details.answerReferences)).")
            }
            if details.signalReferences > 0 {
                Text("Related diagnostic records will stay in the activity history (\(details.signalReferences)).")
            }
            Text("Other memories, chats, email, files and provider records stay where they are. Only known links are shown.")
        }
        .font(HeronFont.sub)
        .foregroundStyle(theme.ink2)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func load() async {
        failure = nil
        do {
            let next = try await client.impact(of: memory)
            guard !Task.isCancelled else { return }
            day = max(next.validThrough ?? Date(), Date())
            impact = next
        } catch {
            if !calledOff(error) { failure = describe(error) }
        }
    }

    private func save(_ change: MemoryChange) async {
        guard let impact, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.apply(change, to: impact)
            applied(change)
            dismiss()
        } catch {
            self.impact = nil
            failure = describe(error)
        }
    }
}

struct AnswerMemorySheet: View {
    let client: any CoreClientProtocol
    let session: String
    let position: Int?
    let answer: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme
    @State private var context: AnswerContext?
    @State private var selected: Int?
    @State private var failure: String?
    @State private var alternative: String?
    @State private var omitted: Int?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack {
                Text("Memories supplied with this answer").font(HeronFont.title2).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(words: "Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("These are the confirmed facts included automatically in the final prompt. The model may have used only some of them.")
                .font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let context {
                if context.supplied.isEmpty {
                    Text("No saved memory details are available for this answer.")
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Spacing.s3) {
                            if let alternative, let omitted {
                                Text("Fresh answer without #\(omitted)").font(HeronFont.callout.bold())
                                Text(verbatim: alternative).textSelection(.enabled)
                                Text("Only the original answer is saved in chat.").font(HeronFont.sub).foregroundStyle(theme.ink2)
                                Divider()
                            }
                            ForEach(context.supplied) { fact in
                                HStack(alignment: .top) {
                                    Text("#\(fact.id)").monospacedDigit().foregroundStyle(theme.ink2)
                                    Text(verbatim: fact.snippet).textSelection(.enabled)
                                    Spacer()
                                    if context.ticket != nil && alternative == nil {
                                        Button(words: "Ask without this…") { selected = fact.id }
                                            .accessibilityLabel("Ask without memory #\(fact.id)")
                                            .disabled(busy)
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 290)
                    if context.ticket == nil {
                        Text("A fresh answer is unavailable for this reply. You can still start a new question.")
                            .font(HeronFont.sub).foregroundStyle(theme.ink2)
                    }
                }
            } else if failure == nil {
                ProgressView("Checking the memory list…")
            }
            if busy { ProgressView("Asking for a fresh answer…") }
            if let failure {
                Text(failure).foregroundStyle(theme.danger)
                Button(words: "Refresh list") { Task { await load() } }.disabled(busy)
            }
        }
        .padding(Spacing.s6)
        .foregroundStyle(theme.ink)
        .frame(width: 540, alignment: .leading)
        .background(theme.surface)
        .task(id: session) { await load() }
        .task(id: context?.earliestExpiry) {
            guard let deadline = context?.earliestExpiry else { return }
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            context = nil
            selected = nil
            alternative = nil
            failure = "A memory expired. Refresh to see the remaining facts."
        }
        .confirmationDialog("Ask again without this memory?", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
                            titleVisibility: .visible, presenting: selected) { id in
            Button("Ask without #\(id)") { Task { await ask(id) } }
            // Return cancels.
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { _ in
            Text("Your provider may charge for a new answer. Only the question and the remaining facts go to the model. No tools run. Your original answer stays in chat.")
        }
    }

    private func load() async {
        failure = nil
        do {
            let details = try await client.answerContext(session: session, position: position, answer: answer)
            guard !Task.isCancelled else { return }
            context = details
        } catch { if !calledOff(error) { failure = describe(error) } }
    }

    private func ask(_ id: Int) async {
        guard let context, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let text = try await client.alternateAnswer(session: session, context: context, omitting: id)
            guard self.context?.ticket == context.ticket else { return }
            alternative = text
            omitted = id
        } catch {
            self.context = nil
            failure = describe(error)
        }
    }
}
