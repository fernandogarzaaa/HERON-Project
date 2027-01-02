import Foundation
import UserNotifications
import HeronUI

/// Posts the core's `notification` events through `UserNotifications`, so macOS shows them as Heron
/// (with Heron's icon) and a click brings Heron forward. `osascript` would show them as Script Editor.
///
/// It asks for permission the first time there is something to show, not at launch: the prompt then
/// arrives with a real notification instead of before the owner has seen the app. If they decline,
/// notifications are dropped (the same result is in the Inbox). `NotificationSender` holds that flow.
final class UserNotificationPoster: NSObject, NotificationPosting, UNUserNotificationCenterDelegate {
    private let sender: NotificationSender
    static let offerCategory = "heron.offer"
    static let suggestionKey = "suggestion"
    static let questionKey = "question"
    /// Called on the main actor with the question whose notification was clicked.
    @MainActor var onQuestion: (@MainActor (String) -> Void)?
    /// Called on the main actor with an offer's id and what the owner chose on its notification.
    @MainActor var onOffer: (@MainActor (Int, OfferNotificationAnswer) -> Void)?

    /// Nil outside an app bundle (`swift run Heron`), where `UNUserNotificationCenter` would crash.
    init?(bundle: Bundle = .main) {
        guard bundle.bundleURL.pathExtension == "app", bundle.bundleIdentifier != nil else { return nil }
        let center = UNUserNotificationCenter.current()
        sender = NotificationSender(center: SystemNotificationCenter(center: center))
        super.init()
        center.delegate = self
        // Approving starts work, so it needs an unlocked Mac.
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.offerCategory, actions: [
                UNNotificationAction(identifier: OfferNotificationAnswer.approve.rawValue, title: "Do it", options: [.foreground, .authenticationRequired]),
                UNNotificationAction(identifier: OfferNotificationAnswer.notNow.rawValue, title: "Not now"),
            ], intentIdentifiers: []),
        ])
    }

    func post(_ note: OwnerNote) {
        let sender = sender
        Task { await sender.send(note) }
    }

    func withdraw(_ identifier: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    /// Show the banner even while Heron is in front: a finished job is worth seeing wherever the owner is.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.sound == nil ? [.banner, .list] : [.banner, .list, .sound])
    }

    /// Clicking the banner activates Heron (the default action). An offer's also shows it, or takes its answer.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let id = response.notification.request.content.userInfo[Self.suggestionKey] as? Int {
            let answer: OfferNotificationAnswer? = response.actionIdentifier == UNNotificationDefaultActionIdentifier
                ? .show : OfferNotificationAnswer(rawValue: response.actionIdentifier)
            if let answer { Task { @MainActor [weak self] in self?.onOffer?(id, answer) } }
        } else if let question = response.notification.request.content.userInfo[Self.questionKey] as? String,
                  response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            Task { @MainActor [weak self] in self?.onQuestion?(question) }
        }
        completionHandler()
    }
}

/// `UNUserNotificationCenter` as a `NotificationCenterClient`.
private struct SystemNotificationCenter: NotificationCenterClient, @unchecked Sendable {
    let center: UNUserNotificationCenter

    func authorization() async -> NotificationAuthorization {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return .allowed
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func add(_ note: OwnerNote) async throws {
        let content = UNMutableNotificationContent()
        content.title = note.title
        content.body = note.body
        content.sound = note.quiet ? nil : .default
        content.interruptionLevel = note.quiet ? .passive : .active
        if let suggestion = note.suggestion {
            content.categoryIdentifier = UserNotificationPoster.offerCategory
            content.userInfo = [UserNotificationPoster.suggestionKey: suggestion]
        } else if let question = note.question {
            content.userInfo = [UserNotificationPoster.questionKey: question]
        }
        try await center.add(UNNotificationRequest(identifier: note.identifier, content: content, trigger: nil))
    }
}
