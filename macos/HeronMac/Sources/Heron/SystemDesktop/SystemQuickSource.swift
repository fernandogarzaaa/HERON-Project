import AppKit
import ApplicationServices
import Carbon
import HeronCore

/// Reads the selected text of the app in front through Accessibility, once per press of the shortcut. It never presses a
/// key, touches the clipboard or reads anything but the selection. It lives in the app target so no test can make one.
actor SystemQuickSource: QuickSource {
    private struct Target {
        let element: AXUIElement
        let app: String
        let bundle: String
        let text: String
        let range: CFRange?
        /// What `replace` put there.
        var replacement: String?
    }
    private var target: Target?

    nonisolated func requestAccess() { _ = SystemDesktop.trusted(prompt: true) }

    func read(excluded: [String]) async -> QuickReading {
        target = nil
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
              bundle != Bundle.main.bundleIdentifier else { return .nothing }
        let name = app.localizedName ?? bundle
        guard QuickRules.mayRead(app: name, bundle: bundle, excluded: excluded), !IsSecureEventInputEnabled() else { return .hidden }
        guard SystemDesktop.trusted(prompt: false) else { return .noAccess }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.4)
        var focused = Self.element(root, "AXFocusedUIElement")
        if focused == nil {
            // Apps built on Electron say nothing until they are asked to.
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            try? await Task.sleep(for: .milliseconds(150))
            focused = Self.element(root, "AXFocusedUIElement")
        }
        guard let focused else { return .nothing }
        AXUIElementSetMessagingTimeout(focused, 0.4)
        if Self.string(focused, "AXSubrole") == "AXSecureTextField" { return .hidden }
        guard let text = Self.selectedText(focused) else { return .nothing }
        var settable = DarwinBoolean(false)
        let range = Self.range(focused)
        let canReplace = range != nil && QuickRules.mayReplace(app: name, bundle: bundle)
            && AXUIElementIsAttributeSettable(focused, "AXSelectedText" as CFString, &settable) == .success && settable.boolValue
        guard let selection = QuickSelection(app: name, text: text, canReplace: canReplace) else { return .nothing }
        target = Target(element: focused, app: name, bundle: bundle, text: text, range: range)
        return .selected(selection)
    }

    func replace(with text: String) async -> QuickReplacement {
        guard let target, let range = target.range, QuickRules.mayReplace(app: target.app, bundle: target.bundle),
              !QuickRules.addsLines(text, over: target.text), !IsSecureEventInputEnabled(),
              let now = Self.range(target.element), now.location == range.location, now.length == range.length,
              Self.string(target.element, "AXSelectedText") == target.text,
              AXUIElementSetAttributeValue(target.element, "AXSelectedText" as CFString, text as CFString) == .success else { return .refused }
        // Some apps say yes and do nothing, so the new text is selected and read back.
        guard await Self.select(target.element, at: range.location, expecting: text) else { return .unsure }
        self.target?.replacement = text
        return .done
    }

    func putBack() async -> Bool {
        guard let target, let range = target.range, let replacement = target.replacement,
              await Self.select(target.element, at: range.location, expecting: replacement),
              AXUIElementSetAttributeValue(target.element, "AXSelectedText" as CFString, target.text as CFString) == .success,
              await Self.select(target.element, at: range.location, expecting: target.text) else { return false }
        self.target?.replacement = nil
        return true
    }

    // MARK: Accessibility

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? { value(element, name) as? String }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let found = value(element, name), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return (found as! AXUIElement)
    }

    private static func range(_ element: AXUIElement) -> CFRange? {
        guard let found = value(element, "AXSelectedTextRange"), CFGetTypeID(found) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(found as! AXValue, .cfRange, &range) ? range : nil
    }

    /// Text fields have it as `AXSelectedText`. Web pages have a range of markers, which is turned into text.
    private static func selectedText(_ element: AXUIElement) -> String? {
        if let text = string(element, "AXSelectedText"), !text.isEmpty { return text }
        guard let markers = value(element, "AXSelectedTextMarkerRange") else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString, markers, &out) == .success else { return nil }
        return out as? String
    }

    /// Selects as many characters as `text` has from `start`, and answers whether they are `text`.
    private static func select(_ element: AXUIElement, at start: CFIndex, expecting text: String) async -> Bool {
        var range = CFRange(location: start, length: text.utf16.count)
        guard let value = AXValueCreate(.cfRange, &range),
              AXUIElementSetAttributeValue(element, "AXSelectedTextRange" as CFString, value) == .success else { return false }
        for _ in 0..<5 {
            if string(element, "AXSelectedText") == text { return true }
            try? await Task.sleep(for: .milliseconds(60))
        }
        return false
    }
}
