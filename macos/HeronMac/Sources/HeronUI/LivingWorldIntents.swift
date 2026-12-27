import Foundation
import HeronPlaces

#if canImport(AppIntents)
import AppIntents

/// Shortcuts and Siri actions that stay inside Heron. The running app fills `LivingWorldBridge`.
@available(macOS 14.0, *)
public struct StartFocusIntent: AppIntent {
    public static var title: LocalizedStringResource = "Start Focus Session"
    public static var description = IntentDescription("Starts a 25-minute focus session with Heron.")
    public static var openAppWhenRun = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        LivingWorldBridge.startFocus()
        return .result(dialog: IntentDialog(stringLiteral: "Focus session started."))
    }
}

@available(macOS 14.0, *)
public struct MorningBriefingIntent: AppIntent {
    public static var title: LocalizedStringResource = "Morning Briefing"
    public static var description = IntentDescription("Speaks today's morning briefing.")
    public static var openAppWhenRun = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let words = await LivingWorldBridge.briefing()
        return .result(dialog: IntentDialog(stringLiteral: words))
    }
}

@available(macOS 14.0, *)
public struct CheckInboxIntent: AppIntent {
    public static var title: LocalizedStringResource = "Check Inbox"
    public static var description = IntentDescription("Says how many things wait for your answer.")
    public static var openAppWhenRun = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let words = LivingWorldBridge.inbox()
        return .result(dialog: IntentDialog(stringLiteral: words))
    }
}
#endif

/// What a Shortcut asks of the open Mac app. Tests call this without App Intents.
@MainActor
public enum LivingWorldBridge {
    public static var startFocusHandler: () -> Void = {}
    public static var briefingHandler: () async -> String = { MorningBriefing.compose().spoken }
    public static var inboxHandler: () -> String = { "Heron isn't running. Open it once, then ask again." }

    public static func startFocus() { startFocusHandler() }
    public static func briefing() async -> String { await briefingHandler() }
    public static func inbox() -> String { inboxHandler() }
}
