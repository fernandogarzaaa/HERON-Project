import SwiftUI
import HeronText
import HeronCore

private extension ReviewWindow {
    var title: String {
        switch self {
        case .standard: "Standard"
        case .two: "2-hour target"
        case .eight: "8-hour target"
        }
    }
}

private extension ReviewReceipt.Status {
    var title: String {
        switch self {
        case .unconfirmed: "No receipt"
        case .queued: "Queued"
        case .working: "In progress"
        case .completed: "Complete"
        case .stopped: "Stopped without a usable answer"
        }
    }
}

struct DocumentReviewSheet: View {
    @State private var store: DocumentReviewStore
    /// The review the owner wants to remove, until they say whether it was charged.
    @State private var removing: String?
    @Environment(\.dismiss) private var dismiss

    init(client: any CoreClientProtocol) {
        _store = State(initialValue: DocumentReviewStore(client: client))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Review a document").font(HeronFont.title2.bold())
                Spacer()
                if store.busy { ProgressView().controlSize(.small).accessibilityLabel("Checking review") }
                Button(words: "Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Paste up to 64 KB of plain text. The reviewer checks claims, contradictions, missing decisions and wording. It receives only this text and the review instructions.")
                    draft
                    if let prices = store.prices { comparison(prices) }
                    if let problem = store.problem { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
                    if let notice = store.notice { Text(notice).font(HeronFont.callout.bold()) }
                    Divider()
                    HStack {
                        Text("Saved on this Mac").font(HeronFont.headline)
                        Spacer()
                        Button(words: "Reload list") { Task { await store.load() } }.disabled(store.busy)
                    }
                    if store.saved.isEmpty && !store.busy && store.problem == nil {
                        Text("No reviews yet.").foregroundStyle(.secondary)
                    }
                    ForEach(store.saved) { review in result(review) }
                }.padding(.trailing, 6).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20).frame(width: 610, height: 640)
        .task { await store.load() }
    }

    private var draft: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextEditor(text: $store.document.text)
                .font(HeronFont.body).frame(height: 110).padding(6)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.35)))
                .accessibilityLabel("Document text")
            if store.document.text.utf8.count > 65536 {
                Text("Shorten the text to 64 KB or less.").foregroundStyle(.red)
            }
            Toggle("I reviewed this text and removed sensitive details.", isOn: $store.document.reviewed)
            Toggle("This review can wait.", isOn: $store.document.nonurgent)
            Toggle("Strict retention applies. Exclude delayed processing.", isOn: $store.document.strictRetention)
            Button(words: "Compare prices") { Task { await store.compare() } }.disabled(!store.canCompare)
            Text("Comparing prices stays on this Mac. A paid request starts only when you submit an option.").font(HeronFont.caption).foregroundStyle(.secondary)
        }.disabled(store.busy)
    }

    @ViewBuilder
    private func comparison(_ prices: ReviewPrices) -> some View {
        if let reason = prices.reason { Text(reason) }
        if let model = prices.model, let expiry = prices.expires {
            let delayed = prices.choices.contains { $0.window != .standard }
            Text("OpenAI API · \(model)").font(HeronFont.headline)
            if let expected = prices.expectedOutput, let maximum = prices.maxOutput {
                Text("Estimates assume about four bytes per input token and \(expected) output tokens. The cap reservation allows up to \(maximum) output tokens. Actual charges depend on usage.").font(HeronFont.callout)
            } else {
                Text("Output token limits are unavailable. Actual charges depend on usage.").font(HeronFont.callout)
            }
            Text("This Mac saves a receipt and any review that OpenAI returns. The review may quote your document. Both remain available after restart.").font(HeronFont.callout)
            Text("Heron asks OpenAI to disable response storage. Heron can’t verify your account’s retention terms. Check them before sending.").font(HeronFont.callout)
            if delayed {
                Text("Delayed reviews require temporary storage at OpenAI for processing and retrieval. These beta windows are targets. A review may take longer.")
                Toggle("I agree to temporary provider storage for delayed review.", isOn: $store.storageOK)
            }
            TimelineView(.periodic(from: .now, by: 1)) { clock in
                if clock.date.timeIntervalSince1970 >= expiry {
                    Text("Estimate expired. Compare prices again.")
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(prices.choices, id: \.window) { choice in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(choice.window.title).font(HeronFont.headline)
                                    if choice.discount > 0 { Text("\(choice.discount)% off token rates").font(HeronFont.caption) }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("About \(usd(choice.estimateUsd))").monospacedDigit()
                                    Text("Reserve \(usd(choice.reservedUsd))").font(HeronFont.caption).foregroundStyle(.secondary)
                                }
                                Button(words: "Submit") { Task { await store.submit(choice) } }
                                    .disabled(!store.canSubmit(choice, at: clock.date))
                                    .accessibilityLabel("Submit \(choice.window.title) review for about \(usd(choice.estimateUsd))")
                            }
                            if let reason = choice.blocked { Text(reason).font(HeronFont.callout).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
    }

    private func result(_ review: ReviewReceipt) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(review.status.title).font(HeronFont.headline)
                Text(review.window.title)
                Spacer()
                if review.canCheck {
                    Button(words: "Check status") { Task { await store.check(review) } }.disabled(store.busy)
                }
            }
            let date = Date(timeIntervalSince1970: review.created).formatted(date: .abbreviated, time: .shortened)
            Text("\(date) · \(review.model)").font(HeronFont.caption).foregroundStyle(.secondary)
            if let cost = review.chargedUsd {
                Text("Estimated charge \(usd(cost))").font(HeronFont.callout)
            } else {
                Text("\(usd(review.reservedUsd)) remains reserved pending confirmed usage.").font(HeronFont.callout)
            }
            if review.status == .unconfirmed {
                Text("A charge is possible. Check your provider bill. Heron won’t submit this text again while this review is listed.")
            } else if review.canCheck {
                Text("Check before the provider removes its temporary copy. Checking never sends the document again.").font(HeronFont.caption)
            }
            TimelineView(.everyMinute) { clock in
                if review.canRemove(at: clock.date) { removal(review) }
            }
            if let text = review.text {
                DisclosureGroup("Read result") { Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            }
            Divider()
        }
    }

    @ViewBuilder
    private func removal(_ review: ReviewReceipt) -> some View {
        if review.chargedUsd != nil {
            Button(words: "Remove") { Task { await store.remove(review, charged: true) } }.disabled(store.busy)
        } else if removing == review.id {
            Text("Did OpenAI charge for this review? Check your provider bill first. If it is still running, you won’t get its answer.").font(HeronFont.callout)
            HStack {
                Button(words: "Charged, remove it") { Task { await store.remove(review, charged: true) } }
                Button(words: "Not charged, remove it") { Task { await store.remove(review, charged: false) } }
                Button(words: "Keep it") { removing = nil }
            }.disabled(store.busy)
        } else {
            Button(words: "Remove…") { removing = review.id }.disabled(store.busy)
        }
    }

    private func usd(_ value: Double) -> String { String(format: "US$%.6f", value) }
}
