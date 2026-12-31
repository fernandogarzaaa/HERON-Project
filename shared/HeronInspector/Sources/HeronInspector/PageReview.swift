#if os(macOS) || os(iOS)
import Foundation
import Observation

@MainActor
@Observable
final class PageReview {
    enum State {
        case empty
        case reading(ScanRequest)
        case page(ScanRequest, ScannedPage)
        case failed(ScanFailure)
    }

    private let scanner = PageScanner()
    private(set) var state = State.empty
    /// What the owner wrote before the page went away. It stays until they let it go.
    private(set) var kept: [KeptStep] = []
    @ObservationIgnored private var written: [KeptStep] = []

    var request: ScanRequest? {
        switch state {
        case let .reading(request), let .page(request, _): request
        case .empty, .failed: nil
        }
    }

    func choose(_ url: URL, page: Int = 1) {
        clear()
        state = .reading(ScanRequest(url: url, number: page))
    }

    func clear(_ failure: ScanFailure? = nil) {
        if let id = request?.id {
            Task { await scanner.close(id) }
        }
        written = []
        state = failure.map(State.failed) ?? .empty
    }

    func changed(_ id: UUID) {
        guard request?.id == id else { return }
        if !written.isEmpty { kept = written }
        clear(.changed)
    }

    /// Follows the owner's changes, so they are not lost when the page goes away. Call it with none once they are saved.
    func follow(_ drafts: [NoteDraft], of id: UUID) {
        if request?.id == id { written = drafts.compactMap(KeptStep.init) }
    }

    func letGo() { kept = [] }

    func load() async {
        guard case let .reading(input) = state else { return }
        let id = input.id
        do {
            let page = try await scanner.read(input) { [weak self] in
                Task { @MainActor [weak self] in self?.changed(id) }
            }
            guard request?.id == id, !Task.isCancelled else {
                await scanner.close(id)
                return
            }
            state = .page(input, page)
        } catch {
            if request?.id == id && !Task.isCancelled { clear(error as? ScanFailure ?? .access) }
        }
    }
}
#endif
