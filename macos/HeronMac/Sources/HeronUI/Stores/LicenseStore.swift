import Foundation
import Observation
import HeronCore

/// Settings › General › License: what is bought, and the key that says so.
@MainActor
@Observable
public final class LicenseStore {
    public let client: any CoreClientProtocol
    public private(set) var license: License?
    public private(set) var working = false
    public private(set) var error: String?
    /// The key being typed. It is forgotten once the core has it.
    public var key = ""

    public init(client: any CoreClientProtocol) { self.client = client }

    public var canAdd: Bool { !working && !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// A core that can't answer shows nothing: no screen may say "not bought" by mistake.
    public func load() async {
        if let read = try? await client.currentLicense() { license = read }
    }

    public func add() async {
        guard canAdd else { return }
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if await change({ try await $0.activateLicense(key: typed) }) { key = "" }
    }

    public func remove() async { _ = await change { try await $0.removeLicense() } }

    private func change(_ action: (any CoreClientProtocol) async throws -> License) async -> Bool {
        guard !working else { return false }
        working = true
        error = nil
        defer { working = false }
        do {
            license = try await action(client)
            return true
        } catch {
            self.error = describe(error)
            return false
        }
    }
}
