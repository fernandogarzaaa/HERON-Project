import Foundation

#if canImport(AppIntents)
import AppIntents

@available(macOS 14.0, *)
public struct StartFocusIntent: AppIntent {
    public static var title: LocalizedStringResource = "Start Focus Session"
    public static var description = IntentDescription("Starts a 25-minute focus session with Heron.")
    public static var openAppWhenRun = true
    public static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let words = LivingWorldBridge.startFocus()
        return .result(dialog: IntentDialog(stringLiteral: words))
    }
}

@available(macOS 14.0, *)
public struct MorningBriefingIntent: AppIntent {
    public static var title: LocalizedStringResource = "Morning Briefing"
    public static var description = IntentDescription("Speaks today's morning briefing.")
    public static var openAppWhenRun = true
    public static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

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
    public static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let words = await LivingWorldBridge.inbox()
        return .result(dialog: IntentDialog(stringLiteral: words))
    }
}
#endif

@MainActor
public enum LivingWorldBridge {
    public static weak var model: AppModel?
    private static let unavailable = "Heron isn't running. Open it once, then ask again."

    public static func startFocus() -> String {
        guard let model else { return unavailable }
        guard !model.incoming.isTalking() else { return "Finish the current conversation first." }
        model.focus.start()
        model.go(.office)
        return "Focus session started."
    }

    public static func briefing() async -> String {
        guard let model else { return unavailable }
        guard !model.incoming.isTalking() else { return "Finish the current conversation first." }
        return await model.speakMorningBriefing()
    }

    public static func inbox() async -> String {
        guard let model else { return unavailable }
        guard !model.incoming.isTalking() else { return "Finish the current conversation first." }
        model.selection = .inbox
        return await model.refreshOfficeInbox()
    }
}
