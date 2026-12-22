import AppKit
import ApplicationServices
import Carbon
import HeronCore
import ScreenCaptureKit
import Vision

/// Reads the front window for `Watcher`: its app and title, and its words with on-device text recognition, and what is typed. It lives in
/// the app target so no test can make one. Nothing is read until a switch is on.
final class SystemWatchProbe: WatchProbe {
    /// Nobody at the Mac: no key, click or movement for this long.
    private static let idleAfter: CFTimeInterval = 180

    var canReadTitles: Bool { SystemDesktop.trusted(prompt: false) }
    var canReadScreen: Bool { CGPreflightScreenCaptureAccess() }

    var canReadKeys: Bool { CGPreflightListenEventAccess() }

    private let keys = KeyListener()
    func listen(_ on: Bool) { keys.set(on && canReadKeys && canReadTitles) }
    func typed(into pid: Int32) -> String { keys.take(pid: pid) }

    func requestAccess(screen: Bool, keys: Bool) {
        if !canReadTitles { _ = SystemDesktop.trusted(prompt: true) }
        if screen, !canReadScreen { _ = CGRequestScreenCaptureAccess() }
        if keys, !canReadKeys { _ = CGRequestListenEventAccess() }
    }

    func front() async -> FrontWindow? {
        guard !Self.isAway(), let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
              bundle != Bundle.main.bundleIdentifier, bundle != "com.apple.loginwindow", bundle != "com.apple.ScreenSaver.Engine" else { return nil }
        return FrontWindow(app: app.localizedName ?? bundle, bundle: bundle, title: Self.title(of: app.processIdentifier), pid: app.processIdentifier)
    }

    private static func isAway() -> Bool {
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any], session["CGSSessionScreenIsLocked"] as? Bool == true { return true }
        let events: [CGEventType] = [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel]
        let idle = events.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
        return idle > idleAfter
    }

    private static func title(of pid: pid_t) -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXFocusedWindow" as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return "" }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, "AXTitle" as CFString, &title) == .success else { return "" }
        return title as? String ?? ""
    }

    func words(in window: FrontWindow) async -> String? {
        // A password is being typed somewhere.
        guard canReadScreen, !IsSecureEventInputEnabled() else { return nil }
        // Exactly the window whose title was checked, never another one of the same app.
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let target = content.windows.first(where: { $0.owningApplication?.processID == window.pid && $0.windowLayer == 0 && $0.title == window.title }) else { return nil }
        let config = SCStreamConfiguration()
        config.width = Int(min(target.frame.width * 2, 3_000))
        config.height = Int(min(target.frame.height * 2, 3_000))
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: config) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return nil }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return String(lines.joined(separator: "\n").prefix(4_000))
    }
}

/// Hears key presses while it is on, on a thread of its own, and only listens: it can't change or hold back a key.
/// macOS sends it nothing while Secure Input is on. It drops a key when the field in focus is a password field, or
/// can't be told not to be one.
private final class KeyListener: @unchecked Sendable {
    private let lock = NSLock()
    private var typed: [(pid: Int32, text: String)] = []
    private var on = false
    private var tap: CFMachPort?
    private static let maxHeld = 2_000

    func set(_ wanted: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard wanted != on else { return }
        on = wanted
        typed = []
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: wanted)
        } else if wanted {
            start()
        }
    }

    func take(pid: Int32) -> String {
        lock.withLock {
            let out = typed.filter { $0.pid == pid }.map(\.text).joined()
            typed = []
            return out
        }
    }

    /// Called with the lock held.
    private func start() {
        // `self` lives as long as the app: the probe that owns it does.
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                           eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                                           callback: { _, type, event, me in
                                               if let me { Unmanaged<KeyListener>.fromOpaque(me).takeUnretainedValue().heard(type, event) }
                                               return Unmanaged.passUnretained(event)
                                           }, userInfo: me) else {
            on = false
            return
        }
        tap = port
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CFRunLoopRun()
        }
        thread.name = "Heron key listener"
        thread.start()
    }

    private func heard(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout {
            lock.withLock { if on, let tap { CGEvent.tapEnable(tap: tap, enable: true) } }
            return
        }
        guard type == .keyDown, !event.flags.contains(.maskCommand), !event.flags.contains(.maskControl) else { return }
        guard !IsSecureEventInputEnabled(), Self.focusIsPlainText() else { return }
        var length = 0
        var units = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
        let text = String(decoding: units.prefix(length), as: UTF16.self)
        let pid = Int32(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID))
        lock.withLock {
            guard on else { return }
            if text == "\u{8}" || text == "\u{7F}" {
                if let last = typed.last, last.pid == pid { typed.removeLast() }
            } else if text == "\r" || text == "\t" {
                typed.append((pid, " "))
            } else if !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }) {
                typed.append((pid, text))
            }
            if typed.count > Self.maxHeld { typed.removeFirst(typed.count - Self.maxHeld) }
        }
    }

    private static func focusIsPlainText() -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.1)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, "AXFocusedUIElement" as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        var subrole: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(focused as! AXUIElement, "AXSubrole" as CFString, &subrole)
        guard result == .success || result == .noValue || result == .attributeUnsupported else { return false }
        return subrole as? String != "AXSecureTextField"
    }
}
