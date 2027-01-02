import AppKit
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
@MainActor func cases() -> [Case] {
    [
        Case(name: "menu") { b in AnyView(HMenu(words) { Button("One") { b.pressed += 1 }; Button("Two") { b.pressed += 10 } }) },
        Case(name: "menu bare") { b in AnyView(HMenu(words, bare: true) { Button("One") { b.pressed += 1 }; Button("Two") { b.pressed += 10 } }) },
        Case(name: "menu symbol") { b in AnyView(HMenu { Button("One") { b.pressed += 1 }; Button("Two") { b.pressed += 10 } } label: { Label("Voice", systemImage: "waveform") }) },
        Case(name: "menu off") { b in AnyView(HMenu(words) { Button("One") {} }.disabled(true)) },
        Case(name: "popup") { b in AnyView(PopupOf(box: b).labelsHidden()) },
        Case(name: "popup titled") { b in AnyView(PopupOf(box: b)) },
        Case(name: "popup narrow") { b in AnyView(PopupOf(box: b).labelsHidden().frame(width: 130)) },
        Case(name: "popup sections") { b in AnyView(Sectioned(box: b).labelsHidden()) },
        Case(name: "popup none") { b in AnyView(Maybe(box: b).labelsHidden()) },
        Case(name: "popup plain tag") { b in b.maybe = 3; return AnyView(Maybe(box: b).labelsHidden()) },
        Case(name: "popup optional tag") { b in b.maybe = 4; return AnyView(Maybe(box: b).labelsHidden()) },
        Case(name: "popup form") { b in AnyView(Form { PopupOf(box: b) }.formStyle(.grouped).frame(width: 380, height: 90)) },
        Case(name: "radio") { b in AnyView(HRadios("T", selection: .constant(1)) { Text(words).tag(1); Text("Two").tag(2) }.labelsHidden()) },
    ]
}
@MainActor func titles(_ menu: NSMenu) -> String { menu.items.map { ($0.state == .on ? "✓" : "") + ($0.isSeparatorItem ? "---" : $0.title) }.joined(separator: " | ") }
@MainActor func run() {
    print("VERSION", ProcessInfo.processInfo.operatingSystemVersionString)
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
            picture("")
            if scale > 1, c.name != "radio", c.name != "menu off" {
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
