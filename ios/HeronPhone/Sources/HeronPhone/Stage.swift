#if os(iOS)
/// What all screens of the app share: the computers, and the one call there can be. The car can start the app with nothing
/// on the phone, so neither belongs to the phone's screens.
@MainActor
public final class Stage {
    public static let shared = Stage(model: PhoneModel())

    public enum Screen: Sendable { case phone, car }

    public let model: PhoneModel
    let call: PhoneCall
    /// Where the owner sees the app right now.
    private(set) var screens: Set<Screen> = []

    init(model: PhoneModel) { (self.model, call) = (model, PhoneCall(model)) }

    func show(_ screen: Screen) {
        screens.insert(screen)
        model.resume()
    }

    /// When no screen is left, the app lets go of the computer.
    func hide(_ screen: Screen) {
        guard screens.remove(screen) != nil, screens.isEmpty else { return }
        // Nobody should be listened to who isn't looking.
        call.end("Your call ended when you left \(AppName.text).")
        model.pause()
    }

    /// Another computer was chosen, or none is left.
    func switched() {
        call.end(nil)
        if !screens.isEmpty { model.resume() }
    }
}
#endif
