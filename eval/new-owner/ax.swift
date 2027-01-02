// The hands and eyes of the try-out: reads and presses what is on the screen through macOS accessibility, as
// VoiceOver does. Built on the spot: swiftc -O ax.swift -o ax
//
//   ax dump PID                  every element of the app's windows, one JSON object a line
//   ax press PID LABEL [ROLE]    presses the first enabled element with that label (exact, then a part of it)
//   ax focus PID LABEL [ROLE]    puts the keyboard there (a click when the element takes no focus)
//   ax write PID LABEL TEXT [ROLE]   puts TEXT in that box, in place of what is there, and looks whether it arrived
//   ax row PID LABEL             chooses the list row that has that label in it
//   ax close PID TITLE           closes the window with that title
//   ax show PID LABEL [ROLE]     scrolls it into view
//   ax menu PID TITLE TITLE...   chooses from the menu bar
//   ax type TEXT                 types into the app in front
//   ax key CODE [cmd] [shift] [ctrl] [alt]
//   ax front PID                 brings the app to the front, and says what is there when that fails
//
// Exit code 0: done. 1: not there, or it is switched off.
import AppKit
import ApplicationServices

func value(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var out: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &out) == .success ? out : nil
}
func string(_ e: AXUIElement, _ name: String) -> String {
    switch value(e, name) {
    case let s as String: return s
    case let n as NSNumber: return n.stringValue
    case let a as NSAttributedString: return a.string
    default: return ""
    }
}
func children(_ e: AXUIElement) -> [AXUIElement] { value(e, "AXChildren") as? [AXUIElement] ?? [] }
func frame(_ e: AXUIElement) -> CGRect {
    var point = CGPoint.zero, size = CGSize.zero
    if let p = value(e, "AXPosition") { AXValueGetValue(p as! AXValue, .cgPoint, &point) }
    if let s = value(e, "AXSize") { AXValueGetValue(s as! AXValue, .cgSize, &size) }
    return CGRect(origin: point, size: size)
}

struct Seen {
    let element: AXUIElement, role: String, labels: [String], value: String, enabled: Bool, window: String, depth: Int, sheet: Bool
}

/// Everything in the app's windows, top to bottom. The menu bar is left out: `menu` is for that.
func everything(_ pid: pid_t) -> [Seen] {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 10)
    var found: [Seen] = []
    func walk(_ e: AXUIElement, _ window: String, _ depth: Int, _ inSheet: Bool) {
        guard depth < 60, found.count < 6000 else { return }
        let role = string(e, "AXRole"), sheet = inSheet || ["AXSheet", "AXPopover", "AXMenu"].contains(role)
        var labels = ["AXTitle", "AXDescription", "AXPlaceholderValue", "AXHelp"].map { string(e, $0) }.filter { !$0.isEmpty }
        let text = string(e, "AXValue")
        // A menu that shows its choice can be found by that choice.
        if ["AXStaticText", "AXPopUpButton", "AXMenuButton"].contains(role), !text.isEmpty { labels.insert(text, at: 0) }
        found.append(Seen(element: e, role: role, labels: labels, value: String(text.prefix(2000)), enabled: (value(e, "AXEnabled") as? Bool) ?? true, window: window, depth: depth, sheet: sheet))
        for c in children(e) { walk(c, window, depth + 1, sheet) }
    }
    for window in value(app, "AXWindows") as? [AXUIElement] ?? [] { walk(window, string(window, "AXTitle"), 0, false) }
    return found
}

/// The front window comes first, and in it a sheet, an open menu or a question before the page behind it.
func find(_ pid: pid_t, _ label: String, _ role: String?) -> AXUIElement? {
    let all = everything(pid).filter { $0.enabled && (role == nil || $0.role == role) && $0.role != "AXWindow" }
    // Words on a page can equal a button's: what can be pressed comes before what can only be read.
    let rank = { (s: Seen) in (s.sheet ? 0 : 2) + (s.role == "AXStaticText" ? 1 : 0) }
    let order = (0..<4).flatMap { n in all.filter { rank($0) == n } }
    return (order.first { $0.labels.contains(label) } ?? order.first { $0.labels.contains { $0.contains(label) } })?.element
}

func click(_ e: AXUIElement) {
    let r = frame(e), at = CGPoint(x: r.midX, y: r.midY)
    for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        let e = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: at, mouseButton: .left)
        if kind != .mouseMoved { e?.setIntegerValueField(.mouseEventClickState, value: 1) }  // a list ignores a press without a count
        e?.flags = []
        e?.post(tap: .cghidEventTap)
        usleep(120_000)
    }
}

func done(_ ok: Bool) -> Never { exit(ok ? 0 : 1) }

let args = CommandLine.arguments
guard args.count > 2 else { print("see the top of ax.swift"); exit(2) }
let pid = pid_t(args[2]) ?? 0, label = args.count > 3 ? args[3] : "", role = args.count > 4 ? args[4] : nil

switch args[1] {
case "dump":
    guard AXIsProcessTrusted() else { FileHandle.standardError.write(Data("no accessibility permission\n".utf8)); exit(3) }
    for s in everything(pid) {
        let r = frame(s.element)
        let row: [String: Any] = ["window": s.window, "depth": s.depth, "role": s.role, "labels": s.labels, "value": s.value, "enabled": s.enabled,
                                  "frame": [r.minX, r.minY, r.width, r.height].map { $0.isFinite ? Int($0) : 0 }]
        print(String(data: try! JSONSerialization.data(withJSONObject: row), encoding: .utf8)!)
    }
case "press":
    guard let e = find(pid, label, role) else { done(false) }
    AXUIElementPerformAction(e, "AXScrollToVisible" as CFString)
    // A menu that stays open answers late, which is no failure.
    let answer = AXUIElementPerformAction(e, kAXPressAction as CFString)
    if answer != .success && answer != .cannotComplete { click(e) }
case "click":
    guard let e = find(pid, label, role) else { done(false) }
    AXUIElementPerformAction(e, "AXScrollToVisible" as CFString)
    click(e)
case "focus":
    guard let e = find(pid, label, role) else { done(false) }
    AXUIElementPerformAction(e, "AXScrollToVisible" as CFString)
    if AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) != .success || (value(e, "AXFocused") as? Bool) != true { click(e) }
case "write":
    let text = args.count > 4 ? args[4] : ""
    guard let e = find(pid, label, args.count > 5 ? args[5] : nil) else { done(false) }
    AXUIElementPerformAction(e, "AXScrollToVisible" as CFString)
    let before = string(e, "AXValue"), secret = string(e, "AXSubrole") == "AXSecureTextField"
    let arrived = { secret ? string(e, "AXValue").count == text.count : string(e, "AXValue").trimmingCharacters(in: .whitespacesAndNewlines) == text }
    AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    usleep(200_000)
    // As typing does, this goes through the box's own editor, so the app hears of it.
    var all = CFRange(location: 0, length: before.utf16.count)
    if let range = AXValueCreate(.cfRange, &all) { AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, range) }
    AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, text as CFString)
    usleep(300_000)
    if !arrived() {
        AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, text as CFString)
        usleep(300_000)
        print("the box took the text only as a whole: \(arrived())")
    }
    done(arrived())
case "row":
    guard var e = find(pid, label, "AXButton") ?? find(pid, label, nil) else { done(false) }
    AXUIElementPerformAction(e, "AXScrollToVisible" as CFString)
    while string(e, "AXRole") != "AXRow" {
        guard let parent = value(e, "AXParent"), string(e, "AXRole") != "AXWindow" else { done(false) }
        e = parent as! AXUIElement
    }
    AXUIElementSetAttributeValue(e, "AXSelected" as CFString, kCFBooleanTrue)
    usleep(300_000)
    if (value(e, "AXSelected") as? Bool) != true { click(e) }
case "close":
    guard let window = (value(AXUIElementCreateApplication(pid), "AXWindows") as? [AXUIElement] ?? []).first(where: { string($0, "AXTitle") == label }),
          let button = value(window, "AXCloseButton") else { done(false) }
    done(AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success)
case "why":
    // For the one who mends the try-out: what stands there, and what the screen has at that very point.
    guard let e = find(pid, label, role) else { done(false) }
    var names: CFArray?, over: AXUIElement?
    AXUIElementCopyActionNames(e, &names)
    let r = frame(e)
    AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(r.midX), Float(r.midY), &over)
    print("\(string(e, "AXRole")) at \(r), actions \(names as? [String] ?? []), in front there: \(over.map { string($0, "AXRole") + " " + string($0, "AXTitle") + " " + string($0, "AXDescription") } ?? "nothing"), held keys \(CGEventSource.flagsState(.combinedSessionState).rawValue), pointer \(CGEvent(source: nil)?.location ?? .zero)")
case "show":
    guard let e = find(pid, label, role) else { done(false) }
    AXUIElementPerformAction(e, "AXScrollToVisible" as CFString)
case "menu":
    var here = value(AXUIElementCreateApplication(pid), "AXMenuBar").map { $0 as! AXUIElement }
    for title in args.dropFirst(3) {
        let items = here.map(children) ?? []
        // A menu bar item holds one menu, which holds the items.
        let level = items.count == 1 && string(items[0], "AXRole") == "AXMenu" ? children(items[0]) : items
        here = level.first { string($0, "AXTitle") == title }
    }
    guard let item = here, (value(item, "AXEnabled") as? Bool) != false else { done(false) }
    done([.success, .cannotComplete].contains(AXUIElementPerformAction(item, kAXPressAction as CFString)))
case "type":
    for c in args[2] {
        let units = Array(String(c).utf16)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            e?.post(tap: .cghidEventTap)
            usleep(6_000)
        }
    }
case "key":
    let flags: [String: CGEventFlags] = ["cmd": .maskCommand, "shift": .maskShift, "ctrl": .maskControl, "alt": .maskAlternate]
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(args[2]) ?? 0, keyDown: down)
        e?.flags = args.dropFirst(3).reduce(into: CGEventFlags()) { $0.formUnion(flags[$1] ?? []) }
        e?.post(tap: .cghidEventTap)
        usleep(20_000)
    }
    // Lets go of ⌘ and the others too, or the next press would count as one with ⌘ held down.
    let free = CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: false)
    free?.type = .flagsChanged
    free?.flags = []
    free?.post(tap: .cghidEventTap)
case "front":
    NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    usleep(300_000)
    let front = NSWorkspace.shared.frontmostApplication
    if front?.processIdentifier != pid { print("in front: \(front?.localizedName ?? "nothing"); keys allowed: \(CGPreflightPostEventAccess())") }
    done(front?.processIdentifier == pid)
default:
    exit(2)
}
