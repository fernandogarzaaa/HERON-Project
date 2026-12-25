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

    public func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        app = application
        UNUserNotificationCenter.current().delegate = self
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
        return await MainActor.run { target != nil && target?.computer == onScreen && target?.kind != .notice ? [] : [.banner, .list, .sound] }
    }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let target = PushTarget(response.notification.request.content.userInfo)
        await MainActor.run { tapped = target }
    }
}
#endif
