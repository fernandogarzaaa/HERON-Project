import Foundation
import Security

/// A computer this phone is paired with. `key` is this phone's own; the computer can end it at any time.
public struct Computer: Codable, Equatable, Identifiable, Sendable {
    /// The id the computer gave this phone.
    public var id: String
    public var name: String
    public var hosts: [String]
    public var port: Int
    public var fingerprint: String
    public var key: String
    public var relay: Relay?
    var practiceDeckID: String?

    public init(id: String, name: String, hosts: [String], port: Int, fingerprint: String, key: String, relay: Relay? = nil) {
        (self.id, self.name, self.hosts, self.port, self.fingerprint, self.key, self.relay) = (id, name, hosts, port, fingerprint, key, relay)
    }
}

/// Where the paired computers are kept.
public protocol ComputerVault: Sendable {
    func load() throws -> [Computer]
    func save(_ computers: [Computer]) throws
}

/// The Keychain, on this phone only: never in a backup, never on another device.
public struct KeychainVault: ComputerVault {
    public struct Failed: LocalizedError {
        let status: OSStatus
        public var errorDescription: String? { "This phone's Keychain refused (\(status)). Restart the phone and try again." }
    }

    private var item: [CFString: Any] {
        var item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.heron.phone.computers", kSecAttrAccount: "paired", kSecUseDataProtectionKeychain: true]
        // The share sheet sends by itself, so it reads them too. The key a yes is signed with stays with the app.
        if !AppGroup.computers.isEmpty { item[kSecAttrAccessGroup] = AppGroup.computers }
        return item
    }

    public init() {}

    public func load() throws -> [Computer] {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &found)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = found as? Data else { throw Failed(status: status) }
        return Self.computers(in: data)
    }

    /// One that can't be read doesn't take the others with it.
    static func computers(in data: Data) -> [Computer] {
        struct Entry: Decodable {
            var computer: Computer?
            init(from decoder: any Decoder) { computer = try? Computer(from: decoder) }
        }
        return ((try? JSONDecoder().decode([Entry].self, from: data)) ?? []).compactMap(\.computer)
    }

    public func save(_ computers: [Computer]) throws {
        // After the first unlock, so a notification can be opened while the phone is locked again.
        let value: [CFString: Any] = [kSecValueData: try JSONEncoder().encode(computers), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item.merging(value) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw Failed(status: status) }
    }
}
