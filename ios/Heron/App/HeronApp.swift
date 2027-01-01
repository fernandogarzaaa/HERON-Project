import HeronPhone
import SwiftUI

@main
struct HeronApp: App {
    @UIApplicationDelegateAdaptor private var notifier: Notifier
    @State private var keeper = GlanceKeeper(stage: .shared)

    var body: some Scene {
        WindowGroup {
            RootView(stage: .shared, notifier: notifier, keeper: keeper)
                // Siri only knows the names it was told.
                .onChange(of: Stage.shared.model.callable, initial: true) { CallShortcuts.updateAppShortcutParameters() }
        }
        // Now and then iOS lets the app ask the computer how things are, for the widgets and the Watch.
        .backgroundTask(.appRefresh(GlanceKeeper.task)) { await keeper.ask(Stage.shared) }
    }
}
