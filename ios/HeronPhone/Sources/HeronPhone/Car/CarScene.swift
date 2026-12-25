#if os(iOS)
import CarPlay

/// The app on a car's screen. The app target names a class of its own after it, because Info.plist has to find it.
@MainActor
open class CarScene: UIResponder, CPTemplateApplicationSceneDelegate {
    private var screen: CarScreen?

    public func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect controller: CPInterfaceController) {
        UserDefaults.standard.set(true, forKey: CarRules.seen)
        screen = CarScreen(controller, stage: .shared)
        screen?.open()
    }

    public func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController controller: CPInterfaceController) {
        screen?.leave()
        screen = nil
    }

    public func sceneWillEnterForeground(_ scene: UIScene) { screen?.enter() }
    /// The driver went to the map or the music. Nothing listens without its screen.
    public func sceneDidEnterBackground(_ scene: UIScene) { screen?.leave() }
}
#endif
