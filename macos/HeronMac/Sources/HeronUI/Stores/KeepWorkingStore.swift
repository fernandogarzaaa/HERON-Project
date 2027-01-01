import Foundation
import Observation
import HeronCore

/// What "Keep working while I'm away" needs from macOS. The app target gives the real one (`MacKeepWorking`); without one,
/// as in tests and previews, the switch changes only the core's setting.
@MainActor
public protocol KeepWorkingSystem: AnyObject {
    /// False while the Mac runs on its battery.
    var isPluggedIn: Bool { get }
    /// Calls `changed` each time the Mac is plugged in or unplugged.
    func onPowerChange(_ changed: @escaping @MainActor () -> Void)
    /// Holds off idle sleep, or lets the Mac sleep again. The screen may still turn off.
    func holdAwake(_ on: Bool)
    var opensAtLogin: Bool { get }
    func setOpensAtLogin(_ on: Bool) throws
    /// System Settings › General › Login Items.
    func openLoginItems()
}

/// "Keep working while I'm away": the Mac stays awake while it is plugged in, Heron opens again after a restart, and the
/// core lets a bot team that the restart cut off go on. The setting lives in the core (`keep_working`).
@MainActor
@Observable
public final class KeepWorkingStore {
    public private(set) var isOn = false
    public private(set) var isPluggedIn = true
    public private(set) var opensAtLogin = true
    public private(set) var error: String?

    private let client: any CoreClientProtocol
    @ObservationIgnored private let system: (any KeepWorkingSystem)?

    public init(client: any CoreClientProtocol, system: (any KeepWorkingSystem)? = nil) {
        self.client = client
        self.system = system
        system?.onPowerChange { [weak self] in self?.apply() }
    }

    /// Whether the Mac is being kept awake now.
    public var isHoldingAwake: Bool { isOn && isPluggedIn }

    /// Reads the setting. A core that does not answer leaves things as they are.
    public func load() async {
        if let settings = try? await client.settings() { isOn = settings.keepWorking }
        apply()
    }

    public func set(_ on: Bool) async {
        do {
            try await client.setKeepWorking(on)
        } catch {
            self.error = describe(error)
            return
        }
        isOn = on
        error = nil
        do { try system?.setOpensAtLogin(on) } catch {
            // Off is still off, and on still keeps the Mac awake: only opening after a restart is missing.
            self.error = on ? "Heron could not add itself to Login Items: \(describe(error))" : "Heron could not remove itself from Login Items: \(describe(error))"
        }
        apply()
    }

    public func openLoginItems() { system?.openLoginItems() }

    private func apply() {
        if let system {
            isPluggedIn = system.isPluggedIn
            opensAtLogin = system.opensAtLogin
        }
        system?.holdAwake(isHoldingAwake)
    }
}
