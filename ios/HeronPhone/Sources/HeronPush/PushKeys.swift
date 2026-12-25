import Foundation
import Security

/// The keys notifications are opened with, one for each paired computer.
public protocol PushKeys: Sendable {
    /// The computer's key, made when there is none yet.
    func key(for computer: String) throws -> Data
    func forget(_ computer: String)
}

/// The Keychain, shared by the app and the part of it that opens notifications.
public struct KeychainPushKeys: PushKeys {
    public struct Failed: Error { public let status: OSStatus }

    private let group: String

    /// `group` is the app group both parts have. Both name it in their Info.plist.
    public init(group: String = Bundle.main.object(forInfoDictionaryKey: "HeronGroup") as? String ?? "") { self.group = group }

    private var items: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.heron.phone.push", kSecAttrAccessGroup: group, kSecUseDataProtectionKeychain: true]
    }

    public func all() -> [String: Data] {
        var found: CFTypeRef?
        let query = items.merging([kSecReturnData: true, kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let list = found as? [[CFString: Any]] else { return [:] }
        return list.reduce(into: [:]) { keys, item in
            if let id = item[kSecAttrAccount] as? String, let key = item[kSecValueData] as? Data { keys[id] = key }
        }
    }

    public func key(for computer: String) throws -> Data {
        if let key = all()[computer] { return key }
        var key = Data(count: 32)
        let made = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard made == errSecSuccess else { throw Failed(status: made) }
        // Notifications also come while the phone is locked.
        let new = items.merging([kSecAttrAccount: computer, kSecValueData: key, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        let status = SecItemAdd(new as CFDictionary, nil)
        // Someone else asked at the same time and was first.
        if status == errSecDuplicateItem, let key = all()[computer] { return key }
        guard status == errSecSuccess else { throw Failed(status: status) }
        return key
    }

    public func forget(_ computer: String) { SecItemDelete(items.merging([kSecAttrAccount: computer]) { $1 } as CFDictionary) }
}
