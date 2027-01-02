#if os(macOS) || os(iOS)
import HeronText
import SwiftUI

@MainActor
struct PracticeRetryPicker: View {
    let store: PracticeStore
    let practice: Practice
    @State private var selection: PracticeRetry?

    var body: some View {
        Menu {
            ForEach(Array(practice.retryChoices.enumerated()), id: \.element.id) { index, choice in
                Button("\(index + 1). \(choice.prompt.prefix(120))") { selection = choice }
            }
        } label: {
            Label("Retry one answer", systemImage: "arrow.uturn.backward").nativeWords()
        }
        #if os(macOS)
        .menuStyle(.button)
        #endif
        .buttonStyle(.bordered)
        .sheet(item: $selection) { choice in
            RetrySheet(store: store, question: choice, goals: practice.rubric.criteria)
        }
    }
}

@MainActor
private struct RetrySheet: View {
    let store: PracticeStore
    let question: PracticeRetry
    let goals: [PracticeCriterion]
    @State private var selected: String?
    @State private var draft = ""
    @State private var submission: String?
    @State private var result: PracticeComparison?
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.dynamicTypeSize) private var typeSize
    private var compact: Bool { size == .compact || typeSize.isAccessibilitySize }
    #else
    private let compact = false
    #endif

    private var goal: PracticeCriterion? {
        goals.first { $0.id == selected } ?? goals.first { !$0.met } ?? goals.first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(question.prompt).font(HeronText.title3.weight(.medium)).textSelection(.enabled)
                    if let goal {
                        HPicker("Focus", selection: Binding(get: { goal.id }, set: { selected = $0 })) {
                            ForEach(goals) { Text($0.title).tag($0.id) }
                        }
                        .pickerStyle(.menu)
                        Text(goal.tip).foregroundStyle(.secondary)
                        if let result, let evidence = result.criteria.first(where: { $0.id == goal.id }) {
                            comparison(result, evidence: evidence)
                        } else {
                            editor
                        }
                    }
                    Text("Your Mac checks English phrases without calling a model. The saved session stays unchanged. This retry closes when you leave.")
                        .font(HeronText.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("Retry one answer")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(words: "Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 460, idealHeight: 500)
        #endif
        .task(id: submission) {
            guard let submission else { return }
            do {
                let checked = try await store.compare(question, answer: submission)
                guard !Task.isCancelled else { return }
                result = checked
            } catch {
                guard !Task.isCancelled else { return }
                issue = (error as? LocalizedError)?.errorDescription ?? "Couldn’t compare. Check the connection to your Mac and try again."
            }
            self.submission = nil
        }
    }

    @ViewBuilder private var editor: some View {
        DisclosureGroup("Original answer") {
            Text(question.original).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        TextField("Try a different answer", text: $draft, axis: .vertical)
            .lineLimit(3...8)
            .textFieldStyle(.roundedBorder)
            .disabled(submission != nil)
        let words = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if words.unicodeScalars.count > 6_000 {
            Text("Keep the answer to 6,000 characters.").foregroundStyle(.red)
        }
        if let issue { Text(issue).foregroundStyle(.red) }
        if submission != nil {
            ProgressView("Checking both answers…")
        } else {
            Button(words: "Compare answers") {
                issue = nil
                submission = words
            }
            .buttonStyle(.borderedProminent)
            .disabled(words.isEmpty || words.unicodeScalars.count > 6_000)
        }
    }

    @ViewBuilder
    private func comparison(_ result: PracticeComparison, evidence: PracticeComparison.Evidence) -> some View {
        let stack = compact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        stack {
            attempt("Original", answer: result.original, quote: evidence.original)
            attempt("Retry", answer: result.retry, quote: evidence.retry)
        }
        Button(words: "Edit retry") { self.result = nil }.buttonStyle(.bordered)
    }

    private func attempt(_ title: String, answer: String, quote: String?) -> some View {
        NavigationLink {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    Text(question.prompt).font(HeronText.headline)
                    Text(answer).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .navigationTitle(title)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(HeronText.headline)
                Label(quote == nil ? "Phrase missing" : "Phrase found",
                      systemImage: quote == nil ? "circle" : "checkmark.circle.fill")
                    .font(HeronText.callout).foregroundStyle(.secondary)
                Text("“\(quote ?? String(answer.prefix(160)))”").lineLimit(5)
                Label("Full answer", systemImage: "arrow.up.right").font(HeronText.callout).foregroundStyle(Color.accentColor)
            }
            .multilineTextAlignment(.leading)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
    }
}
#endif
