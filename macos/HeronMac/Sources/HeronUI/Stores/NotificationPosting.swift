import Foundation

/// Shows one desktop notification. The app target supplies the real one (`UserNotifications`, so macOS
/// names Heron as the sender); tests supply a recorder.
public protocol NotificationPosting: AnyObject {
    /// `identifier` is stable for one core event: posting it again replaces the earlier notification.
    /// `suggestion` is the offer the notification is about, which can be answered from it.
    func post(title: String, body: String, identifier: String, suggestion: Int?)
}

public extension NotificationPosting {
    func post(title: String, body: String, identifier: String) { post(title: title, body: body, identifier: identifier, suggestion: nil) }
}

/// What the owner chose on an offer's notification.
public enum OfferNotificationAnswer: String, Sendable, Equatable, CaseIterable {
    case approve = "heron.offer.approve"
    case notNow = "heron.offer.not-now"
    /// Clicked the notification itself.
    case show = "heron.offer.show"
}
