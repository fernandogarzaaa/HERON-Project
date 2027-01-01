import Foundation
import IOKit.ps
import ServiceManagement
import HeronUI

/// The macOS side of "Keep working while I'm away".
@MainActor
final class MacKeepWorking: KeepWorkingSystem {
    private var activity: (any NSObjectProtocol)?
    private var changed: (@MainActor () -> Void)?

    var isPluggedIn: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return source as String == kIOPSACPowerValue
    }

    /// Lives as long as the app, so the run loop source is never removed.
    func onPowerChange(_ changed: @escaping @MainActor () -> Void) {
        let isFirst = self.changed == nil
        self.changed = changed
        guard isFirst else { return }
        let context = Unmanaged.passRetained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let me = Unmanaged<MacKeepWorking>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in me.changed?() }
        }, context)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    /// `.userInitiated` holds off idle sleep, App Nap and automatic termination. It does not keep the screen on, and it
    /// does not stop the sleep of a closed lid.
    func holdAwake(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Heron keeps working while you are away")
        } else if !on, let held = activity {
            ProcessInfo.processInfo.endActivity(held)
            activity = nil
        }
    }

    var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setOpensAtLogin(_ on: Bool) throws {
        let service = SMAppService.mainApp
        if on {
            // Waiting for the owner's OK in System Settings: the screen says so, and asking again would only throw.
            if service.status != .enabled && service.status != .requiresApproval { try service.register() }
        } else if service.status == .enabled || service.status == .requiresApproval {
            try service.unregister()
        }
    }

    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }
}
