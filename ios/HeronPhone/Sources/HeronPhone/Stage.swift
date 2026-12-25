#if os(iOS)
import Observation

/// What all screens of the app share: the computers, and the one call there can be. The car can start the app with nothing
/// on the phone, so neither belongs to the phone's screens.
@MainActor
@Observable
public final class Stage {
    public static let shared = Stage(model: PhoneModel())

    public enum Screen: Sendable { case phone, car }

    public let model: PhoneModel
    let call: PhoneCall
    /// Whom the owner asked to call from outside the app, such as with the Action button, until the phone's screen takes it.
    public var wanted: String?
    /// Where the owner sees the app right now.
    private(set) var screens: Set<Screen> = []
    @ObservationIgnored private var ringing: Task<Void, Never>?
    /// A call asked for from outside waits for the computer.
    private(set) var isRinging = false

    init(model: PhoneModel) { (self.model, call) = (model, PhoneCall(model)) }

    func show(_ screen: Screen) {
        screens.insert(screen)
        call.isInCar = screens.contains(.car)
        model.resume()
    }

    /// When no screen is left, the app lets go of the computer.
    func hide(_ screen: Screen) {
        guard screens.remove(screen) != nil else { return }
        // Apple's rule for cars: nothing listens there without its screen.
        if screen == .car { call.end(nil) }
        call.isInCar = screens.contains(.car)
        guard screens.isEmpty else { return }
        stopRinging()
        // Nobody should be listened to who isn't looking.
        call.end("Your call ended when you left \(AppName.text).")
        model.pause()
    }

    /// Another computer was chosen, or none is left.
    func switched() {
        stopRinging()
        call.end(nil)
        if !screens.isEmpty { model.resume() }
    }

    private func stopRinging() {
        ringing?.cancel()
        isRinging = false
    }

    /// Calls an agent as soon as the computer answers, which it may not have done yet when the app has just opened.
    func ring(_ agent: String) {
        if call.isOn, call.agent == agent { return call.isSmall = false }
        ringing?.cancel()
        isRinging = true
        ringing = Task {
            defer { if !Task.isCancelled { isRinging = false } }
            call.end(nil)
            let isAwake = await model.wakes(within: 20)
            guard !Task.isCancelled else { return }
            guard isAwake else { return model.problem = "Your computer didn't answer, so the call didn't start." }
            guard model.callable.contains(where: { $0.id == agent }) else { return model.problem = "This computer no longer has the agent you wanted to call." }
            await call.start(agent)
        }
    }
}
#endif
