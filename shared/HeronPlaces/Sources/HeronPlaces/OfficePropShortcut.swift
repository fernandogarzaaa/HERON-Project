import Foundation

/// What a tap on a 3D office prop does in the app. Every mapped prop has a real action.
public enum OfficePropAction: String, Equatable, Sendable, CaseIterable {
    case newChat
    case quickAsk
    case focusTimer
    case takeBreak
    case inbox
    case schedules
    case morningBriefing
    /// The room has switched its lamp already. Nothing else happens.
    case lamp
}

/// Maps RealityKit and SceneKit node names onto those actions. Unknown names are ignored.
public enum OfficePropShortcut {
    /// Walks a hit name, including parents such as `hero-desk` and `walnut-desk`.
    public static func action(for name: String?) -> OfficePropAction? {
        guard var raw = name?.lowercased(), !raw.isEmpty else { return nil }
        if raw.hasPrefix("piece:") { raw = String(raw.dropFirst(6)) }
        if matches(raw, ["macbook", "hero-desk", "walnut-desk", "desk", "lid"]) { return .newChat }
        if matches(raw, ["coffee_mug", "mug", "mug-steam"]) { return .takeBreak }
        if matches(raw, ["paper_airplane", "airplane-halo"]) { return .inbox }
        if matches(raw, ["task-card", "notebook", "calendar", "board"]) { return .schedules }
        if matches(raw, ["newspaper"]) { return .morningBriefing }
        if matches(raw, ["desk_lamp"]) { return .lamp }
        return nil
    }

    /// The first action found from a hit and its parents, nearest first.
    public static func action(along names: [String]) -> OfficePropAction? {
        for name in names {
            if let action = action(for: name) { return action }
        }
        return nil
    }

    public static func title(for action: OfficePropAction) -> String {
        switch action {
        case .newChat: "New Chat"
        case .quickAsk: "Quick Ask"
        case .focusTimer: "Focus Timer"
        case .takeBreak: "Break"
        case .inbox: "Inbox"
        case .schedules: "Schedules"
        case .morningBriefing: "Morning Briefing"
        case .lamp: "Lamp"
        }
    }

    /// Exact names only, so a longer unrelated node cannot steal a shortcut.
    private static func matches(_ name: String, _ keys: [String]) -> Bool {
        keys.contains(name)
    }
}
