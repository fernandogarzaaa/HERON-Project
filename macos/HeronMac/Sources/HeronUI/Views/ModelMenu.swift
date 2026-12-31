import SwiftUI
import HeronCore

/// The model drop-down: every model the key or account offers, with a search, and a button that asks for the list
/// again. A name that is not in the list can be typed, so a list that can't be read never blocks the choice.
struct ModelMenu: View {
    @Binding var selection: String
    let store: ModelMenuStore
    let question: ModelQuestion?
    /// What an empty choice means, such as "gpt-5.5 (default)". Nil: a model has to be chosen.
    var emptyTitle: String?
    /// Off where the owner has to ask for the list first.
    var loads = true
    /// Shown while there is nothing to ask with.
    var hint = ""
    var label = "Model"
    @State private var isOpen = false
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack(spacing: Spacing.s2) {
                Button(action: open) {
                    HStack(spacing: Spacing.s2) {
                        Text(selection.isEmpty ? emptyTitle ?? "Choose a model" : selection)
                            .foregroundStyle(selection.isEmpty ? theme.ink2 : theme.ink)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(HeronFont.sub).foregroundStyle(theme.ink2)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(HButtonStyle(.secondary))
                .frame(maxWidth: 360)
                .accessibilityLabel(label)
                .accessibilityValue(selection.isEmpty ? emptyTitle ?? "None chosen" : selection)
                .popover(isPresented: $isOpen, arrowEdge: .bottom) { ModelMenuChoices(selection: $selection, store: store, emptyTitle: emptyTitle) { isOpen = false } }
                if !isKnownList {
                    Button { Task { await store.refresh() } } label: {
                        Label("Refresh the list of models", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                            .opacity(store.isLoading ? 0 : 1)
                            .overlay { if store.isLoading { ProgressView().controlSize(.small) } }
                    }
                    .buttonStyle(HButtonStyle(.secondary))
                    .disabled(!store.canRefresh)
                    .help("Get the latest models")
                }
            }
            if let line {
                Text(line).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: question) { await store.follow(question, loads: loads) }
    }

    private var isKnownList: Bool { if case .known = question { true } else { false } }

    private var line: String? {
        if question == nil { return hint.isEmpty ? nil : hint }
        if store.isLoading { return "Getting the models…" }
        if let error = store.error { return "\(error) You can still type a model's name in the menu." }
        if isKnownList || store.models.isEmpty { return nil }
        return store.models.count == 1 ? "1 model." : "\(store.models.count) models."
    }

    private func open() {
        isOpen = true
        if store.models.isEmpty { Task { await store.refresh() } }
    }
}

/// The rows of an open model menu, and the one that Return takes.
struct ModelRows: Equatable {
    struct Row: Equatable { var title: String, value: String }
    let rows: [Row]

    init(search: String, models: [String], selection: String, emptyTitle: String?) {
        let typed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty {
            rows = (emptyTitle.map { [Row(title: $0, value: "")] } ?? [])
                + (selection.isEmpty || models.contains(selection) ? [] : [Row(title: selection, value: selection)])
                + models.map { Row(title: $0, value: $0) }
        } else {
            let found = models.filter { $0.localizedCaseInsensitiveContains(typed) }
            rows = found.map { Row(title: $0, value: $0) } + (found.contains(typed) ? [] : [Row(title: "Use “\(typed)”", value: typed)])
        }
    }

    /// Where the arrow keys start: the name as typed when the list has it, or else the first one found. With nothing
    /// typed, no row, so Return changes nothing.
    func start(search: String) -> String? {
        let typed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return nil }
        return rows.contains { $0.title == typed } ? typed : rows.first?.value
    }

    func next(after value: String?, by step: Int) -> String? {
        guard !rows.isEmpty else { return nil }
        guard let value, let at = rows.firstIndex(where: { $0.value == value }) else { return step > 0 ? rows.first?.value : rows.last?.value }
        return rows[min(max(at + step, 0), rows.count - 1)].value
    }
}

/// What the drop-down opens: a search over the list, which also takes a name that is not in it.
struct ModelMenuChoices: View {
    @Binding var selection: String
    let store: ModelMenuStore
    let emptyTitle: String?
    let done: () -> Void
    @State private var search = ""
    /// The row the arrow keys stand on. Return takes it.
    @State private var marked: String?
    @Environment(\.heronTheme) private var theme

    private var menu: ModelRows { ModelRows(search: search, models: store.models, selection: selection, emptyTitle: emptyTitle) }

    private func move(_ step: Int) -> KeyPress.Result {
        marked = menu.next(after: marked, by: step)
        return .handled
    }

    private func choose(_ name: String) {
        selection = name
        done()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            TextField("Find a model, or type its name", text: $search)
                .textFieldStyle(.roundedBorder)
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onSubmit { if let marked, menu.rows.contains(where: { $0.value == marked }) { choose(marked) } }
                .onChange(of: search) { marked = menu.start(search: search) }
                .onChange(of: store.models) { marked = menu.start(search: search) }
                .accessibilityLabel("Find a model, or type its name")
            ScrollViewReader { list in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(menu.rows, id: \.value) { choice($0.title, value: $0.value) }
                    }
                }
                .onChange(of: marked) { if let marked { list.scrollTo(marked) } }
            }
            .frame(maxHeight: 280)
            if store.isLoading {
                HStack(spacing: Spacing.s2) {
                    ProgressView().controlSize(.small)
                    Text("Getting the models…").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            }
        }
        .padding(Spacing.s3)
        .frame(width: 340)
    }

    private func choice(_ title: String, value: String) -> some View {
        Button { choose(value) } label: {
            HStack(spacing: Spacing.s2) {
                Image(systemName: "checkmark").font(HeronFont.sub).foregroundStyle(theme.accent).opacity(selection == value ? 1 : 0)
                Text(title).foregroundStyle(theme.ink).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5).contentShape(Rectangle())
            .background(marked == value ? theme.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityAddTraits(selection == value ? .isSelected : [])
    }
}
