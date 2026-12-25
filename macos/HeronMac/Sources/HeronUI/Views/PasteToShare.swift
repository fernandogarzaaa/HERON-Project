import AppKit
import SwiftUI

extension View {
    /// Lets ⌘V in the focused text box share a picture or files. A text box takes only words, so without this
    /// ⌘V does nothing for a screenshot. `isActive` says whether the box is where a paste would go.
    func pasteToShare(isActive: Bool, share: @escaping @MainActor () -> Void) -> some View {
        modifier(PasteToShare(isActive: isActive, share: share))
    }
}

private struct PasteToShare: ViewModifier {
    let isActive: Bool
    let share: @MainActor () -> Void
    @State private var keys = PasteKeys()

    func body(content: Content) -> some View {
        content
            .onChange(of: isActive, initial: true) { _, isActive in
                if isActive { keys.watch(share) } else { keys.stop() }
            }
            .onDisappear { keys.stop() }
    }
}

/// Sees ⌘V before the text box does, and only while it is told to watch.
@MainActor
final class PasteKeys {
    private var monitor: Any?

    func watch(_ share: @escaping @MainActor () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // AppKit calls this on the main thread.
            let isTaken = MainActor.assumeIsolated { Self.take(event, share: share) }
            return isTaken ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Whether the key press was a paste of something to share. Every other key, and words, go on to the text box.
    static func take(_ event: NSEvent, from pasteboard: NSPasteboard = .general, share: @MainActor () -> Void) -> Bool {
        guard isPaste(event), AttachmentReader.isToShare(pasteboard) else { return false }
        // Holding the keys down shares once.
        if !event.isARepeat { share() }
        return true
    }

    private static func isPaste(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return false }
        // The letter with ⌘ held, as menus read it: some keyboards type another one without it.
        return (event.characters(byApplyingModifiers: .command) ?? event.charactersIgnoringModifiers)?.lowercased() == "v"
    }
}
