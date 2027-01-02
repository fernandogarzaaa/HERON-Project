import HeronCore
import HeronInspector
import SwiftUI
import HeronText

@MainActor @Observable
final class ModelTrialStore {
    struct Options: Decodable {
        struct Choice: Decodable, Identifiable {
            let id: String
            let label: String
        }
        let current: String
        let candidates: [Choice]
        let sharing: Bool?
    }

    struct Estimate: Decodable {
        let quote: String
        let current: String
        let candidate: String
        let estimatedUsd: Double
        let calls: Int
        let cases: [String]
    }

    enum Phase {
        case idle
        case loading(String)
        case choose(Options)
        case preview(Estimate)
        case report(ModelTrialReport)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var mayBeShared = false
    private(set) var stopping = false
    private var stopRevision = 0
    private var estimateRevision = 0
    var canShareEstimate: Bool { !stopping && estimateRevision == stopRevision }
    private(set) var sharingNote = ""

    func stopSharing() async {
        guard !stopping else { return }
        stopping = true
        stopRevision += 1
        defer { stopping = false }
        do {
            struct Reply: Decodable { let sharing: Bool }
            let response = try JSONDecoder().decode(Reply.self, from: await send(.revoke))
            guard !response.sharing else { throw CoreError.failed("The report is still shared.") }
            mayBeShared = false
            sharingNote = "Sharing stopped. A paired phone may still show the last report for up to 20 seconds."
        } catch {
            mayBeShared = true
            sharingNote = "Could not confirm that sharing stopped. Try again."
        }
    }

    private let send: @Sendable (ModelTrialRequest) async throws -> Data
    @ObservationIgnored private var pending: Task<Data, Error>?

    init(send: @escaping @Sendable (ModelTrialRequest) async throws -> Data) {
        self.send = send
    }

    var busy: Bool {
        if case .loading = phase { return true }
        return false
    }

    func stopWaiting() {
        pending?.cancel()
    }

    private func request(_ action: ModelTrialRequest) async throws -> Data {
        try Task.checkCancellation()
        let task = Task { [send] in
            try Task.checkCancellation()
            return try await send(action)
        }
        pending = task
        defer { pending = nil }
        return try await withTaskCancellationHandler {
            let result = await task.result
            guard !task.isCancelled, !Task.isCancelled else { throw CancellationError() }
            return try result.get()
        } onCancel: {
            task.cancel()
        }
    }

    func load() async {
        guard !busy else { return }
        let revision = stopRevision
        phase = .loading("Reading configured models…")
        do {
            let options = try JSONDecoder().decode(Options.self, from: await request(.options))
            guard !options.current.isEmpty, Set(options.candidates.map(\.id)).count == options.candidates.count,
                  options.candidates.allSatisfy({ !$0.id.isEmpty && !$0.label.isEmpty }) else {
                throw CoreError.failed("Model choices are incomplete. Check Settings.")
            }
            if revision == stopRevision {
                mayBeShared = options.sharing == true
                sharingNote = ""
            }
            phase = .choose(options)
        } catch is CancellationError {
            phase = .idle
        } catch { phase = .failed(describe(error)) }
    }

    func estimate(_ id: String) async {
        guard !stopping, case .choose(let options) = phase,
              let choice = options.candidates.first(where: { $0.id == id }) else { return }
        estimateRevision = stopRevision
        phase = .loading("Checking prices and spending limits…")
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let plan = try decoder.decode(Estimate.self, from: await request(.estimate(candidate: id)))
            guard plan.current == options.current, plan.candidate == choice.label,
                  plan.cases == ModelTrialReport.cases, plan.calls == plan.cases.count * 2,
                  plan.estimatedUsd >= 0, !plan.quote.isEmpty else {
                throw CoreError.failed("Model choices or the estimate changed. Refresh before continuing.")
            }
            phase = .preview(plan)
        } catch is CancellationError {
            phase = .choose(options)
        } catch { phase = .failed(describe(error)) }
    }

    func confirm(quote: String, share: Bool) async {
        guard !Task.isCancelled, !stopping, !share || canShareEstimate,
              case .preview(let plan) = phase, plan.quote == quote else { return }
        let revision = stopRevision
        mayBeShared = share || mayBeShared
        sharingNote = ""
        phase = .loading("Comparing both models. If you stop waiting, sent requests may still finish and be billed.")
        do {
            let data = try await request(.confirm(quote: quote, shareResults: share))
            let report = try ModelTrialReport.decode(data)
            guard report.current == plan.current, report.candidate == plan.candidate else {
                throw CoreError.failed("The results do not match the approved models.")
            }
            if revision == stopRevision { mayBeShared = share }
            phase = .report(report)
        } catch is CancellationError {
            phase = .failed("Stopped waiting. Sent requests may still finish and be billed. Check Usage before trying again.")
        } catch {
            phase = .failed("\(describe(error)) Check Usage before trying again. Requests may have been billed.")
        }
    }
}

struct ModelTrialSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store: ModelTrialStore
    @State private var share = false

    init(client: any CoreClientProtocol) {
        _store = State(initialValue: ModelTrialStore { try await client.modelTrial($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Compare models").font(HeronFont.title2.bold())
                Spacer()
                Button(words: "Start over") {
                    share = false
                    Task { await store.load() }
                }.disabled(store.busy || store.stopping)
                if store.busy {
                    Button(words: "Stop waiting") { store.stopWaiting() }.keyboardShortcut(.cancelAction)
                } else {
                    Button(words: "Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
            Text("Four synthetic tasks use invented examples and one simulated tool. No customer data or live tools are involved. This comparison leaves your default unchanged.")
                .foregroundStyle(.secondary)
            if store.mayBeShared || canRetrySharing {
                Button(words: "Stop sharing with paired phones") {
                    share = false
                    Task { await store.stopSharing() }
                }.disabled(store.stopping)
            }
            if !store.sharingNote.isEmpty { Text(store.sharingNote).foregroundStyle(.secondary) }
            ScrollView {
                content.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(24)
        .frame(minWidth: 600, idealWidth: 680, minHeight: 500, idealHeight: 620)
        .interactiveDismissDisabled(store.busy)
        .task { await store.load() }
        .onDisappear { store.stopWaiting() }
    }

    private var canRetrySharing: Bool {
        if case .failed = store.phase { return store.sharingNote.isEmpty || store.mayBeShared }
        return false
    }

    @ViewBuilder private var content: some View {
        switch store.phase {
        case .idle: Text("Select Start over to check available models.")
        case .loading(let text): ProgressView(text)
        case .failed(let reason): Text(verbatim: reason)
        case .choose(let options):
            VStack(alignment: .leading, spacing: 12) {
                Text("Current · \(options.current)").font(HeronFont.headline)
                if options.candidates.isEmpty {
                    Text("No other eligible model is configured. Check your saved accounts and model settings.")
                } else {
                    Text("Choose a candidate to preview the total cost. This step makes no model calls.")
                    ForEach(options.candidates) { choice in
                        Button { Task { await store.estimate(choice.id) } } label: {
                            Text(verbatim: choice.label).nativeWords()
                        }
                    }
                }
            }
        case .preview(let plan):
            VStack(alignment: .leading, spacing: 14) {
                Text("Current · \(plan.current)")
                Text("Candidate · \(plan.candidate)")
                Divider()
                ForEach(plan.cases, id: \.self) { name in Label(name, systemImage: "square.split.2x1") }
                Text("Estimated total for \(plan.calls) requests · \(ModelTrialReport.dollars(plan.estimatedUsd))")
                    .font(HeronFont.headline)
                Text("The selected providers receive synthetic tasks. The estimate allows 512 input and 2,048 output tokens per request. Actual charges may vary. The estimate expires after five minutes.")
                if store.canShareEstimate {
                    Toggle("Show anonymous results, costs and timing on paired phones for five minutes", isOn: $share)
                } else if !store.stopping {
                    Text("This comparison will stay on your Mac. To share a new result, start over for a fresh estimate.")
                        .font(HeronFont.foot).foregroundStyle(.secondary)
                }
                Button(words: "Accept estimate and run comparison") {
                    let agreed = share && store.canShareEstimate
                    Task { await store.confirm(quote: plan.quote, share: agreed) }
                }.disabled(store.stopping)
            }
        case .report(let report):
            VStack(alignment: .leading, spacing: 12) {
                Text("The selected providers report which models answered. A missing or different model leaves the comparison incomplete.")
                    .foregroundStyle(.secondary)
                ModelTrialResults(report: report)
            }
        }
    }
}
