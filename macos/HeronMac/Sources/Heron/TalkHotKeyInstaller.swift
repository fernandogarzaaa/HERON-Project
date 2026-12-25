import Carbon
import Foundation

/// Registers Control-Option-T with the system. It needs no extra permission.
/// The in-app menu shortcut is the same chord, so Talk still works if registration fails.
enum TalkHotKeyInstaller {
    private static var hotKey: EventHotKeyRef?
    private static var handler: EventHandlerRef?
    static var onPress: (@MainActor () -> Void)?

    static func install(_ onPress: @escaping @MainActor () -> Void) {
        self.onPress = onPress
        guard hotKey == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), talkHotKeyCallback, 1, &spec, nil, &handler)
        RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(controlKey | optionKey), talkHotKeyID, GetApplicationEventTarget(), 0, &hotKey)
    }
}

private let talkHotKeyID = EventHotKeyID(signature: OSType(0x48726E54), id: 1)

private func talkHotKeyCallback(_ call: EventHandlerCallRef?, _ event: EventRef?, _ user: UnsafeMutableRawPointer?) -> OSStatus {
    var pressed = EventHotKeyID()
    guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                       MemoryLayout<EventHotKeyID>.size, nil, &pressed) == noErr,
          pressed.signature == talkHotKeyID.signature, pressed.id == talkHotKeyID.id else {
        // Another of Heron's hotkeys (Stop): let the next handler have it.
        return OSStatus(eventNotHandledErr)
    }
    Task { @MainActor in TalkHotKeyInstaller.onPress?() }
    return noErr
}
