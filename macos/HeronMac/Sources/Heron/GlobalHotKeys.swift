import Carbon
import Foundation

/// Key combinations that work while another app is in front. They need no permission. Each has an id, and a press runs
/// only the action of its own.
@MainActor
enum GlobalHotKeys {
    enum ID: UInt32 { case talk = 1, quick = 2 }

    fileprivate nonisolated static let signature = OSType(0x48726E54)
    private static var keys: [ID: EventHotKeyRef] = [:]
    private static var actions: [ID: @MainActor () -> Void] = [:]
    private static var handler: EventHandlerRef?

    /// Replaces what `id` had. False when macOS refuses the keys, because another app holds them.
    @discardableResult
    static func set(_ id: ID, key: Int, modifiers: Int, action: @escaping @MainActor () -> Void) -> Bool {
        remove(id)
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            guard InstallEventHandler(GetApplicationEventTarget(), hotKeyPressed, 1, &spec, nil, &handler) == noErr else { return false }
        }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key), UInt32(modifiers), EventHotKeyID(signature: signature, id: id.rawValue),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        keys[id] = ref
        actions[id] = action
        return true
    }

    static func remove(_ id: ID) {
        if let ref = keys.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        actions[id] = nil
    }

    fileprivate static func pressed(_ raw: UInt32) {
        if let id = ID(rawValue: raw) { actions[id]?() }
    }
}

private func hotKeyPressed(_ call: EventHandlerCallRef?, _ event: EventRef?, _ user: UnsafeMutableRawPointer?) -> OSStatus {
    var id = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                   MemoryLayout<EventHotKeyID>.size, nil, &id)
    // The key that stops Heron driving the Mac has a handler of its own. A press that isn't ours goes on to it.
    guard status == noErr, id.signature == GlobalHotKeys.signature else { return OSStatus(eventNotHandledErr) }
    let raw = id.id
    Task { @MainActor in GlobalHotKeys.pressed(raw) }
    return noErr
}
