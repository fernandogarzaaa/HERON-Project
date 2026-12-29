#if os(iOS)
import HeronAvatar
import SwiftUI

/// The owner's pages, and the way to a new one. Opens over the lake.
struct PagesView: View {
    let model: PhoneModel
    /// Shows a conversation in place of the pages.
    let read: (String) -> Void
    @State private var path: [Int]
    @State private var words = ""
    @State private var asking = false
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss

    private static let ideas = ["A packing list for a weekend away", "This week's meals and the shopping", "Three habits to tick off every day", "Everything to do before a birthday party"]

    init(model: PhoneModel, read: @escaping (String) -> Void) {
        (self.model, self.read) = (model, read)
        _path = State(initialValue: model.pages.first.map { [$0] } ?? [])
    }

    private var pages: PagesModel { model.pages }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    wish
                    ForEach(pages.making.sorted { $0.key < $1.key }, id: \.key) { making($0.key, $0.value) }
                    ForEach(pages.empty.sorted { $0.key < $1.key }, id: \.key) { nothing($0.key, $0.value) }
                    if !pages.all.isEmpty { shelf }
                    AwayNote(model: model)
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Look.window)
            .foregroundStyle(Look.ink)
            .navigationTitle("Your pages").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationDestination(for: Int.self) { id in
                if let page = pages.open(id) { PageView(model: model, page: page, read: read) }
            }
        }
        .task { await pages.load() }
        .onChange(of: pages.arrived, initial: true) { _, made in
            guard let made else { return }
            pages.arrived = nil
            Buzz.joy()
            if path.isEmpty { path = [made.id] }
        }
        .modifier(Around(model: model))
    }

    // MARK: A new one

    private var wish: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What should be on it?").font(Look.panelTitle).accessibilityAddTraits(.isHeader)
            Text("Say what you need, and \(model.mainName) makes a page you can tick off and keep on the lake.").foregroundStyle(Look.ink2)
            WishField(prompt: "A checklist for the trip to Lisbon", label: "Make this page", words: $words, busy: asking, off: model.status != .awake) { ask(words) }
                .focused($typing)
            if words.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.ideas, id: \.self) { idea in
                            // It is only written down, so the owner can change it before it goes out.
                            Button {
                                words = idea
                                typing = true
                            } label: {
                                Text(idea).font(.subheadline).padding(.horizontal, 14).frame(minHeight: 44).background(Look.raised, in: .capsule)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }

    private func ask(_ wish: String) {
        typing = false
        asking = true
        words = ""
        Task {
            // Words that did not go out come back, unless something new was typed.
            if await !model.makePage(wish), words.isEmpty { words = wish }
            asking = false
        }
    }

    private func making(_ session: String, _ wish: String) -> some View {
        let needs = model.needs.filter { $0.sessionId == session }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Face(look: model.look(of: "heron"), size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(wish).fontWeight(.semibold).lineLimit(2)
                    Text(needs.isEmpty ? model.live[session]?.doing ?? PhoneModel.onIt(model.mainName) : "\(model.mainName) needs your answer").font(.subheadline).foregroundStyle(Look.ink2).lineLimit(1)
                }
                Spacer(minLength: 0)
                if needs.isEmpty { ProgressView() }
            }
            .accessibilityElement(children: .combine)
            ForEach(needs) { NeedCard(model: model, need: $0) }
        }
        .padding(16).background(Look.raised, in: .rect(cornerRadius: 18))
    }

    private func nothing(_ session: String, _ wish: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(model.mainName) answered without making a page").fontWeight(.semibold)
            Text(wish).font(.subheadline).foregroundStyle(Look.ink2).lineLimit(2)
            HStack(spacing: 10) {
                Button("Read the answer") {
                    pages.forget(session)
                    read(session)
                }
                .buttonStyle(WideButton())
                Button("Leave it") { pages.forget(session) }.buttonStyle(WideButton(quiet: true))
            }
        }
        .padding(16).background(Look.raised, in: .rect(cornerRadius: 18))
    }

    // MARK: Those there are

    private var shelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem = pages.problem { Text(problem).font(.subheadline).foregroundStyle(Look.danger) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 16) {
                ForEach(pages.all) { page in
                    Button { path = [page.id] } label: { PageCard(page: page) }.buttonStyle(.plain)
                }
            }
        }
    }
}

/// A page as a small sheet of paper.
private struct PageCard: View {
    let page: LittlePage

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 6) {
                Text(page.title).font(.headline).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if page.pinned { Image(systemName: "sailboat.fill").font(.footnote).foregroundStyle(Look.pin) }
            }
            Text(page.preview.replacingOccurrences(of: "\t", with: "  ")).font(.footnote).foregroundStyle(Color(hex: 0x58504A)).lineLimit(3)
            Spacer(minLength: 0)
            if let ticks = page.ticks {
                ProgressView(value: Double(ticks.done), total: Double(max(1, ticks.of))).tint(Color(hex: 0x24704F))
                Text("\(ticks.done) of \(ticks.of)").font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Color(hex: 0x58504A))
            }
            if page.outside { Label("From outside", systemImage: "globe").font(.caption.weight(.semibold)).foregroundStyle(Color(hex: 0x5E4B8B)) }
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        // Paper is light at night too.
        .foregroundStyle(Color(hex: 0x221C19)).background(Look.paper, in: .rect(cornerRadius: 6))
        .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([page.title, page.ticks.map { "\($0.done) of \($0.of) done" }, page.pinned ? "on the lake" : nil, page.outside ? "written with things from outside" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }
}

/// Where a wish is written, with the button that sends it.
struct WishField: View {
    let prompt: String
    let label: String
    @Binding var words: String
    var busy = false
    var off = false
    let send: () -> Void

    var body: some View {
        let empty = words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        HStack(alignment: .bottom, spacing: 10) {
            TextField(prompt, text: $words, axis: .vertical).lineLimit(1...5)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Look.window, in: .rect(cornerRadius: 23))
                .overlay { RoundedRectangle(cornerRadius: 23).stroke(Look.hairline) }
            Button(action: send) {
                Group { if busy { ProgressView() } else { Image(systemName: "arrow.up").font(.body.weight(.bold)) } }
                    .frame(width: 46, height: 46)
                    .foregroundStyle(empty ? Look.ink2 : Look.onAccent).background(empty ? Look.raised : Look.accent, in: .circle)
            }
            .disabled(empty || busy || off).accessibilityLabel(label)
        }
    }
}
#endif
