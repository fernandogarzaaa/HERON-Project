import CryptoKit
import Foundation

@MainActor
public struct PracticeShortcut {
    private let settings: UserDefaults
    private let key: String

    public init(settings: UserDefaults, owner: String) {
        self.settings = settings
        key = "OpenPractice." + Self.digest(owner)
    }

    public func forget() { settings.removeObject(forKey: key) }

    var selection: String? { settings.string(forKey: key) }

    func select(_ id: String) -> String {
        let value = Self.digest(id)
        settings.set(value, forKey: key)
        return value
    }

    static func digest(_ id: String) -> String {
        Data(SHA256.hash(data: Data(id.utf8))).base64EncodedString()
    }
}
