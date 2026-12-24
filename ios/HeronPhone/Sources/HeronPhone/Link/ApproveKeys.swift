import Foundation
import LocalAuthentication
import Security

/// The secret that a yes needs, one for each paired computer. Without it the computer refuses the phone's yes.
public protocol ApproveKeys: Sendable {
    func save(_ key: String, for computer: String) throws
    /// Asks for the owner's face, finger or passcode, and gives the secret only then. Nil when the owner stopped.
    func read(for computer: String, why: String) async throws -> String?
    func forget(_ computer: String)
}

/// The Keychain, which itself keeps the secret shut until the owner shows a face, a finger or the passcode.
public struct KeychainApproveKeys: ApproveKeys {
    public struct Missing: LocalizedError {
        public var errorDescription: String? { "This phone can't say yes for this computer yet. Forget the computer here and pair it again." }
    }

    public init() {}

    private func item(_ computer: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.heron.phone.approve", kSecAttrAccount: computer, kSecUseDataProtectionKeychain: true]
    }

    public func save(_ key: String, for computer: String) throws {
        forget(computer)
        guard let lock = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, nil) else { throw KeychainVault.Failed(status: errSecParam) }
        let status = SecItemAdd(item(computer).merging([kSecValueData: Data(key.utf8), kSecAttrAccessControl: lock]) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainVault.Failed(status: status) }
    }

    public func read(for computer: String, why: String) async throws -> String? {
        // A context of its own each time, so one look at the phone never answers two questions.
        let context = LAContext()
        guard (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: why)) == true else { return nil }
        var found: CFTypeRef?
        let query = item(computer).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne, kSecUseAuthenticationContext: context]) { $1 }
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { throw Missing() }
        if status == errSecUserCanceled || status == errSecAuthFailed { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw KeychainVault.Failed(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    public func forget(_ computer: String) { SecItemDelete(item(computer) as CFDictionary) }
}
