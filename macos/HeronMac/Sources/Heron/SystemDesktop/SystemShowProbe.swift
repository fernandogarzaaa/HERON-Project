import AppKit
import ApplicationServices
import Carbon
import HeronCore

/// Follows the mouse and the keyboard while the owner shows Heron a task, and looks up the names of what was clicked. It only
/// listens, on a thread of its own, and only between Start and Stop. It lives in the app target so no test can make one.
///
/// A field that is a password field, or can't be told not to be one, gives no text. macOS sends no keys at all while
/// Secure Input is on, which password fields turn on.
final class SystemShowProbe: ShowProbe, @unchecked Sendable {
    /// Guards everything below it.
    private let lock = NSLock()
    private var tape = ShowTape()
    private var exclude: [String] = []
    private var on = false
    private var paused = false
    private var port: CFMachPort?
    /// A mouse button that is down, and what is under it.
    private var pressed: (at: CGPoint, spot: ShownSpot, role: String)?
    /// Keys that arrive just after a password field may still belong to it.
    private var secretUntil = Date.distantPast

    private let system: AXUIElement = {
        let el = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(el, 0.25)
        return el
    }()

    var canSee: Bool { SystemDesktop.trusted(prompt: false) }
    var canHear: Bool { CGPreflightListenEventAccess() }

    func requestAccess() {
        if !canSee { _ = SystemDesktop.trusted(prompt: true) }
        if !canHear { _ = CGRequestListenEventAccess() }
    }

    func start(exclude: [String]) -> Bool {
        lock.withLock {
            guard !on else { return false }
            guard port != nil || listen() else { return false }
            tape = ShowTape(exclude: exclude)
            self.exclude = exclude
            pressed = nil
            secretUntil = .distantPast
            paused = false
            on = true
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return true
        }
    }

    func pause(_ on: Bool) {
        lock.withLock {
            guard self.on else { return }
            paused = on
            pressed = nil
            if let port { CGEvent.tapEnable(tap: port, enable: !on) }
        }
    }

    func status() -> (ShowTape.Status, isFull: Bool) {
        // Looked up outside the lock: another app may be slow to answer.
        let window = Self.front()
        let secure = IsSecureEventInputEnabled()
        return lock.withLock {
            if on, !paused, let window {
                if secure { tape.hush(ShownSpot(window: window, isSecret: true)) } else { tape.look(at: window) }
            }
            return (tape.status, isFull: tape.isFull)
        }
    }

    func stop() -> [ShownAction] {
        lock.withLock {
            on = false
            pressed = nil
            if let port { CGEvent.tapEnable(tap: port, enable: false) }
            let out = tape.actions
            tape = ShowTape()
            return out
        }
    }

    // MARK: The tap

    /// Called with the lock held. The tap stays for as long as the app runs, and is off outside a showing.
    private func listen() -> Bool {
        // `self` lives as long as the app.
        let me = Unmanaged.passUnretained(self).toOpaque()
        let kinds: [CGEventType] = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .keyDown]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << CGEventMask($1.rawValue) }
        guard let made = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask,
                                           callback: { _, type, event, me in
                                               if let me { Unmanaged<SystemShowProbe>.fromOpaque(me).takeUnretainedValue().heard(type, event) }
                                               return Unmanaged.passUnretained(event)
                                           }, userInfo: me) else { return false }
        port = made
        let source = CFMachPortCreateRunLoopSource(nil, made, 0)
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CFRunLoopRun()
        }
        thread.name = "Heron show listener"
        thread.start()
        return true
    }

    private func heard(_ type: CGEventType, _ event: CGEvent) {
        let (listening, exclude) = lock.withLock { (on && !paused, self.exclude) }
        guard listening else { return }
        switch type {
        case .tapDisabledByTimeout:
            lock.withLock { if on, !paused, let port { CGEvent.tapEnable(tap: port, enable: true) } }
        case .leftMouseDown, .rightMouseDown:
            // The second press of a double click says nothing new.
            guard event.getIntegerValueField(.mouseEventClickState) <= 1 else { return keep { $0.pressed = nil } }
            let found = under(event.location, exclude: exclude)
            keep { me in
                me.pressed = nil
                guard let found else { return }
                if type == .rightMouseDown { me.tape.click(found.spot) } else { me.pressed = (event.location, found.spot, found.role) }
            }
        case .leftMouseUp:
            guard let from = lock.withLock({ pressed }) else { return }
            let to = event.location
            let moved = hypot(to.x - from.at.x, to.y - from.at.y) > 8
            // A menu item is often chosen by letting go on it, and it may be gone after a plain click.
            let end = moved ? under(to, exclude: exclude) : nil
            keep { me in
                me.pressed = nil
                if !moved {
                    if from.role != "AXMenuBarItem" { me.tape.click(from.spot, menu: from.role == "AXMenuItem") }
                } else if let end, end.role == "AXMenuItem" {
                    me.tape.click(end.spot, menu: true)
                } else if let end, !Self.selects.contains(from.role), !from.spot.name.isEmpty, end.spot.name != from.spot.name {
                    me.tape.drag(from.spot, to: end.spot)
                }
            }
        case .keyDown: key(event, exclude: exclude)
        default: break
        }
    }

    /// Changes the tape, unless the showing was stopped or paused while a name was looked up.
    private func keep(_ change: (SystemShowProbe) -> Void) {
        lock.withLock { if on, !paused { change(self) } }
    }

    /// Dragging in these selects, scrolls or resizes. It moves nothing.
    private static let selects: Set<String> = [
        "AXTextArea", "AXTextField", "AXStaticText", "AXWebArea", "AXScrollBar", "AXScrollArea", "AXValueIndicator", "AXSlider", "AXSplitter",
        "AXWindow", "AXToolbar", "AXGrowArea", "AXGroup", "AXMenuBarItem",
    ]

    private func key(_ event: CGEvent, exclude: [String]) {
        guard let spot = focus(exclude: exclude) else { return }
        let command = event.flags.contains(.maskCommand), control = event.flags.contains(.maskControl)
        var length = 0
        var units = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
        let text = String(decoding: units.prefix(length), as: UTF16.self)
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        keep { me in
            var spot = spot
            if spot.isSecret { me.secretUntil = Date().addingTimeInterval(0.5) } else if Date() < me.secretUntil { spot.isSecret = true }
            if command || control {
                guard let name = Self.shortcut(text, event.flags) else { return }
                me.tape.key(name, in: spot)
            } else if code == kVK_Return || code == kVK_ANSI_KeypadEnter {
                me.tape.key("Return", in: spot)
            } else if code == kVK_Delete {
                me.tape.backspace(in: spot)
            } else if !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }) {
                me.tape.type(text, in: spot)
            }
        }
    }

    /// "⇧⌘S". Nil for keys that have no name here, such as the arrows.
    private static func shortcut(_ text: String, _ flags: CGEventFlags) -> String? {
        guard var scalar = text.unicodeScalars.first, text.unicodeScalars.count == 1 else { return nil }
        // With Control held, a letter arrives as the control character it stands for.
        if (1...26).contains(scalar.value), let letter = Unicode.Scalar(scalar.value + 64) { scalar = letter }
        guard !CharacterSet.controlCharacters.contains(scalar), !(0xF700...0xF8FF).contains(scalar.value) else { return nil }
        let marks: [(CGEventFlags, String)] = [(.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘")]
        return marks.filter { flags.contains($0.0) }.map(\.1).joined() + String(Character(scalar)).uppercased()
    }

    // MARK: Looking up names

    /// What is at a point on the screen. Nil for Heron's own windows.
    private func under(_ point: CGPoint, exclude: [String]) -> (spot: ShownSpot, role: String)? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, let element = found else {
            return Self.front().map { (ShownSpot(window: $0), "") }
        }
        guard let window = Self.window(of: element) else { return nil }
        // Nothing more is read from a window that is left out.
        guard !ShowTape.leavesOut(window, exclude: exclude) else { return (ShownSpot(window: window), "") }
        return (ShownSpot(window: window, name: Self.name(of: element)), Self.string(element, "AXRole"))
    }

    /// The field that takes the keys. Nil while Heron itself has them.
    private func focus(exclude: [String]) -> ShownSpot? {
        guard let front = Self.front() else { return nil }
        guard !ShowTape.leavesOut(front, exclude: exclude) else { return ShownSpot(window: front, isSecret: true) }
        guard !IsSecureEventInputEnabled(), let element = Self.element(system, "AXFocusedUIElement") else { return ShownSpot(window: front, isSecret: true) }
        var subrole: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, "AXSubrole" as CFString, &subrole)
        let known = result == .success || result == .noValue || result == .attributeUnsupported
        guard known, subrole as? String != "AXSecureTextField" else { return ShownSpot(window: front, isSecret: true) }
        return ShownSpot(window: front, name: Self.name(of: element))
    }

    private static func front() -> FrontWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return window(app, holding: nil)
    }

    private static func window(of element: AXUIElement) -> FrontWindow? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return window(app, holding: element)
    }

    /// The app's window that holds `element`, or the one in front.
    private static func window(_ app: NSRunningApplication, holding element: AXUIElement?) -> FrontWindow? {
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier, let bundle = app.bundleIdentifier else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        let window = element.flatMap { self.element($0, "AXWindow") } ?? self.element(root, "AXFocusedWindow")
        return FrontWindow(app: app.localizedName ?? bundle, bundle: bundle, title: window.map { string($0, "AXTitle") } ?? "", pid: app.processIdentifier)
    }

    private static func element(_ from: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(from, attribute as CFString, &value) == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return "" }
        return value as? String ?? ""
    }

    /// What the owner would call it: its title, its label, or the text it shows. Never what is typed in a field.
    private static func name(of element: AXUIElement) -> String {
        var next: AXUIElement? = element
        // The words are often on the button around an icon, or on the row around a cell.
        for _ in 0..<4 {
            guard let here = next else { return "" }
            let role = string(here, "AXRole")
            if ["AXWindow", "AXWebArea", "AXApplication", "AXScrollArea"].contains(role) { return "" }
            var names = ["AXTitle", "AXDescription", "AXPlaceholderValue"].map { string(here, $0) }
            if let label = Self.element(here, "AXTitleUIElement") { names += [string(label, "AXValue"), string(label, "AXTitle")] }
            if role == "AXStaticText" { names.append(string(here, "AXValue")) }
            if ["AXRow", "AXCell", "AXButton", "AXLink"].contains(role) { names.append(words(in: here)) }
            if ["AXImage", "AXCell"].contains(role) { names.append((string(here, "AXFilename") as NSString).lastPathComponent) }
            if let name = names.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { return String(name.prefix(200)) }
            // A field without a name has none. What is around it is something else.
            if ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) { return "" }
            next = Self.element(here, "AXParent")
        }
        return ""
    }

    /// The first words shown inside an element, two levels down at most.
    private static func words(in element: AXUIElement, depth: Int = 0) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXChildren" as CFString, &value) == .success, let children = value as? [AXUIElement] else { return "" }
        for child in children.prefix(8) {
            if string(child, "AXRole") == "AXStaticText" {
                let words = string(child, "AXValue")
                if !words.isEmpty { return words }
            } else if depth < 2 {
                let words = words(in: child, depth: depth + 1)
                if !words.isEmpty { return words }
            }
        }
        return ""
    }
}
