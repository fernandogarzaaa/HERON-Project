import Foundation
import Observation
import HeronCore

/// Settings › Voice: the voices that can be downloaded, and the one download. The core does the work, so it goes on when
/// Settings closes.
@MainActor @Observable
public final class VoicePackStore {
    public private(set) var listing: VoicePackListing?
    /// Why a download could not start or be followed. A download that failed says why in the listing.
    public private(set) var error: String?
    /// True from the press until the core answers, so a second press does nothing.
    public private(set) var isStarting = false

    @ObservationIgnored private let client: any CoreClientProtocol
    @ObservationIgnored private let sleep: (@Sendable (Duration) async throws -> Void)?
    /// New voices are on this Mac.
    @ObservationIgnored private let onChange: () async -> Void
    @ObservationIgnored private var following: Task<Void, Never>?

    init(client: any CoreClientProtocol, sleep: (@Sendable (Duration) async throws -> Void)?, onChange: @escaping () async -> Void) {
        self.client = client
        self.sleep = sleep
        self.onChange = onChange
    }

    public var isBusy: Bool { isStarting || listing?.isDownloading == true }

    /// The download, when it is for `want`.
    public func download(of want: VoiceWant) -> VoiceDownload? {
        guard let download = listing?.download, download.want == want else { return nil }
        return download
    }

    public func load() async {
        guard let next = try? await client.voicePacks() else { return }
        listing = next
        if next.isDownloading { follow() }
    }

    /// Download pressed, or Try again.
    public func start(_ want: VoiceWant) async {
        guard !isBusy else { return }
        isStarting = true
        error = nil
        do {
            listing = try await client.downloadVoices(want)
            isStarting = false
            follow()
        } catch {
            isStarting = false
            self.error = describe(error)
        }
    }

    public func remove(_ want: VoiceWant) async {
        guard !isBusy else { return }
        error = nil
        do { listing = try await client.removeVoices(want) } catch { self.error = describe(error) }
        await onChange()
    }

    public func cancel() async {
        do { try await client.cancelVoiceDownload() } catch CoreError.notFound {} catch { self.error = describe(error) }
        if let next = try? await client.voicePacks() { listing = next }
    }

    /// Waits for the download to end (for tests).
    func settled() async { await following?.value }

    private func follow() {
        guard following == nil else { return }
        following = Task { [weak self] in
            // Again when another one started while the voices were read.
            repeat { await self?.poll() } while self?.listing?.isDownloading == true && !Task.isCancelled
            self?.following = nil
        }
    }

    private func poll() async {
        var misses = 0
        while listing?.isDownloading == true {
            do { if let sleep { try await sleep(.milliseconds(400)) } else { try await Task.sleep(for: .milliseconds(400)) } } catch { return }
            do {
                listing = try await client.voicePacks()
                misses = 0
            } catch {
                misses += 1
                guard misses < 10 else {
                    listing?.download = nil
                    self.error = describe(error)
                    return
                }
            }
        }
        // Also after a failed or cancelled one: the voices that arrived before it are here.
        await onChange()
    }
}
