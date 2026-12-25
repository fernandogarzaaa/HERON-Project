import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import HeronCore

/// The real desktop (heron-computer-use.md §4.1, heron-copilot-display.md §2): Accessibility
/// reads and actions, `NSWorkspace` for apps. It lives in the app target so no test can make one
/// (G9), and it joins the fence when Harness2's fence is built (CQ6).
///
/// Default actions go through Accessibility and never move the pointer or take focus. The
/// `post…` calls are the step-card fallback.
final class SystemDesktop: Desktop, @unchecked Sendable {
    /// Elements of each app's last observation, by number.
    private var refs: [String: [Int: AXUIElement]] = [:]
    private let lock = NSLock()
    private let systemWide = AXUIElementCreateSystemWide()
    private let maxNodes = 2_000
    private let maxDepth = 40

    init() {
        AXUIElementSetMessagingTimeout(systemWide, 1.0)
    }

    /// Whether macOS trusts Heron with Accessibility. `prompt` shows the system's request.
    static func trusted(prompt: Bool) -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    // MARK: Apps

    func frontmostBundleID() -> String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    func appInfo(bundleID: String) -> AppInfo? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID), let bundle = Bundle(url: url) else { return nil }
        let info = bundle.infoDictionary ?? [:]
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? url.deletingPathExtension().lastPathComponent
        return AppInfo(name: name, category: info["LSApplicationCategoryType"] as? String)
    }

    func isRunning(bundleID: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

    func open(bundleID: String, activate: Bool) -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        let done = DispatchSemaphore(value: 0)
        // The completion runs on another queue: the answer goes through a locked box, never a captured var.
        let opened = OpenResult()
        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
            opened.set(app != nil && error == nil)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 10)
        return opened.value
    }

    // MARK: Reading

    private func app(_ bundleID: String) -> AXUIElement? {
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        let el = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 1.0)
        return el
    }

    private func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func string(_ el: AXUIElement, _ name: String) -> String {
        guard let v = attr(el, name) else { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    private func frame(_ el: AXUIElement) -> CGRect {
        var point = CGPoint.zero
        var size = CGSize.zero
        if let v = attr(el, "AXPosition"), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &point) }
        if let v = attr(el, "AXSize"), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgSize, &size) }
        return CGRect(origin: point, size: size)
    }

    private func children(_ el: AXUIElement) -> [AXUIElement] {
        (attr(el, "AXChildren") as? [AXUIElement]) ?? []
    }

    private func actions(_ el: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(el, &names) == .success, let list = (names as NSArray?) as? [String] else { return [] }
        return list
    }

    /// Global display bounds (top-left origin, as Accessibility reports frames).
    private func displays() -> [CGRect] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return ids.map { CGDisplayBounds($0) }
    }

    func observe(bundleID: String) -> ElementTree? {
        guard let appEl = app(bundleID) else { return nil }
        let windows = (attr(appEl, "AXWindows") as? [AXUIElement]) ?? []
        guard let window = (attr(appEl, "AXFocusedWindow").map { $0 as! AXUIElement }) ?? windows.first else { return nil }
        let focused = attr(appEl, "AXFocusedUIElement").map { $0 as! AXUIElement }
        let screens = displays()
        var elements: [ElementInfo] = []
        var map: [Int: AXUIElement] = [:]
        // Breadth-first, so a huge list doesn't starve the toolbar.
        var queue: [(AXUIElement, Int, Int?, Bool, Bool)] = children(window).map { ($0, 1, nil, false, false) }
        var index = 0
        let windowIsPanel = isFilePanel(window)
        let windowIsDialog = Self.isDialog(role: string(window, "AXRole"), subrole: string(window, "AXSubrole"))
        while index < queue.count, elements.count < maxNodes {
            let (el, depth, parent, inPanel, inDialog) = queue[index]
            index += 1
            let role = string(el, "AXRole")
            let subrole = string(el, "AXSubrole")
            let n = elements.count + 1
            let f = frame(el)
            let secure = subrole == "AXSecureTextField"
            let label = [string(el, "AXTitle"), string(el, "AXPlaceholderValue")].first { !$0.isEmpty } ?? ""
            let panel = inPanel || windowIsPanel || isFilePanel(el)
            let dialog = inDialog || windowIsDialog || Self.isDialog(role: role, subrole: subrole)
            let info = ElementInfo(n: n, role: role, subrole: subrole, label: label, identifier: string(el, "AXIdentifier"),
                                   description: string(el, "AXDescription"),
                                   // A secure field's value is never read.
                                   value: secure ? "" : String(string(el, "AXValue").prefix(400)),
                                   frame: f, actions: actions(el), focused: focused.map { CFEqual($0, el) } ?? false,
                                   onScreen: f.width > 0 && f.height > 0 && screens.contains { $0.intersects(f) },
                                   inFilePanel: panel, inDialog: dialog, inServicesMenu: false, parent: parent)
            elements.append(info)
            map[n] = el
            if depth < maxDepth {
                queue.append(contentsOf: children(el).map { ($0, depth + 1, n, panel, dialog) })
            }
        }
        lock.lock()
        refs[bundleID] = map
        lock.unlock()
        let appName = appInfo(bundleID: bundleID)?.name ?? bundleID
        return ElementTree(app: appName, bundleID: bundleID, window: string(window, "AXTitle"), windowCount: max(windows.count, 1),
                           windowFrame: frame(window), elements: elements)
    }

    private static func isDialog(role: String, subrole: String) -> Bool {
        role == "AXSheet" || subrole == "AXDialog" || subrole == "AXSystemDialog"
    }

    /// Open and save panels rename, move and delete files as Finder does.
    private func isFilePanel(_ el: AXUIElement) -> Bool {
        let id = string(el, "AXIdentifier").lowercased()
        return id.contains("savepanel") || id.contains("openpanel") || id == "save-panel" || id == "open-panel"
    }

    private func ref(_ bundleID: String, _ n: Int) -> AXUIElement? {
        lock.lock()
        defer { lock.unlock() }
        return refs[bundleID]?[n]
    }

    // MARK: Accessibility actions (no pointer, no focus)

    func perform(_ action: AXAction, element: Int, bundleID: String) -> Bool {
        guard let el = ref(bundleID, element) else { return false }
        return AXUIElementPerformAction(el, action.rawValue as CFString) == .success
    }

    func insertText(_ text: String, element: Int, bundleID: String) -> Bool {
        guard let el = ref(bundleID, element) else { return false }
        let before = string(el, "AXValue")
        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(el, "AXSelectedText" as CFString, &settable) == .success, settable.boolValue,
           AXUIElementSetAttributeValue(el, "AXSelectedText" as CFString, text as CFString) == .success {
            if string(el, "AXValue") != before || text.isEmpty { return true }
        }
        settable = false
        guard AXUIElementIsAttributeSettable(el, "AXValue" as CFString, &settable) == .success, settable.boolValue,
              AXUIElementSetAttributeValue(el, "AXValue" as CFString, (before + text) as CFString) == .success else { return false }
        return string(el, "AXValue").hasSuffix(text)
    }

    func scroll(element: Int, bundleID: String, direction: ScrollDirection, amount: Int) -> Bool {
        guard var el = ref(bundleID, element) else { return false }
        // Up to the scroll area, then its scroll bar's increment or decrement.
        for _ in 0..<20 where string(el, "AXRole") != "AXScrollArea" {
            guard let parent = attr(el, "AXParent") else { return false }
            el = parent as! AXUIElement
        }
        let vertical = direction == .up || direction == .down
        guard let barRef = attr(el, vertical ? "AXVerticalScrollBar" : "AXHorizontalScrollBar") else { return false }
        let bar = barRef as! AXUIElement
        let action = (direction == .down || direction == .right) ? "AXIncrement" : "AXDecrement"
        var ok = true
        for _ in 0..<max(1, min(amount, 10)) { ok = ok && AXUIElementPerformAction(bar, action as CFString) == .success }
        return ok
    }

    func hitTest(_ point: CGPoint) -> DesktopHit? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &found) == .success, let el = found else { return nil }
        let label = [string(el, "AXTitle"), string(el, "AXPlaceholderValue")].first { !$0.isEmpty } ?? ""
        var pid: pid_t = 0
        let owner = AXUIElementGetPid(el, &pid) == .success ? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier : nil
        let ownerPid: Int32? = AXUIElementGetPid(el, &pid) == .success ? pid : nil
        return DesktopHit(element: ElementInfo(n: 0, role: string(el, "AXRole"), subrole: string(el, "AXSubrole"), label: label, frame: frame(el)),
                          bundleID: owner, pid: ownerPid)
    }

    func processID(bundleID: String) -> Int32? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier
    }

    func displayBounds() -> [CGRect] { displays() }

    func pasteboardText() -> String? { NSPasteboard.general.string(forType: .string) }

    // MARK: Posted input (fallback only, after a step card)

    func postClick(at point: CGPoint, right: Bool) -> Bool {
        guard let source = CGEventSource(stateID: .privateState) else { return false }
        let (down, up, button): (CGEventType, CGEventType, CGMouseButton) = right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        guard let d = CGEvent(mouseEventSource: source, mouseType: down, mouseCursorPosition: point, mouseButton: button),
              let u = CGEvent(mouseEventSource: source, mouseType: up, mouseCursorPosition: point, mouseButton: button) else { return false }
        d.post(tap: .cghidEventTap)
        u.post(tap: .cghidEventTap)
        return true
    }

    private static let keyCodes: [String: Int] = [
        "tab": kVK_Tab, "escape": kVK_Escape, "space": kVK_Space, "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow,
        "right": kVK_RightArrow, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown, "return": kVK_Return,
        "enter": kVK_ANSI_KeypadEnter, "delete": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "f": kVK_ANSI_F, "i": kVK_ANSI_I, "n": kVK_ANSI_N, "s": kVK_ANSI_S,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "x": kVK_ANSI_X, "z": kVK_ANSI_Z,
    ]

    func postKey(_ chord: KeyChord, bundleID: String) -> Bool {
        guard KeyChords.allowed(chord), let code = Self.keyCodes[chord.key],
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier,
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false) else { return false }
        var flags: CGEventFlags = []
        if chord.cmd { flags.insert(.maskCommand) }
        if chord.shift { flags.insert(.maskShift) }
        down.flags = flags
        up.flags = flags
        // To the target app's process, not whatever has focus.
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    // MARK: Windows

    func moveWindow(bundleID: String, to frame: CGRect) -> Bool {
        guard let appEl = app(bundleID),
              let window = (attr(appEl, "AXFocusedWindow").map { $0 as! AXUIElement }) ?? (attr(appEl, "AXWindows") as? [AXUIElement])?.first else { return false }
        var origin = frame.origin
        var size = frame.size
        guard let position = AXValueCreate(.cgPoint, &origin), let extent = AXValueCreate(.cgSize, &size) else { return false }
        // Position, then size, then position again: some apps clamp the size to the old screen.
        let a = AXUIElementSetAttributeValue(window, "AXPosition" as CFString, position)
        _ = AXUIElementSetAttributeValue(window, "AXSize" as CFString, extent)
        let b = AXUIElementSetAttributeValue(window, "AXPosition" as CFString, position)
        return a == .success || b == .success
    }

    // MARK: State

    func secureInputOn() -> Bool { IsSecureEventInputEnabled() }

    func secondsSinceUserInput() -> TimeInterval {
        // kCGAnyInputEventType. PT-C3: whether posted events from a private source leave this alone.
        guard let any = CGEventType(rawValue: ~0) else { return .infinity }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any)
    }
}

/// `open`'s answer, written by NSWorkspace's completion queue and read after the wait.
private final class OpenResult: @unchecked Sendable {
    private let lock = NSLock()
    private var ok = false

    func set(_ value: Bool) {
        lock.lock()
        ok = value
        lock.unlock()
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ok
    }
}
