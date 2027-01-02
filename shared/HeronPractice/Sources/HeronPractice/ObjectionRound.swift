#if os(macOS) || os(iOS)
import HeronText
import SwiftUI

@MainActor
struct ObjectionRound: View {
    let card: ObjectionCard
    let remaining: Int
    let store: PracticeStore?
    let mark: (ObjectionCard.Status) async -> Void

    private enum RoundStep {
        case drafting
        case preview(String)
        case waiting(String)
        case response(answer: String, reply: String, live: Bool)
    }

    @State private var stage = RoundStep.drafting
    @State private var draft = ""
    @State private var issue: String?
    @FocusState private var typing: Bool

    private var pending: String? {
        guard case .waiting(let answer) = stage else { return nil }
        return answer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(remaining == 1 ? "1 card left" : "\(remaining) cards left").font(HeronText.callout).foregroundStyle(.secondary)
            Text(card.objection).font(HeronText.title2).accessibilityAddTraits(.isHeader)
            if !card.context.isEmpty {
                Text(card.context).foregroundStyle(.secondary)
            }
            switch stage {
            case .drafting:
                editor
            case .preview(let text):
                preview(text)
            case .waiting(let text):
                Text(text)
                ProgressView("Waiting for Vesper…")
                Button(words: "Stop waiting") {
                    stage = .drafting
                    issue = "The request was sent. Your provider may still charge for it."
                }
            case .response(let answer, let reply, let live):
                Text("You").font(HeronText.headline)
                Text(answer).textSelection(.enabled)
                Text(live ? "Vesper · AI" : "Practice buyer · Scripted").font(HeronText.headline)
                Text(reply).textSelection(.enabled)
                Button(words: "Try another response") {
                    stage = .drafting
                    draft = ""
                }
                Divider()
                Button(words: "Mark mastered") { Task { await mark(.mastered) } }
                    .buttonStyle(.borderedProminent)
                Button(words: remaining == 1 ? "Repeat this card" : "Repeat after the other cards") {
                    Task { await mark(.repeatSoon) }
                }
                .buttonStyle(.bordered)
            }
        }
        .task(id: pending) {
            guard let pending else { return }
            do {
                guard let store, store.canAskAboutCards else { throw CancellationError() }
                let reply = try await store.askAboutCard(card, answer: pending)
                guard !Task.isCancelled else { return }
                stage = .response(answer: pending, reply: reply, live: true)
            } catch {
                guard !Task.isCancelled else { return }
                issue = (error as? LocalizedError)?.errorDescription ?? "The partner didn’t reply. Check your Mac or reply offline."
                stage = .drafting
            }
        }
    }

    @ViewBuilder private var editor: some View {
        TextField("Your response or question", text: $draft, axis: .vertical)
            .lineLimit(3...8).textFieldStyle(.roundedBorder).focused($typing)
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let long = text.unicodeScalars.count > 6_000
        if long { Text("Shorten the answer to 6,000 characters.").foregroundStyle(.red) }
        if let issue { Text(issue).foregroundStyle(.red) }
        Button(words: "Reply offline") {
            typing = false
            issue = nil
            stage = .response(answer: text, reply: card.scriptedReply(to: text), live: false)
        }
        .buttonStyle(.borderedProminent)
        .disabled(text.isEmpty || long)
        Text("The offline buyer uses written prompts. Try asking about cost, timing or proof.")
            .font(HeronText.callout).foregroundStyle(.secondary)
        if store?.canAskAboutCards == true {
            Button(words: "Preview with my AI account…") {
                typing = false
                issue = nil
                stage = .preview(text)
            }
            .disabled(text.isEmpty || long)
        }
    }

    @ViewBuilder private func preview(_ answer: String) -> some View {
        Text("Your response").font(HeronText.headline)
        Text(answer).textSelection(.enabled)
        Text("Your Mac sends the objection, its context and this response to your AI provider for one reply. Your provider may charge your account. No credits are included.")
            .font(HeronText.callout)
        Button(words: "Back to editing") { stage = .drafting }
        if store?.canAskAboutCards == true {
            Button(words: "Send to my provider") { stage = .waiting(answer) }.buttonStyle(.bordered)
        } else {
            Text("Connect to your Mac to use your AI provider.").foregroundStyle(.secondary)
        }
    }
}
#endif
