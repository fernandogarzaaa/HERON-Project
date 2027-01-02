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
@available(macOS 15, *) struct Plain: View {
    @ObservedObject var box: Box
    @ViewBuilder var choices: some View { Text(verbatim: words).tag(1); Text(verbatim: "Second choice, a little longer").tag(2) }
    var body: some View {
        LabeledContent {
            Menu { Picker("Title here", selection: $box.value) { choices }.pickerStyle(.inline).labelsHidden() } label: {
                Group(subviews: Group { choices }) { all in ForEach(all) { c in if let tag = c.containerValues.tag(for: Int.self), tag == box.value { c } } }
            }.menuStyle(.button).buttonStyle(MenuFace(symbol: "chevron.down")).menuIndicator(.hidden)
            .accessibilityLabel { existing in Text("Title here"); existing }
        } label: { Text("Title here") }
    }
}
@MainActor func cases() -> [Case] {
    guard #available(macOS 15, *) else { return [] }
    return [
        Case(name: "HPicker") { b in AnyView(PopupOf(box: b)) },
        Case(name: "HPicker hidden outer") { b in AnyView(PopupOf(box: b).labelsHidden().accessibilityLabel("Outer")) },
        Case(name: "Plain") { b in AnyView(Plain(box: b)) },
        Case(name: "Plain hidden outer") { b in AnyView(Plain(box: b).labelsHidden().accessibilityLabel("Outer")) },
        Case(name: "HMenu") { b in AnyView(HMenu("More") { Button("One") { b.pressed += 1 } }) },
        Case(name: "HMenu outer") { b in AnyView(HMenu("More") { Button("One") { b.pressed += 1 } }.accessibilityLabel("Outer")) },
    ]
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
                print("CASE", c.name, scale)
                let app = AXUIElementCreateApplication(getpid())
                AXUIElementSetMessagingTimeout(app, 3)
                var found: [AXUIElement] = []
                onBackground {
                    for w in (ax(app, "AXWindows") as? [AXUIElement]) ?? [] { var f: [AXUIElement] = []; walk(w, 0, &f); found = f }
                }
                for e in found {
                    opened = "no"
                    var r = AXError.success
                    onBackground { r = AXUIElementPerformAction(e, "AXPress" as CFString) }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.8))
                    print("CASE    pressed by VoiceOver (\(r.rawValue)): opened [\(opened)] value \(box.value) pressed \(box.pressed)")
                }
            }
            if false {
                opened = ""
                let at = NSPoint(x: fit.width - 30, y: fit.height / 2)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                }
                let end = Date().addingTimeInterval(1.5)
                while Date() < end { if let e = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) { NSApp.sendEvent(e) } }
                line += "  opened [\(opened)] value \(box.value) maybe \(String(describing: box.maybe)) pressed \(box.pressed)"
                if c.name.hasPrefix("popup") { picture("_after") }
            }
            window.orderOut(nil)
        }
        print(line)
    }
}
setbuf(stdout, nil)
NSApplication.shared.setActivationPolicy(.regular)
NSApp.finishLaunching()
MainActor.assumeIsolated { run() }
