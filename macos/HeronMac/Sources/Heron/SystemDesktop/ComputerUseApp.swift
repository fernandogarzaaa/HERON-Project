import AppKit
import Carbon
import HeronCore

/// Starts the driver when the core is running, and only when both switches are on: the app's
/// own `heron.computerUse.enabled` (off by default) and the core's `[computer] enabled`.
/// Until the Settings tab exists (a follow-up), the app switch is set with
/// `defaults write app.heron.desktop heron.computerUse.enabled -bool YES`.
@MainActor
enum ComputerUseApp {
    static let enabledKey = "heron.computerUse.enabled"
    private static var task: Task<Void, Never>?
    private static var bridge: DriverBridge?
    private static var connection: DriverConnection?
    /// Held here: the bridge keeps its presenter weakly.
    private static var presenter: AlertPresenter?
    /// The co-pilot overlays (ghost cursor; dedicated display), held here: the bridge keeps them weakly.
    private static var overlay: DriverOverlay?
    private static var frame: DisplayFramePanel?
    private static let pill = DrivingPill()

    /// The core started or restarted on `endpoint`. Every permit from before is dropped (CUJ 6).
    static func coreChanged(_ endpoint: CoreEndpoint) {
        stop()
        guard UserDefaults.standard.bool(forKey: enabledKey) else { return }
        let connection = DriverConnection.live(endpoint: endpoint)
        self.connection = connection
        task = Task { @MainActor in
            guard await connection.coreEnabled() else { return }
            // Accessibility is asked for only when computer use is on.
            guard SystemDesktop.trusted(prompt: true) else { return }
            let book = PermitBook()
            let presenter = AlertPresenter()
            self.presenter = presenter
            let host = SystemDesktop()
            // The owner's desktop, or a sandbox Mac's guest helper (Sandbox Mac window).
            let desktop = SwitchableDesktop(host: host)
            let bridge = DriverBridge(desktop: desktop, book: book, presenter: presenter,
                                      policy: { AppPolicy(defaults: .standard) })
            self.bridge = bridge
            var overlays: [DriverOverlay] = []
            if GhostCursor.enabled(.standard) {
                overlays.append(GhostCursorOverlay(view: GhostCursorPanel(), primaryHeight: { CGDisplayBounds(CGMainDisplayID()).height }))
            }
            // The dedicated display, when the owner chose one and it is connected.
            var frame: DisplayFramePanel?
            if let id = DisplayChoice.chosen(.standard), DisplayFramePanel.screen(for: id) != nil {
                overlays.append(DedicatedDisplayOverlay(desktop: host, policy: DisplayPolicy(bounds: CGDisplayBounds(id))))
                let panel = DisplayFramePanel(displayID: id)
                panel.onStop = { stopDriving() }
                frame = panel
            }
            self.frame = frame
            if !overlays.isEmpty {
                let overlay = GatedOverlay(CompositeOverlay(overlays), active: { desktop.target == .host })
                self.overlay = overlay
                await bridge.setOverlay(overlay)
            }
            // A permit is for one target: switching ends it.
            desktop.onSwitch = { _ in _ = bridge.stopNow() }
            book.onChange = { live in
                Task { @MainActor in
                    pill.show(live)
                    ComputerUseApp.frame?.show(live != nil)
                }
            }
            pill.onStop = { stopDriving() }
            StopHotKey.install { stopDriving() }
            await run(bridge: bridge, connection: connection, book: book)
        }
    }

    static func coreStopped() { stop() }

    private static func stop() {
        task?.cancel()
        task = nil
        bridge?.stopNow()
        bridge = nil
        connection = nil
        presenter = nil
        overlay = nil
        frame?.show(false)
        frame = nil
        pill.show(nil)
    }

    /// The stop shortcut, the pill's Stop: the permit goes from the app at once, then the core is told.
    static func stopDriving() {
        // `stopNow` is nonisolated and locked, so this never waits on the driver actor (G5).
        guard let permit = bridge?.stopNow(), let connection else { return }
        Task { await connection.end(permit: permit) }
    }

    private static func run(bridge: DriverBridge, connection: DriverConnection, book: PermitBook) async {
        // Requests run one at a time; permit and run ends apply at once, even mid-card.
        let (requests, feed) = AsyncStream<DriverEvent>.makeStream()
        let worker = Task {
            for await event in requests {
                if let answer = await bridge.handle(event) { await connection.post(answer) }
            }
        }
        defer { worker.cancel() }
        for await event in connection.events() {
            switch event {
            case .request: feed.yield(event)
            case .permitEnded(let permit, _): book.end(id: permit)
            case .runEnded(let run): book.runEnded(run)
            }
        }
        feed.finish()
    }
}

/// The permit sheet, step cards and pauses as alerts drawn by the app itself (CQ5). An alert
/// takes focus, which is the point: the owner is being asked.
@MainActor
final class AlertPresenter: DriverPresenter {
    nonisolated func askPermit(_ p: PermitProposal) async -> PermitProposal? {
        await MainActor.run {
            let alert = NSAlert()
            alert.messageText = "Let Heron drive \(p.apps.joined(separator: ", "))?"
            var text = ""
            if p.tainted { text += "Proposed after Heron read outside content.\n\n" }
            text += "Goal (model text): \(p.goal)\n\nTyping: \(p.allowTyping ? "allowed" : "not allowed") · Up to \(p.maxSteps) steps · \(p.minutes) minutes.\n\nHeron acts without moving your pointer. Press ⌃⌥⌘. to stop."
            alert.informativeText = text
            alert.addButton(withTitle: "Start driving")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            return alert.runModal() == .alertFirstButtonReturn ? p : nil
        }
    }

    nonisolated func askStep(_ card: StepCard) async -> StepChoice {
        await MainActor.run {
            let alert = NSAlert()
            alert.messageText = "Heron wants to act in \(card.app)"
            let what: String
            switch card.reason {
            case let .irreversible(role, title): what = "\(role.replacingOccurrences(of: "AX", with: "")) “\(title)”. This can send, delete or change something."
            case .irreversibleKey(let key): what = "Press \(key). This can send or delete something."
            case let .unresolvedTarget(x, y): what = "Click at \(Int(x)), \(Int(y)), where there's no element Heron can read."
            case .needsPointer(let detail): what = "Heron needs to use your pointer or keyboard for this step: \(detail)."
            case .bringToFront(let app): what = "Bring \(app) to the front."
            }
            alert.informativeText = "Window: \(card.window)\n\n\(what)" + (card.modelReason.map { "\n\nModel's reason: \($0)" } ?? "")
            alert.addButton(withTitle: "Allow once")
            alert.addButton(withTitle: "Skip")
            alert.addButton(withTitle: "Stop driving")
            NSApp.activate(ignoringOtherApps: true)
            switch alert.runModal() {
            case .alertFirstButtonReturn: return .allowOnce
            case .alertSecondButtonReturn: return .skip
            default: return .stop
            }
        }
    }

    nonisolated func paused(_ reason: PauseReason) async -> PauseChoice {
        await MainActor.run {
            let alert = NSAlert()
            switch reason {
            case .ownerInput: alert.messageText = "Paused, you took over"
            case .systemPrompt(let app): alert.messageText = "Paused while \(app) is asking for something"
            case .windowLeftDisplay: alert.messageText = "Heron's window left its display"
            }
            alert.addButton(withTitle: "Resume")
            alert.addButton(withTitle: "Stop")
            return alert.runModal() == .alertFirstButtonReturn ? .resume : .stop
        }
    }
}

/// The "Heron is driving" pill: a non-activating panel at the top centre, left out of captures.
@MainActor
final class DrivingPill: NSObject {
    private var panel: NSPanel?
    private lazy var label = NSTextField(labelWithString: "")
    var onStop: (@MainActor () -> Void)?

    func show(_ live: PermitBook.Live?) {
        guard let live else {
            panel?.orderOut(nil)
            return
        }
        let panel = self.panel ?? make()
        label.stringValue = "Heron is driving \(live.permit.apps.joined(separator: ", ")) · step \(live.steps)/\(live.permit.maxSteps) · ⌃⌥⌘. to stop"
        if let screen = NSScreen.main {
            let size = NSSize(width: 520, height: 34)
            panel.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 8, width: size.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .hudWindow, .utilityWindow], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.sharingType = .none
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        let stop = NSButton(title: "Stop", target: self, action: #selector(stopPressed))
        let stack = NSStackView(views: [label, stop])
        stack.orientation = .horizontal
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 8)
        panel.contentView = stack
        self.panel = panel
        return panel
    }

    @objc private func stopPressed() { onStop?() }
}

/// ⌃⌥⌘. (Control-Option-Command-period), registered with `RegisterEventHotKey`. It runs on the
/// main thread and never waits for the core (G5).
@MainActor
enum StopHotKey {
    private static var hotKey: EventHotKeyRef?
    private static var handler: EventHandlerRef?
    static var onPress: (@MainActor () -> Void)?

    static func install(_ onPress: @escaping @MainActor () -> Void) {
        self.onPress = onPress
        guard hotKey == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), stopHotKeyCallback, 1, &spec, nil, &handler)
        RegisterEventHotKey(UInt32(kVK_ANSI_Period), UInt32(controlKey | optionKey | cmdKey), stopHotKeyID, GetApplicationEventTarget(), 0, &hotKey)
    }
}

/// Not the Talk key's signature, so the two handlers can tell their presses apart.
private let stopHotKeyID = EventHotKeyID(signature: OSType(0x48726E53), id: 2)

private func stopHotKeyCallback(_ call: EventHandlerCallRef?, _ event: EventRef?, _ user: UnsafeMutableRawPointer?) -> OSStatus {
    var pressed = EventHotKeyID()
    guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                       MemoryLayout<EventHotKeyID>.size, nil, &pressed) == noErr,
          pressed.signature == stopHotKeyID.signature, pressed.id == stopHotKeyID.id else {
        // Someone else's hotkey (Talk): let the next handler have it.
        return OSStatus(eventNotHandledErr)
    }
    Task { @MainActor in StopHotKey.onPress?() }
    return noErr
}
