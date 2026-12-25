import AppKit
import AVFoundation
import HeronCore
import HeronUI
import SwiftUI

/// This Mac, as a call from Heron finds it. Looking opens no microphone and no camera, and asks for no permission.
@MainActor
final class SystemCallDesk: CallDesk {
    private let processes = CoreAudioProcessList()
    private let calls = CoreAudioCallDetector(screenRecording: SystemAgentLinkPermissions())
    private var sound: NSSound?

    var cannotTell: String? { calls.unavailableReason }

    var isBusy: Bool { calls.callInProgress() || isFilming }

    private var isFilming: Bool {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified)
            .devices.contains { $0.isInUseByAnotherApplication }
    }

    var isLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false || CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    var isPlaying: Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        return processes.processes()?.contains { $0.runningOutput && $0.pid != own } ?? false
    }

    func startRinging() {
        // Without the file (a build that is not packaged) it uses a sound every Mac has.
        let made = Bundle.main.url(forResource: "heron-ring", withExtension: "wav").flatMap { NSSound(contentsOf: $0, byReference: true) }
        sound = made ?? NSSound(named: "Glass")
        sound?.play()
    }

    func stopRinging() {
        sound?.stop()
        sound = nil
    }
}

/// The ringing call over the other windows, in the corner where notifications come up. It never takes the keyboard from the
/// app the owner is in; the main window shows the same call to answer from the keyboard.
@MainActor
final class IncomingCallPanel {
    private var panel: NSPanel?
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        model.incoming.onRinging = { [weak self] call in self?.show(call) }
        model.incoming.onOpen = {
            NSApp.activate(ignoringOtherApps: true)
            // Opening the running app again brings back a main window that was closed.
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }

    private func show(_ call: IncomingCall?) {
        guard let call, let screen = NSScreen.main ?? NSScreen.screens.first else {
            panel?.orderOut(nil)
            panel = nil
            return
        }
        let size = IncomingCallView.size
        let frame = NSRect(x: screen.visibleFrame.maxX - size.width - 16, y: screen.visibleFrame.maxY - size.height - 16, width: size.width, height: size.height)
        let new = OverlayPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        var spec = OverlayPanelSpec()
        (spec.ignoresMouseEvents, spec.hasShadow) = (false, true)
        spec.apply(to: new)
        new.contentView = FirstClickView(rootView: IncomingCallView(model: model, call: call))
        new.setAccessibilityLabel("\(call.name) is calling")
        panel?.orderOut(nil)
        panel = new
        new.orderFrontRegardless()
        NSAccessibility.post(element: new, notification: .announcementRequested,
                             userInfo: [.announcement: "\(call.name) is calling. \(call.why).", .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// The panel is never the key window, so its buttons must take the first click.
private final class FirstClickView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
