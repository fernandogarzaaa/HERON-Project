import AppIntents
import HeronGlance

/// The button on the card of a call. It belongs to the app and to the widgets: the card shows it, and iOS runs it in the app.
struct HangUp: LiveActivityIntent {
    static let title: LocalizedStringResource = "Hang up"
    static let isDiscoverable = false
    /// Ending a call gives nothing away, so it works on a locked phone too.
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult {
        CardButtons.hangUp()
        return .result()
    }
}
