#if os(iOS)
import HeronGlance
import Observation

/// What all screens of the app share: the computers, and the one call there can be. The car can start the app with nothing
/// on the phone, so neither belongs to the phone's screens.
@MainActor
public final class Stage {
    public static let shared = Stage(model: PhoneModel())

    public enum Screen: Sendable { case phone, car }

    public let model: PhoneModel
    let call: PhoneCall
    let cards = CardKeeper()
    /// Where the owner sees the app right now.
    private(set) var screens: Set<Screen> = []
    /// The owner talks to an agent on the Watch, which needs the computer too.
    var isTalkingOnWatch = false { didSet { if !isTalkingOnWatch { rest() } } }
    private var wasAsking = false

    init(model: PhoneModel) {
        (self.model, call) = (model, PhoneCall(model))
        CardButtons.hangUp = { [weak self] in self?.call.hangUp() }
        // The microphone is never open without a sign of it.
        cards.onCallHidden = { [weak self] in
            guard let self, self.screens.isEmpty else { return }
            self.call.end("Your call ended because its card on the Lock Screen was taken away.")
        }
        cards.onToken = { [weak self] in self.map { $0.cards.tell($0.model) } }
        watch()
    }

    func show(_ screen: Screen) {
        screens.insert(screen)
        call.isOutOfSight = false
        model.resume()
        if screen == .phone { cards.opened(model) }
    }

    /// When no screen is left, the app lets go of the computer, unless a call goes on.
    func hide(_ screen: Screen) {
        guard screens.remove(screen) != nil, screens.isEmpty else { return }
        // It goes on only where the owner can see that it does, and end it.
        if call.isOn, cards.showsCall { return call.isOutOfSight = true }
        call.end("Your call ended when you left \(AppName.text).")
        rest()
    }

    /// Another computer was chosen, or none is left.
    func switched() {
        call.end(nil)
        if !screens.isEmpty { model.resume() }
    }

    /// Let go of the computer when nobody looks and nobody talks.
    func rest() {
        if screens.isEmpty, !call.isOn, !isTalkingOnWatch { model.pause() }
    }

    /// The call that went on out of sight is over.
    private func letGo() {
        guard call.isOutOfSight, !call.isOn else { return }
        call.isOutOfSight = false
        rest()
    }

    // MARK: The cards

    /// The screens stand still out of sight, so the cards are told from here.
    private func watch() {
        withObservationTracking { tellCards() } onChange: { [weak self] in
            // This comes just before the change, so the new state is read a moment later.
            Task { @MainActor in
                self?.watch()
                self?.letGo()
            }
        }
    }

    private func tellCards() {
        let isOpen = screens.contains(.phone)
        // Read here, so a change of either comes back even while no card shows.
        _ = (model.glance, model.address)
        // An agent may also wait for something of this phone, which only the open app can ask about.
        let asks = model.reach.question != nil
        if asks, !wasAsking, call.isOutOfSight { call.pointToPhone() }
        wasAsking = asks
        cards.keep(call, needsYou: call.isOn && (asks || !model.needs(of: call.agent).isEmpty), isOpen: isOpen)
        cards.keep(model, isOpen: isOpen)
    }
}
#endif
