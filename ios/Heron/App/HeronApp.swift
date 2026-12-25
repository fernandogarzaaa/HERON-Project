import HeronPhone
import SwiftUI

@main
struct HeronApp: App {
    @UIApplicationDelegateAdaptor private var notifier: Notifier

    var body: some Scene {
        WindowGroup {
            RootView(stage: .shared, notifier: notifier)
                // Siri only knows the names it was told.
                .onChange(of: Stage.shared.model.callable, initial: true) { CallShortcuts.updateAppShortcutParameters() }
        }
    }
}
