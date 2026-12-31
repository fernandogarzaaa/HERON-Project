#if os(iOS)
import HeronGlance
import Observation
import UIKit

/// What all screens of the app share: the computers, and the one call there can be. The car can start the app with nothing
/// on the phone, so neither belongs to the phone's screens.
@MainActor
@Observable
public final class Stage {
    public static let shared: Stage = {
        let model = PhoneModel()
        model.focus = .shared
        return Stage(model: model)
    }()

    public enum Screen: Sendable { case phone, car }

    public let model: PhoneModel
    let call: PhoneCall
    /// Whom the owner asked to call from outside the app, such as with the Action button, until the phone's screen takes it.
    public var wanted: String?
    var wantsChat = false
    private(set) var wantedPractice: UUID?

    public func requestPracticeShortcut() {
        guard model.practice != nil, !model.isDemo else {
            model.problem = "Pair a Mac to open a rehearsal."
            return
        }
        wantedPractice = model.linkSelection
    }

    func takePracticeShortcut(canPresent: Bool) -> Bool {
        guard let selection = wantedPractice else { return false }
        wantedPractice = nil
        guard canPresent, selection == model.linkSelection, screens.contains(.phone), !model.usesVoices,
              !model.callBusy(), model.practice?.requestShortcut() == true else {
            model.problem = "Close the current activity, then open Practice again."
            return false
        }
        return true
    }
    let cards = CardKeeper()
    /// Where the owner sees the app right now.
    private(set) var screens: Set<Screen> = []
    @ObservationIgnored private var ringing: Task<Void, Never>?
    /// A call asked for from outside waits for the computer.
    private(set) var isRinging = false
    /// The owner talks to an agent on the Watch, which needs the computer too.
    var isTalkingOnWatch = false { didSet { if !isTalkingOnWatch { rest() } } }
    private var wasAsking = false
    @ObservationIgnored private var unlocks: (any NSObjectProtocol)?
    @ObservationIgnored private var locks: (any NSObjectProtocol)?

    init(model: PhoneModel) {
        (self.model, call) = (model, PhoneCall(model))
        model.callBusy = { [weak self] in
            guard let self else { return true }
            return self.call.isOn || self.call.isConnecting || self.isRinging || self.isTalkingOnWatch
        }
        model.practiceBusy = { [weak self] in
            guard let self else { return true }
            return !self.screens.contains(.phone) || self.model.callBusy()
        }
        CardButtons.hangUp = { [weak self] in self?.call.hangUp() }
        // The microphone is never open without a sign of it.
        cards.onCallHidden = { [weak self] in
            guard let self, self.screens.isEmpty else { return }
            self.call.end("Your call ended because its card on the Lock Screen was taken away.")
        }
        // The car can show the app before the phone was unlocked for the first time.
        unlocks = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.model.unread != nil, !self.screens.isEmpty { self.model.resume() } }
        }
        // A call may go on while the phone is locked, but then anyone could be speaking.
        locks = NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.call.forgetOwner() }
        }
        cards.onToken = { [weak self] in self.map { $0.cards.tell($0.model) } }
        watch()
    }

    func show(_ screen: Screen) {
        let appeared = screens.insert(screen).inserted
        call.isInCar = screens.contains(.car)
        call.isOutOfSight = false
        model.resume(foreground: appeared && screen == .phone)
        if screen == .phone { cards.opened(model) }
    }

    /// When no screen is left, the app lets go of the computer, unless a call goes on.
    func hide(_ screen: Screen) {
        guard screens.remove(screen) != nil else { return }
        if screen == .phone {
            wantedPractice = nil
            model.practice?.suspend()
        }
        // Apple's rule for cars: nothing listens there without its screen.
        if screen == .car { call.end(nil) }
        call.isInCar = screens.contains(.car)
        guard screens.isEmpty else { return }
        stopRinging()
        // It goes on only where the owner can see that it does, and end it.
        if call.isOn, cards.showsCall { return call.isOutOfSight = true }
        call.end("Your call ended when you left \(AppName.text).")
        rest()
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
        guard !model.isPracticing else { return model.problem = "End practice first, then start a call." }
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
        if asks, !wasAsking, call.isOutOfSight || call.isInCar { call.pointToPhone() }
        wasAsking = asks
        cards.keep(call, needsYou: call.isOn && (asks || !model.needs(of: call.agent).isEmpty), isOpen: isOpen)
        cards.keep(model, isOpen: isOpen)
    }
}
#endif
