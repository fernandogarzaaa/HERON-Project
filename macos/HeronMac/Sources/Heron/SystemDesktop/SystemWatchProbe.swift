import AppKit
import ApplicationServices
import Carbon
import HeronCore
import ScreenCaptureKit
import Vision

/// Reads the front window for `Watcher`: its app and title, and its words with on-device text recognition. It lives in
/// the app target so no test can make one. Nothing is read until a switch is on.
final class SystemWatchProbe: WatchProbe {
    /// Nobody at the Mac: no key, click or movement for this long.
    private static let idleAfter: CFTimeInterval = 180

    var canReadTitles: Bool { SystemDesktop.trusted(prompt: false) }
    var canReadScreen: Bool { CGPreflightScreenCaptureAccess() }

    func requestAccess(screen: Bool) {
        if !canReadTitles { _ = SystemDesktop.trusted(prompt: true) }
        if screen, !canReadScreen { _ = CGRequestScreenCaptureAccess() }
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
