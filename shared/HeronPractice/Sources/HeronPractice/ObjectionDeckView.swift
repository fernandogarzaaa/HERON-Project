#if os(macOS) || os(iOS)
import Observation
import HeronText
import SwiftUI

@MainActor @Observable
private final class MyDeck {
    private let owner: String
    private(set) var deck: ObjectionDeck?
    private(set) var busy = false
    private(set) var problem: String?

    init(owner: String) {
        self.owner = owner
    }

    func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            deck = try await ObjectionArchive.local.load(owner: owner)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    func apply(_ change: ObjectionDeck.Change) async -> Bool {
        guard let current = deck, !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            deck = try await ObjectionArchive.local.apply(change, to: current, owner: owner)
            problem = nil
            return true
        } catch {
            problem = (error as? CardIssue)?.errorDescription ?? "Couldn’t save the cards. Check storage and try again."
            return false
        }
    }
}

@MainActor
struct ObjectionDeckView: View {
    let store: PracticeStore?
    @State private var book: MyDeck
    @State private var editing: ObjectionCard?
    @State private var writing = false
    @State private var removing: ObjectionCard?
    @State private var training = false
    @State private var round = UUID()
    @Environment(\.dismiss) private var dismiss

    init(store: PracticeStore?, owner: String) {
        self.store = store
        _book = State(initialValue: MyDeck(owner: owner))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let problem = book.problem {
                        Text(problem).foregroundStyle(.red)
                        Button(words: "Reload deck") {
                            training = false
                            round = UUID()
                            Task { await book.load() }
                        }
                    }
                    if let deck = book.deck {
                        if training, let card = deck.active.first {
                            Button { training = false } label: {
                                Label("All cards", systemImage: "chevron.left").nativeWords()
                            }
                            ObjectionRound(card: card, remaining: deck.active.count, store: store) { status in
                                if await book.apply(.mark(card.id, status)) {
                                    round = UUID()
                                    training = book.deck?.active.isEmpty == false
                                }
                            }
                            .id(round)
                        } else {
                            list(deck)
                        }
                    } else if book.problem == nil {
                        ProgressView("Opening cards…")
                    }
                }
                .disabled(book.busy)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Objection cards")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(words: "Done") { dismiss() } }
            }
            .sheet(isPresented: $writing) {
                CardEditor(book: book, card: editing)
            }
            .confirmationDialog("Delete this card?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), presenting: removing) { card in
                Button("Delete card", role: .destructive) {
                    Task { _ = await book.apply(.remove(card.id)) }
                }
            } message: { card in
                Text(card.objection)
            }
        }
        #if os(macOS)
        .frame(minWidth: 470, idealWidth: 550, minHeight: 460, idealHeight: 560)
        #endif
        .task { await book.load() }
    }

    @ViewBuilder private func list(_ deck: ObjectionDeck) -> some View {
        Text("Save only prompts and notes you want kept on this device. Use made-up examples in place of customer details. Answers disappear when you leave a card.")
            .font(HeronText.callout).foregroundStyle(.secondary)
        if !deck.active.isEmpty {
            let count = deck.active.count
            Button(words: count == 1 ? "Practice one card" : "Practice \(count) cards") {
                round = UUID()
                training = true
            }
            .buttonStyle(.borderedProminent)
        } else if !deck.cards.isEmpty {
            Label("You’ve mastered every card.", systemImage: "checkmark.circle.fill")
                .accessibilityAddTraits(.isHeader)
        }
        Button {
            editing = nil
            writing = true
        } label: {
            Label("New objection", systemImage: "plus").nativeWords()
        }
        .buttonStyle(.bordered)
        if deck.cards.isEmpty {
            Text("Start with a question a buyer might ask, such as “Why should I switch suppliers?”")
        }
        ForEach(deck.cards) { card in
            Divider()
            Text(card.objection).fontWeight(.medium).textSelection(.enabled)
            HStack {
                Text(status(card)).foregroundStyle(.secondary).font(HeronText.callout)
                Spacer()
                Menu {
                    if card.status == .mastered {
                        Button("Practice again") { Task { _ = await book.apply(.mark(card.id, .repeatSoon)) } }
                    }
                    Button("Edit card") {
                        editing = card
                        writing = true
                    }
                    Button("Delete card…", role: .destructive) { removing = card }
                } label: {
                    Label("Card actions", systemImage: "ellipsis.circle").nativeWords()
                }
                .accessibilityLabel("Actions for \(card.objection)")
                .fixedSize()
            }
        }
    }

    private func status(_ card: ObjectionCard) -> String {
        switch card.status {
        case .fresh: "New"
        case .repeatSoon: "Try again"
        case .mastered: "Mastered"
        }
    }
}

@MainActor
private struct CardEditor: View {
    let book: MyDeck
    let card: ObjectionCard?
    @State private var words: String
    @State private var detail: String
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    init(book: MyDeck, card: ObjectionCard?) {
        self.book = book
        self.card = card
        _words = State(initialValue: card?.objection ?? "")
        _detail = State(initialValue: card?.context ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Objection") {
                    TextField("We already have a supplier.", text: $words, axis: .vertical).lineLimit(2...6)
                }
                Section("Optional context") {
                    TextField("We need delivery by Friday.", text: $detail, axis: .vertical).lineLimit(2...6)
                    Text("Give the buyer a fact to use when you ask a question. Each field can hold up to 400 characters.")
                        .font(HeronText.footnote).foregroundStyle(.secondary)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                if tooLong { Text("Shorten the text to 400 characters per field.").foregroundStyle(.red) }
                Button(words: "Save on this device") {
                    Task {
                        do {
                            let entry = try ObjectionCard(id: card?.id ?? UUID(), objection: words, context: detail)
                            if await book.apply(.save(entry)) { dismiss() } else { errorMessage = book.problem }
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(book.busy || tooLong || words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .formStyle(.grouped)
            .navigationTitle(card == nil ? "New objection" : "Edit card")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(words: "Cancel") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 410)
        #endif
    }

    private var tooLong: Bool { words.unicodeScalars.count > 400 || detail.unicodeScalars.count > 400 }
}
#endif
