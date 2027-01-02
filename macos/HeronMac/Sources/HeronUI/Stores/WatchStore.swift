import Foundation
import Observation
import HeronCore

@MainActor
@Observable
public final class WatchStore {
    public private(set) var settings: WatchSettings?
    public private(set) var error: String?
    private(set) var saving = false
    @ObservationIgnored var onForgotten: () async -> Void = {}
    @ObservationIgnored private var revision = 0
    private let client: any CoreClientProtocol

    init(client: any CoreClientProtocol) {
        self.client = client
    }

    public func load() async {
        guard !saving else { return }
        revision += 1
        let request = revision
        do {
            let result = try await client.watching()
            if request == revision { apply(result) }
        } catch {
            guard request == revision else { return }
            settings = nil
            if !calledOff(error) { self.error = describe(error) }
        }
    }

    public func setExcluded(_ bundles: [String]) async {
        guard !saving else { return }
        revision += 1
        saving = true
        defer { saving = false }
        do {
            apply(try await client.setWatching(WatchChange(exclude: bundles)))
        } catch {
            self.error = describe(error)
        }
    }

    public func forget() async {
        guard !saving else { return }
        revision += 1
        saving = true
        defer { saving = false }
        do {
            apply(try await client.forgetWatched())
            await onForgotten()
        } catch {
            self.error = describe(error)
        }
    }

    private func apply(_ old: WatchSettings) {
        error = nil
        // Older cores return capture switches alongside the exclusions.
        settings = WatchSettings(exclude: old.exclude, held: old.held, retentionDays: old.retentionDays)
    }
}
