import HeronPhone
import SwiftUI

@main
struct HeronApp: App {
    @UIApplicationDelegateAdaptor private var notifier: Notifier
    @State private var model = PhoneModel()

    var body: some Scene {
        WindowGroup { RootView(model: model, notifier: notifier) }
    }
}
