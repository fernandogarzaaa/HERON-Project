import AppKit
import ApplicationServices
import SwiftUI

let words = "Prepare the handoff now"
@MainActor final class Box: ObservableObject { @Published var value = 1; @Published var maybe: Int? = nil; var pressed = 0 }
struct Case { let name: String; let view: (Box) -> AnyView }
struct PopupOf: View {
    @ObservedObject var box: Box
    var body: some View { HPicker("Title here", selection: $box.value) { Text(verbatim: words).tag(1); Text(verbatim: "Second choice, a little longer").tag(2) } }
}
struct Sectioned: View {
    @ObservedObject var box: Box
    var body: some View {
        HPicker("Title here", selection: $box.value) { Section("First part") { ForEach([5, 1], id: \.self) { Text("Number \($0)").tag($0) } }; Divider(); Section("Second part") { Text("Other").tag(2) } }
    }
}
struct Maybe: View {
    @ObservedObject var box: Box
    var body: some View { HPicker("Title here", selection: $box.maybe) { Text("Nobody").tag(Int?.none); Text("Plain tag").tag(3); Text("Optional tag").tag(Optional(4)) } }
}
struct Faced<S: PrimitiveButtonStyle>: View { let box: Box; let style: S; var body: some View { Menu("More") { Button("One") { box.pressed += 1 } }.menuStyle(.button).buttonStyle(style) } }
struct Under<Face: View, Native: View>: View {
    let symbol: String
    @ViewBuilder let native: Native
    @ViewBuilder let face: Face
    var body: some View {
        HStack(spacing: 6) { face; Image(systemName: symbol) }.font(HeronText.body).padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
            .overlay { native.frame(maxWidth: .infinity, maxHeight: .infinity).opacity(0.02) }
    }
}
struct RadioRep: View { let box: Box; var body: some View { PopupOf(box: box).labelsHidden().accessibilityRepresentation { PopupOf(box: box).labelsHidden() } } }
@MainActor func cases() -> [Case] {
    [
        Case(name: "under menu") { b in AnyView(Under(symbol: "chevron.down") { Menu("More of this") { Button("One") { b.pressed += 1 } } } face: { Text("More of this") }) },
        Case(name: "under popup") { b in AnyView(Under(symbol: "chevron.down") { Picker("Title here", selection: Binding(get: { b.value }, set: { b.value = $0 })) { Text(words).tag(1); Text("Second").tag(2) }.labelsHidden() } face: { Text(words) }) },
        Case(name: "HPicker hidden") { b in AnyView(PopupOf(box: b).labelsHidden()) },
        Case(name: "HMenu") { b in AnyView(HMenu("More") { Button("One") { b.pressed += 1 } }) },
        Case(name: "plain") { b in AnyView(Faced(box: b, style: .plain)) },
        Case(name: "bordered") { b in AnyView(Faced(box: b, style: .bordered)) },
        Case(name: "borderless") { b in AnyView(Faced(box: b, style: .borderless)) },
    ]
}
func act(_ pid: pid_t, _ action: String) {
    let app = AXUIElementCreateApplication(pid)
    var found: [AXUIElement] = []
    func look(_ e: AXUIElement) {
        if let r = ax(e, "AXRole") as? String, r == "AXPopUpButton" || r == "AXMenuButton" { found.append(e) }
        for c in (ax(e, "AXChildren") as? [AXUIElement]) ?? [] { look(c) }
    }
    for w in (ax(app, "AXWindows") as? [AXUIElement]) ?? [] { look(w) }
    guard let e = found.first else { print("CASE      nothing found"); return }
    var names: CFArray?
    AXUIElementCopyActionNames(e, &names)
    print("CASE     ", ax(e, "AXRole") ?? "-", "desc:", ax(e, "AXDescription") ?? "-", "title:", ax(e, "AXTitle") ?? "-", "actions:", (names as? [String]) ?? [], action, AXUIElementPerformAction(e, action as CFString).rawValue)
}
func ax(_ e: AXUIElement, _ name: String) -> AnyObject? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil }
func walk(_ e: AXUIElement, _ depth: Int, _ found: inout [AXUIElement]) {
    let role = ax(e, "AXRole") as? String ?? "-"
    print("CASE   ", String(repeating: "  ", count: depth), role, "title:", ax(e, "AXTitle") ?? "-", "desc:", ax(e, "AXDescription") ?? "-", "value:", ax(e, "AXValue") ?? "-")
    if role == "AXPopUpButton" || role == "AXMenuButton" { found.append(e) }
    for c in (ax(e, "AXChildren") as? [AXUIElement]) ?? [] { walk(c, depth + 1, &found) }
}
func onBackground(_ work: @escaping () -> Void) {
    var done = false
    Thread.detachNewThread { work(); DispatchQueue.main.async { done = true } }
    let end = Date().addingTimeInterval(8)
    while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
}
@MainActor func titles(_ menu: NSMenu) -> String { menu.items.map { ($0.state == .on ? "✓" : "") + ($0.isSeparatorItem ? "---" : $0.title) }.joined(separator: " | ") }
@MainActor func run() {
    print("VERSION trusted", AXIsProcessTrusted(), ProcessInfo.processInfo.operatingSystemVersionString)
    var opened = ""
    NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
        let menu = note.object as! NSMenu
        let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
            MainActor.assumeIsolated {
                menu.update()
                opened = titles(menu)
                if let last = menu.items.lastIndex(where: { !$0.isSeparatorItem && $0.isEnabled }) { menu.performActionForItem(at: last) }
                menu.cancelTracking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
    for c in cases() {
        var line = "CASE " + c.name.padding(toLength: 20, withPad: " ", startingAt: 0)
        for (scale, size) in [(1.0, ControlSize.regular), (1.35, .large)] {
            HeronText.scale = scale
            let box = Box()
            let host = NSHostingView(rootView: c.view(box).font(HeronText.body).controlSize(size).padding(8).fixedSize())
            let fit = host.fittingSize
            let window = NSWindow(contentRect: NSRect(x: 100, y: 300, width: fit.width, height: fit.height), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            line += " \(Int(fit.width - 16))x\(Int(fit.height - 16))"
            func picture(_ tag: String) {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) { print("PNG", "\(c.name) \(scale)\(tag)".replacingOccurrences(of: " ", with: "_"), data.base64EncodedString()) }
            }
            do {
                for action in ["AXPress", "AXShowMenu"] {
                    opened = "no"
                    NSApp.activate(ignoringOtherApps: true)
                    let press = Process()
                    press.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                    press.arguments = ["act", "\(getpid())", action]
                    try? press.run()
                    let end = Date().addingTimeInterval(2.5)
                    while Date() < end { if let e = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) { NSApp.sendEvent(e) } }
                    print("CASE", c.name, scale, action, "opened [\(opened)] value \(box.value) pressed \(box.pressed)")
                    if press.isRunning { press.terminate() }
                }
            }
            if scale > 1 { for x in [14.0, fit.width - 14.0] {
                opened = ""
                let at = NSPoint(x: x, y: fit.height / 2 + 9)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                }
                let end = Date().addingTimeInterval(1.5)
                while Date() < end { if let e = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) { NSApp.sendEvent(e) } }
                line += "  click [\(opened)] value \(box.value) pressed \(box.pressed)"
            }
            }
            window.orderOut(nil)
        }
        print(line)
    }
}
setbuf(stdout, nil)
if CommandLine.arguments.count == 4 { act(pid_t(CommandLine.arguments[2])!, CommandLine.arguments[3]); exit(0) }
NSApplication.shared.setActivationPolicy(.regular)
NSApp.finishLaunching()
MainActor.assumeIsolated { run() }
