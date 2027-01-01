#if os(macOS) || os(iOS)
import HeronText
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public struct ScanReviewView: View {
    private enum Leave { case close, forget, page(Int) }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var review = PageReview()
    @State private var choosing = false
    @State private var edited = false
    @State private var pending: Leave?

    public init() {}

    public var body: some View {
        NavigationStack {
            Group {
                switch review.state {
                case .empty:
                    choose(title: "Read a scan", detail: "Find an amount, check the original page or turn a photographed list into a draft plan.")
                case let .failed(reason):
                    choose(title: "Page unavailable", detail: reason.localizedDescription)
                case .reading:
                    VStack(spacing: 18) {
                        ProgressView("Reading on this device…")
                        Button("Cancel") { review.clear() }
                    }
                case let .page(input, page):
                    VStack(spacing: 8) {
                        controls(input, count: page.pageCount)
                        if !review.kept.isEmpty { DisclosureGroup("Your earlier drafts") { earlier }.padding(.horizontal) }
                        ScanWorkspace(page: page, number: input.number, edited: $edited) { review.follow($0, of: input.id) }
                            .id(input.id)
                    }
                    .privacySensitive()
                    .opacity(phase == .active ? 1 : 0)
                    .accessibilityHidden(phase != .active)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Read a scan")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { leave(.close) } } }
        }
        #if os(macOS)
        .frame(minWidth: 530, idealWidth: 660, maxWidth: 880, minHeight: 470, idealHeight: 680, maxHeight: 840)
        #endif
        .interactiveDismissDisabled(edited || !review.kept.isEmpty)
        .confirmationDialog("Discard your draft changes?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { action in
            Button("Discard changes", role: .destructive) { proceed(action) }
            Button("Keep editing", role: .cancel) {}
        } message: { _ in Text("Only the text you already exported will remain.") }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.pdf, .png, .jpeg, .heic, .tiff]) { result in
            switch result {
            case .success(let url): review.choose(url)
            case .failure(let error) where (error as? CocoaError)?.code != .userCancelled: review.clear(.access)
            case .failure: break
            }
        }
        .task(id: review.request?.id) { await review.load() }
        .onChange(of: review.request?.id) { edited = false }
    }

    /// The page is gone, and what was read from it. What the owner wrote is still theirs.
    private var earlier: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(review.kept) { Text(verbatim: $0.line).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            .frame(maxHeight: 160)
            HStack {
                ShareLink("Copy or share…", item: review.kept.map(\.line).joined(separator: "\n"))
                Spacer()
                Button("Discard", role: .destructive) { review.letGo() }
            }
        }
        .frame(maxWidth: 440)
    }

    private func choose(title: String, detail: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "text.viewfinder")
        } description: {
            Text(detail)
        } actions: {
            VStack(spacing: 12) {
                if !review.kept.isEmpty {
                    Text("Your drafts are still here. Check them against the page again.").font(HeronText.subheadline)
                    earlier
                }
                Button("Choose a PDF or photo…") { choosing = true }
                    .buttonStyle(.borderedProminent)
                Text("Only the selected page is read. Nothing is attached to chat or sent to an AI provider.")
                    .font(HeronText.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 340)
            }
        }
    }

    private func controls(_ input: ScanRequest, count: Int) -> some View {
        VStack(spacing: 8) {
            HStack {
                Label(input.url.lastPathComponent, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Remove") { leave(.forget) }
                    .help("Clear the preview and drafts. The original file stays in place.")
            }
            if count > 1 {
                HStack(spacing: 16) {
                    Button { leave(.page(input.number - 1)) } label: {
                        Label("Previous page", systemImage: "chevron.left").labelStyle(.iconOnly)
                    }
                    .disabled(input.number == 1)
                    Text("Page \(input.number) of \(count)").monospacedDigit()
                    Button { leave(.page(input.number + 1)) } label: {
                        Label("Next page", systemImage: "chevron.right").labelStyle(.iconOnly)
                    }
                    .disabled(input.number == count)
                }
                .buttonStyle(.bordered)
            }
        }
        .font(HeronText.subheadline)
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private func leave(_ action: Leave) {
        let closes = if case .close = action { true } else { false }
        if edited || closes && !review.kept.isEmpty { pending = action } else { proceed(action) }
    }

    private func proceed(_ action: Leave) {
        edited = false
        switch action {
        case .close:
            review.clear()
            review.letGo()
            dismiss()
        case .forget: review.clear()
        case let .page(n):
            if let input = review.request { review.choose(input.url, page: n) }
        }
    }
}

private struct ScanWorkspace: View {
    private enum Section { case search, plan }

    let page: ScannedPage
    let number: Int
    @Binding var edited: Bool
    let follow: ([NoteDraft]) -> Void
    @State private var section = Section.search
    @State private var question = ""
    @State private var selected: ScanMatch?
    @State private var drafts: [NoteDraft]
    @FocusState private var typing: Bool

    init(page: ScannedPage, number: Int, edited: Binding<Bool>, follow: @escaping ([NoteDraft]) -> Void) {
        self.page = page
        self.follow = follow
        self.number = number
        _edited = edited
        _drafts = State(initialValue: page.text.suggestions)
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ScanPreview(image: page.image, selected: selected)
                        .id("preview")
                    if page.text.rows.isEmpty {
                        Text("No words were recognized. Try another page or a clearer photo.")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Read or plan", selection: $section) {
                            Text("Find on page").tag(Section.search)
                            Text("Draft plan").tag(Section.plan)
                        }
                        .pickerStyle(.segmented)
                        if section == .search {
                            search(scroll)
                        } else {
                            DraftPlan(drafts: $drafts, edited: $edited) { row in
                                show(ScanMatch(row: row, box: row.box, answer: .words), in: scroll)
                            }
                        }
                    }
                }
                .frame(maxWidth: 680)
                .padding()
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: edited ? drafts.compactMap(KeptStep.init) : []) { follow(edited ? drafts : []) }
    }

    private func show(_ match: ScanMatch, in scroll: ScrollViewProxy) {
        typing = false
        selected = match
        scroll.scrollTo("preview", anchor: .top)
    }

    @ViewBuilder private func search(_ scroll: ScrollViewProxy) -> some View {
        HStack {
            TextField("Ask about the total or find words", text: $question)
                .textFieldStyle(.roundedBorder).focused($typing)
                .onSubmit { typing = false }
            if question.isEmpty {
                Button("Total") { question = "What is the total?" }
            } else {
                Button("Clear") { question = "" }
            }
        }
        .onChange(of: question) { selected = nil }
        Text("Tap a result to see its location. Check the original before relying on names or numbers.")
            .font(HeronText.footnote).foregroundStyle(.secondary)
        let matches = page.text.find(question)
        if matches.isEmpty {
            Text("No matching line. Try fewer words or another page.").foregroundStyle(.secondary)
        }
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(matches) { match in
                HStack(spacing: 12) {
                    Button { show(match, in: scroll) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Page \(number) · Row \(match.id)", systemImage: "scope")
                                .font(HeronText.caption.weight(.medium)).foregroundStyle(.tint)
                            switch match.answer {
                            case let .amount(text):
                                Text(verbatim: text).font(HeronText.title3.weight(.semibold)).monospacedDigit()
                            case .uncertain:
                                Label("Uncertain. Check the page.", systemImage: "exclamationmark.triangle")
                                    .font(HeronText.subheadline.weight(.medium))
                            case .words: EmptyView()
                            }
                            Text(verbatim: match.row.text).fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    let included = drafts.contains(where: { $0.id == match.id })
                    Button {
                        if !included {
                            drafts.append(NoteDraft(match.row))
                            edited = true
                        }
                        section = .plan
                    } label: {
                        Image(systemName: included ? "list.bullet.rectangle" : "plus.circle")
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(included ? "Review draft for row \(match.id)" : "Add row \(match.id) to draft plan")
                }
                Divider()
            }
        }
    }
}

private struct ScanPreview: View {
    let image: CGImage
    let selected: ScanMatch?
    @State private var zoom = false

    var body: some View {
        let anchor = selected.map { UnitPoint(x: $0.box.midX, y: 1 - $0.box.midY) } ?? .center
        Image(decorative: image, scale: 1)
            .resizable().scaledToFit()
            .overlay {
                if let selected {
                    GeometryReader { proxy in
                        let rect = selected.displayRect(in: proxy.size)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.yellow.opacity(0.22))
                            .overlay { RoundedRectangle(cornerRadius: 3).stroke(.blue, lineWidth: 2) }
                            .frame(width: rect.width + 6, height: rect.height + 6)
                            .position(x: rect.midX, y: rect.midY)
                    }
                }
            }
            .scaleEffect(zoom ? 2.5 : 1, anchor: anchor)
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: 320)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement()
            .accessibilityLabel(selected.map { "Original page, highlighted row \($0.id)" } ?? "Original page")
            .onChange(of: selected?.id) { zoom = false }
        if let selected {
            HStack {
                Text("Row \(selected.id) highlighted").font(HeronText.footnote).foregroundStyle(.secondary)
                Spacer()
                Button(zoom ? "Whole page" : "Zoom in") { zoom.toggle() }
            }
        }
    }
}
#endif
