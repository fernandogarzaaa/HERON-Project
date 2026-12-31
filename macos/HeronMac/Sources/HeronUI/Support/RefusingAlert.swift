import AppKit

public extension NSAlert {
    /// Return and Escape press `refusal`, and it has the focus: a key meant for another window approves nothing.
    /// Called once all the alert's buttons are there.
    @MainActor func answersKeys(with refusal: NSButton) {
        for button in buttons { button.keyEquivalent = "" }
        refusal.keyEquivalent = "\r"
        layout()
        // A button has one key, so Escape needs its own.
        let escape = NSButton(title: "", target: refusal, action: #selector(NSButton.performClick(_:)))
        escape.keyEquivalent = "\u{1b}"
        escape.isBordered = false
        escape.frame = .zero
        escape.refusesFirstResponder = true
        escape.setAccessibilityElement(false)
        window.contentView?.addSubview(escape)
        window.initialFirstResponder = refusal
        window.makeFirstResponder(refusal)
    }
}
