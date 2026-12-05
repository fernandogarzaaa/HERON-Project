import Foundation

/// UserDefaults suites named `heron.tests.<UUID>`. Tests used to leave one plist per
/// suite in `~/Library/Preferences`. `removeAll()` deletes every suite this process made.
enum TestDefaults {
    private static let lock = NSLock()
    private static var names: [String] = []

    static func make() -> UserDefaults {
        makeNamed().defaults
    }

    static func makeNamed() -> (name: String, defaults: UserDefaults) {
        let name = "heron.tests.\(UUID().uuidString)"
        lock.lock()
        names.append(name)
        lock.unlock()
        return (name, UserDefaults(suiteName: name)!)
    }

    static func removeAll() {
        lock.lock()
        let pending = names
        names.removeAll()
        lock.unlock()
        for name in pending {
            UserDefaults.standard.removePersistentDomain(forName: name)
        }
    }
}
