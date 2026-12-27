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
}

/// Maps RealityKit and SceneKit node names onto those actions. Unknown names are ignored.
public enum OfficePropShortcut {
    /// Walks a hit name, including parents such as `hero-desk` and `walnut-desk`.
    public static func action(for name: String?) -> OfficePropAction? {
        guard let raw = name?.lowercased(), !raw.isEmpty else { return nil }
        if matches(raw, ["macbook", "hero-desk", "walnut-desk", "desk", "lid"]) { return .newChat }
        if matches(raw, ["coffee_mug", "coffee", "mug", "mug-steam"]) { return .focusTimer }
        if matches(raw, ["paper_airplane", "airplane", "airplane-halo"]) { return .inbox }
        if matches(raw, ["task-card", "notebook", "calendar", "board", "shelf"]) { return .schedules }
        if matches(raw, ["lamp"]) { return .morningBriefing }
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
        }
    }

    private static func matches(_ name: String, _ keys: [String]) -> Bool {
        keys.contains { name == $0 || name.contains($0) }
    }
}
