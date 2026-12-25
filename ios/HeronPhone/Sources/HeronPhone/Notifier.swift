#if os(iOS)
import HeronPush
import Observation
import UIKit
import UserNotifications

/// Asks for permission to notify, and hears about taps on notifications.
@MainActor
@Observable
public final class Notifier: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// This phone's push token in hex, once Apple gave one.
    public private(set) var token: String?
    /// Where a tapped notification leads, until the screens have gone there.
    var tapped: PushTarget?
    /// The computer on screen. What it has to say shows there already.
    @ObservationIgnored var onScreen: String?
    /// Not `UIApplication.shared`: the share sheet links this code, and may not use it.
    @ObservationIgnored private weak var app: UIApplication?
    /// Whether the screen can show that an agent calls.
    @ObservationIgnored var ringsInApp = true
    /// A call came in while the app is open on that computer. The app rings by itself then.
    var rang: PushTarget?

    public func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        app = application
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let answer = UNNotificationAction(identifier: RingingNote.answer, title: "Answer", options: .foreground, icon: UNNotificationActionIcon(systemImageName: "phone.fill"))
        let later = UNNotificationAction(identifier: RingingNote.later, title: "In 10 minutes", icon: UNNotificationActionIcon(systemImageName: "clock"))
        center.setNotificationCategories([UNNotificationCategory(identifier: RingingNote.category, actions: [answer, later], intentIdentifiers: [])])
        // iOS may have started the app because a place was reached.
        PlaceWatch.shared.start()
        return true
    }

    /// Asks the owner once; later calls only renew the token.
    func turnOn() async {
        guard (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true else { return }
        app?.registerForRemoteNotifications()
    }

    public func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        self.token = token.map { String(format: "%02x", $0) }.joined()
    }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let target = PushTarget(notification.request.content.userInfo)
        return await MainActor.run {
            if ringsInApp, target?.kind == .call, target?.computer == onScreen {
                rang = target
                return []
            }
            return target != nil && target?.computer == onScreen && target?.kind != .notice && target?.kind != .call ? [] : [.banner, .list, .sound]
        }
    }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let target = PushTarget(response.notification.request.content.userInfo)
        // The phone may be locked, and the app stays closed for this one.
        if response.actionIdentifier == RingingNote.later {
            if let target { await Self.putOff(target) }
            return
        }
        await MainActor.run { tapped = target }
    }

    private nonisolated static func putOff(_ target: PushTarget) async {
        guard let ring = target.ring, let computer = try? KeychainVault().load().first(where: { $0.id == target.computer }) else { return }
        let link = ComputerLink(computer)
        // When it fails, the call is simply missed, and the morning call comes again by itself.
        _ = try? await link.endRing(ring, .later)
        await link.rest()
    }
}
#endif
