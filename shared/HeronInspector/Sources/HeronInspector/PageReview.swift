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
        state = failure.map(State.failed) ?? .empty
    }

    func changed(_ id: UUID) {
        if request?.id == id { clear(.changed) }
    }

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
