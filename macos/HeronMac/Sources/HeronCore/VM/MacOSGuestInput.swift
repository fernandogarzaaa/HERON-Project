import AppKit
import Foundation
import Virtualization

/// Pointer, keyboard, and screenshot for one `VZVirtualMachineView`.
/// Events are delivered to that view. Nothing here posts to the host desktop.
@MainActor
public final class MacOSViewDisplay: MacOSGuestDisplay {
    public let displayWidth: Int
    public let displayHeight: Int
    private let view: VZVirtualMachineView

    public init(view: VZVirtualMachineView, width: Int = MacOSVMPlanner.displayWidth, height: Int = MacOSVMPlanner.displayHeight) {
        self.view = view
        displayWidth = width
        displayHeight = height
        view.capturesSystemKeys = false
        view.automaticallyReconfiguresDisplay = false
    }

    public func screenshotPNG() throws -> Data {
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1 else {
            throw VMError.unavailable("the macOS desktop console is not open, so Heron will not touch the host")
        }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw VMError.unavailable("the guest display could not be read")
        }
        view.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw VMError.unavailable("the guest display could not be read")
        }
        return png
    }

    public func click(x: Int, y: Int, count: Int) throws {
        let point = try windowPoint(x: x, y: y)
        for phase in [NSEvent.EventType.leftMouseDown, NSEvent.EventType.leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: phase, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: count, clickCount: count, pressure: 1) else {
                throw VMError.unavailable("could not build a guest pointer event")
            }
            if phase == .leftMouseDown {
                view.mouseDown(with: event)
            } else {
                view.mouseUp(with: event)
            }
        }
    }

    public func scroll(dx: Int, dy: Int) throws {
        let point = try windowPoint(x: displayWidth / 2, y: displayHeight / 2)
        let event = NSEvent.scrollWheelEvent(withPhase: .began, momentumPhase: [], location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0, context: nil, hasPreciseScrollingDeltas: true, scrollingDeltaX: CGFloat(dx), scrollingDeltaY: CGFloat(dy), scrollingDeltaZ: 0)
        view.scrollWheel(with: event)
    }

    public func typeText(_ text: String) throws {
        for character in text {
            if character == "\n" || character == "\r" {
                try pressKey("return")
                continue
            }
            let token = String(character)
            if (try? GuestKeyParser.parse(token)) != nil {
                try send(try GuestKeyParser.parse(token))
            } else {
                try send(GuestKeystroke(characters: token, keyCode: 0, command: false, option: false, control: false, shift: false))
            }
        }
    }

    public func pressKey(_ key: String) throws {
        try send(try GuestKeyParser.parse(key))
    }

    private func send(_ stroke: GuestKeystroke) throws {
        var flags: NSEvent.ModifierFlags = []
        if stroke.command { flags.insert(.command) }
        if stroke.option { flags.insert(.option) }
        if stroke.control { flags.insert(.control) }
        if stroke.shift { flags.insert(.shift) }
        for phase in [NSEvent.EventType.keyDown, NSEvent.EventType.keyUp] {
            guard let event = NSEvent.keyEvent(with: phase, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: stroke.characters, charactersIgnoringModifiers: stroke.characters, isARepeat: false, keyCode: stroke.keyCode) else {
                throw VMError.unavailable("could not build a guest key event")
            }
            if phase == .keyDown {
                view.keyDown(with: event)
            } else {
                view.keyUp(with: event)
            }
        }
    }

    private func windowPoint(x: Int, y: Int) throws -> NSPoint {
        let flipped = try GuestPointer.viewPoint(x: x, y: y, width: displayWidth, height: displayHeight)
        let scaleX = view.bounds.width > 1 ? view.bounds.width / CGFloat(displayWidth) : 1
        let scaleY = view.bounds.height > 1 ? view.bounds.height / CGFloat(displayHeight) : 1
        let local = NSPoint(x: (CGFloat(flipped.x) + 0.5) * scaleX, y: (CGFloat(flipped.y) + 0.5) * scaleY)
        return view.convert(local, to: nil)
    }
}
