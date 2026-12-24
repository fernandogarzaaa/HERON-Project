import HeronPhone
import SwiftUI

@main
struct HeronApp: App {
    @UIApplicationDelegateAdaptor private var notifier: Notifier

    var body: some Scene {
        WindowGroup { RootView(stage: .shared, notifier: notifier) }
    }
}
