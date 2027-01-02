import Foundation
import HeronCore
import Observation

/// What a call from Heron needs to know of this Mac, and its ringing.
@MainActor
public protocol CallDesk: AnyObject {
    /// The owner is on a call, or in front of a camera, in another app.
    var isBusy: Bool { get }
    /// Why `isBusy` can't be known on this Mac, in words for Settings. Nothing rings then.
    var cannotTell: String? { get }
    /// Nobody can see the screen.
    var isLocked: Bool { get }
    /// Another app plays something. The call shows then, without a sound.
    var isPlaying: Bool { get }
    func startRinging()
    func stopRinging()
}

/// A desk where nothing stands in the way, and nothing is heard. Tests and previews use it.
@MainActor
public final class OpenDesk: CallDesk {
    public var isBusy = false
    public var cannotTell: String?
    public var isLocked = false
    public var isPlaying = false
    public private(set) var isRinging = false

    public init() {}
    public func startRinging() { isRinging = true }
    public func stopRinging() { isRinging = false }
}

/// Calls from Heron to the owner on this Mac: the one that rings, the one that was missed, and when Heron may call.
/// The core decides when it calls (`src/owner_call.rs`); the app says whether the owner is busy, rings, and starts the call.
@MainActor
@Observable
public final class IncomingCallStore {
    /// The call that rings on this screen.
    public private(set) var ringing: IncomingCall?
    /// The last call nobody took, until it is called back or put away.
    public private(set) var missed: IncomingCall?
    /// Nil until the core has said it.
    public private(set) var choices: IncomingCallChoices?
    public private(set) var error: String?
    /// "Call me now" was pressed, and it doesn't ring yet.
    public private(set) var isCalling = false

    /// The owner is talking with Heron.
    @ObservationIgnored var isTalking: () -> Bool = { false }
    /// The owner took a call.
    @ObservationIgnored var onAnswer: ((AnsweredCall) async -> Void)?
    /// The panel over the other windows follows this.
    @ObservationIgnored public var onRinging: ((IncomingCall?) -> Void)?
    /// The app comes to the front with its main window.
    @ObservationIgnored public var onOpen: (() -> Void)?

    @ObservationIgnored private let client: any CoreClientProtocol
    @ObservationIgnored private let desk: any CallDesk
    /// The core's call, also while the screen is locked and nothing shows here.
    @ObservationIgnored private var current: IncomingCall?
    @ObservationIgnored private var overdue: Task<Void, Never>?

    public init(client: any CoreClientProtocol, desk: any CallDesk) {
        self.client = client
        self.desk = desk
    }

    /// Why Heron can't call on this Mac.
    public var cannotCall: String? { desk.cannotTell }

    // MARK: Ringing

    /// True when the event was about a call.
    func handle(_ event: CoreEvent) -> Bool {
        switch event.kind {
        case .ringAsk(let id):
            if desk.isBusy || isTalking() { Task { [client] in _ = try? await client.incomingCalls(.busy(id: id)) } }
        case .ring(let call): ring(call)
        case .ringEnd(let id, let how): over(id, how)
        default: return false
        }
        return true
    }

    /// The app was not listening for a while.
    func catchUp() async {
        guard let now = try? await client.ringingCall() else { return stop() }
        if now.id != current?.id { ring(now) }
    }

    private func ring(_ call: IncomingCall) {
        stop()
        current = call
        (missed, isCalling, error) = (nil, false, nil)
        // The core ends the call. This is for a core that went away meanwhile.
        overdue = Task { [weak self] in
            try? await Task.sleep(for: .seconds(call.secs + 5))
            guard !Task.isCancelled else { return }
            self?.over(call.id, .missed)
        }
        guard !desk.isLocked else { return }
        ringing = call
        if !desk.isPlaying { desk.startRinging() }
        onRinging?(call)
    }

    private func over(_ id: String, _ how: IncomingCall.End) {
        if missed?.id == id, how == .answered { missed = nil }
        guard let call = current, call.id == id else { return }
        stop()
        if how == .missed { missed = call }
    }

    private func stop() {
        overdue?.cancel()
        (overdue, current) = (nil, nil)
        guard ringing != nil else { return }
        ringing = nil
        desk.stopRinging()
        onRinging?(nil)
    }

    // MARK: What the owner does

    /// Takes the call that rings, or calls back.
    public func answer() async {
        guard let call = ringing ?? missed else { return }
        let isLate = ringing == nil
        stop()
        missed = nil
        do {
            let answered = try await client.answerCall(id: call.id)
            onOpen?()
            await onAnswer?(answered)
        } catch {
            // It was on another device's screen too, or the core is gone.
            guard isLate else { return self.error = describe(error) }
            // Too late for what it was about, but calling back still reaches the agent.
            onOpen?()
            await onAnswer?(AnsweredCall(agent: call.agentID, text: ""))
        }
    }

    public func decline() async { await end(.declined) }
    /// "In 10 minutes".
    public func later() async { await end(.later) }
    public func dismissMissed() { missed = nil }

    private func end(_ how: IncomingCall.End) async {
        guard let call = ringing else { return }
        stop()
        do { _ = try await client.incomingCalls(.end(id: call.id, how: how)) } catch { self.error = describe(error) }
    }

    // MARK: Settings

    public func load() async {
        do { choices = try await client.incomingCallChoices() } catch { if !calledOff(error) { self.error = describe(error) } }
    }

    /// Shown as chosen at once. If the core refuses it, what the core has comes back.
    public func change(_ change: IncomingCallRequest.Change) async {
        guard var new = choices else { return }
        switch change {
        case .morning(let on): new.morning = on
        case .morningAt(let time): new.morningAt = time
        case .weekends(let on): new.weekends = on
        case .waiting(let on): new.waiting = on
        case .mail(let on): new.mail = on
        }
        choices = new
        error = nil
        do { _ = try await client.incomingCalls(.change(change)) } catch {
            let why = describe(error)
            await load()
            self.error = why
            return
        }
        // Another time may fall in quiet hours, or no longer.
        switch change {
        case .morning, .morningAt: await load()
        case .weekends, .waiting, .mail: break
        }
    }

    /// "Call me now", to hear what a call is like.
    public func callNow() async {
        (isCalling, error) = (true, nil)
        do { _ = try await client.incomingCalls(.now) } catch {
            (isCalling, self.error) = (false, describe(error))
            return
        }
        // It rings within two seconds. After that the button comes back either way.
        try? await Task.sleep(for: .seconds(4))
        isCalling = false
    }
}
