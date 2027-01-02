import AppKit
import SwiftUI

struct Drawn: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(HeronText.body).padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
    }
}
let words = "Prepare the handoff now"
@MainActor struct Case { let name: String; let view: () -> AnyView }
func choices() -> some View { Group { Text(verbatim: words).tag(1); Text(verbatim: "Two").tag(2) }.nativeWords() }
@available(macOS 15, *) struct Composed: View {
    let title: String
    @State var selection = 1
    var body: some View {
        LabeledContent {
            Menu { Picker(title, selection: $selection) { choices() }.pickerStyle(.inline).labelsHidden() } label: {
                Group(subviews: choices()) { all in
                    ForEach(all) { one in if one.containerValues.tag(for: Int.self) == selection { one } }
                }
            }.menuStyle(.button).buttonStyle(Drawn()).fixedSize()
        } label: { Text(title).nativeWords() }
    }
}
@MainActor func cases() -> [Case] {
    func menu() -> some View { Menu(words: words) { Button("One") {} } }
    func picker(_ t: String = "Title here") -> some View { Picker(t, selection: .constant(1)) { choices() } }
    var all: [Case] = [
        Case(name: "menu native") { AnyView(menu()) },
        Case(name: "menu button+plain") { AnyView(menu().menuStyle(.button).buttonStyle(.plain)) },
        Case(name: "menu button+drawn") { AnyView(menu().menuStyle(.button).buttonStyle(Drawn())) },
        Case(name: "menu button+drawn no indicator") { AnyView(menu().menuStyle(.button).buttonStyle(Drawn()).menuIndicator(.hidden)) },
        Case(name: "menu button+bordered") { AnyView(menu().menuStyle(.button).buttonStyle(.bordered)) },
        Case(name: "menu button+borderless") { AnyView(menu().menuStyle(.button).buttonStyle(.borderless)) },
        Case(name: "menu borderlessButton") { AnyView(menu().menuStyle(.borderlessButton)) },
        Case(name: "menu Label drawn") { AnyView(Menu { Button("One") {} } label: { Label(words, systemImage: "waveform").nativeWords() }.menuStyle(.button).buttonStyle(Drawn())) },
        Case(name: "popup native") { AnyView(picker().labelsHidden()) },
        Case(name: "popup native titled") { AnyView(picker()) },
        Case(name: "popup drawn") { AnyView(picker().pickerStyle(.menu).buttonStyle(Drawn()).labelsHidden()) },
        Case(name: "popup plain") { AnyView(picker().pickerStyle(.menu).buttonStyle(.plain).labelsHidden()) },
        Case(name: "popup bordered") { AnyView(picker().pickerStyle(.menu).buttonStyle(.bordered).labelsHidden()) },
        Case(name: "radio") { AnyView(picker().pickerStyle(.radioGroup).labelsHidden()) },
        Case(name: "toggle") { AnyView(Toggle(isOn: .constant(true)) { Text(words).nativeWords() }) },
    ]
    if #available(macOS 15, *) {
        all.append(Case(name: "composed titled") { AnyView(Composed(title: "Title here")) })
        all.append(Case(name: "composed hidden") { AnyView(Composed(title: "Title here").labelsHidden()) })
    }
    return all
}
@MainActor func run() {
    print(ProcessInfo.processInfo.operatingSystemVersionString)
    let out = CommandLine.arguments[1]
    for c in cases() {
        var line = c.name.padding(toLength: 34, withPad: " ", startingAt: 0)
        for (scale, size) in [(1.0, ControlSize.regular), (1.35, .large)] {
            HeronText.scale = scale
            let host = NSHostingView(rootView: c.view().font(HeronText.body).controlSize(size).fixedSize().padding(8))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let fit = host.fittingSize
            line += " \(Int(fit.width - 16))x\(Int(fit.height - 16))"
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)/\(c.name) \(scale).png"))
            }
        }
        print(line)
    }
}
NSApplication.shared.setActivationPolicy(.accessory)
MainActor.assumeIsolated { run() }
