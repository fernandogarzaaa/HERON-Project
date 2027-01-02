import Foundation

/// Shows one desktop notification. The app target supplies the real one (`UserNotifications`, so macOS
/// names Heron as the sender); tests supply a recorder.
public protocol NotificationPosting: AnyObject {
    func post(_ note: OwnerNote)
    /// Takes a notification back that no longer says something true.
    func withdraw(_ identifier: String)
}

public extension NotificationPosting {
    func post(title: String, body: String, identifier: String) { post(OwnerNote(title: title, body: body, identifier: identifier)) }
}

/// One notification for the owner.
public struct OwnerNote: Sendable, Equatable {
    public var title: String
    public var body: String
    /// Stable for one core event: posting it again replaces the earlier notification.
    public var identifier: String
    /// The offer it is about, which can be answered from it.
    public var suggestion: Int?
    /// The question it is about, which a click opens.
    public var question: String?
    /// It arrives without a sound and lights nothing up.
    public var quiet: Bool

    public init(title: String, body: String, identifier: String, suggestion: Int? = nil, question: String? = nil, quiet: Bool = false) {
        (self.title, self.body, self.identifier) = (title, body, identifier)
        (self.suggestion, self.question, self.quiet) = (suggestion, question, quiet)
    }
}

/// What the owner chose on an offer's notification.
public enum OfferNotificationAnswer: String, Sendable, Equatable, CaseIterable {
    case approve = "heron.offer.approve"
    case notNow = "heron.offer.not-now"
    /// Clicked the notification itself.
    case show = "heron.offer.show"
}
