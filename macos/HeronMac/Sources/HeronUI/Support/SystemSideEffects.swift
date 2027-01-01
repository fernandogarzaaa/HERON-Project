import SwiftUI

/// Opens a page or a System Settings pane. Every view and store in HeronUI opens URLs through one of these. The
/// default records the URL and opens nothing, so previews and tests never reach the owner's browser. Only the app
/// target builds one with a handler that calls `NSWorkspace`.
public final class URLOpener: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    private let handler: (@Sendable (URL) -> Bool)?

    public init(handler: (@Sendable (URL) -> Bool)? = nil) { self.handler = handler }

    /// Every URL asked for, in order.
    public var recorded: [URL] { lock.withLock { urls } }

    @discardableResult
    public func open(_ url: URL) -> Bool {
        lock.withLock { urls.append(url) }
        return handler?(url) ?? true
    }

    func openWithoutRecording(_ url: URL) -> Bool {
        handler?(url) ?? false
    }
}

private struct URLOpenerKey: EnvironmentKey { static let defaultValue = URLOpener() }

public extension EnvironmentValues {
    var heronURLOpener: URLOpener {
        get { self[URLOpenerKey.self] }
        set { self[URLOpenerKey.self] = newValue }
    }
}

/// Real speaker and microphone work is refused while XCTest runs, unless `HERON_AUDIBLE_TESTS=1` asks for it.
public enum SystemSideEffects {
    public struct Refused: Error, LocalizedError {
        public let what: String
        public var errorDescription: String? { "\(what) is refused under test; set HERON_AUDIBLE_TESTS=1 to allow it" }
    }

    public static let audibleVariable = "HERON_AUDIBLE_TESTS"

    public static func isRunningTests(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        NSClassFromString("XCTestCase") != nil || environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil || environment["XCTestSessionIdentifier"] != nil
    }

    public static func audibleTestsAllowed(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment[audibleVariable] == "1"
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var refusedList: [String] = []

    /// What was refused so far, for a test to assert on.
    public static var refusals: [String] { lock.withLock { refusedList } }

    /// Throws when real hardware must not be touched. Call before building a real engine or synthesizer.
    public static func refuse(_ what: String, environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        guard isRunningTests(environment), !audibleTestsAllowed(environment) else { return }
        lock.withLock { refusedList.append(what) }
        throw Refused(what: what)
    }
}
