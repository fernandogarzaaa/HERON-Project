import AppKit
import Carbon
import HeronCore
import HeronUI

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
    private static var presenter: CardPresenter?
    private static var surface: AlertSurface?
    /// The co-pilot overlays (ghost cursor; dedicated display), held here: the bridge keeps them weakly.
    private static var overlay: DriverOverlay?
    private static var frame: DisplayFramePanel?
    private static let pill = DrivingPill()

    /// The core started or restarted on `endpoint`. Every permit from before is dropped (CUJ 6).
    static func coreChanged(_ endpoint: CoreEndpoint) {
        stop()
        guard HeronHome.defaults().bool(forKey: enabledKey) else { return }
        let connection = DriverConnection.live(endpoint: endpoint)
        self.connection = connection
        task = Task { @MainActor in
            guard await connection.coreEnabled() else { return }
            // Accessibility is asked for only when computer use is on.
            guard SystemDesktop.trusted(prompt: true) else { return }
            let book = PermitBook()
            let surface = AlertSurface()
            self.surface = surface
            let presenter = CardPresenter(surface: surface, stopKey: { StopHotKey.key.install() })
            self.presenter = presenter
            let desktop = SystemDesktop()
            let bridge = DriverBridge(desktop: desktop, book: book, presenter: presenter,
                                      policy: { AppPolicy(defaults: HeronHome.defaults()) })
            self.bridge = bridge
            var overlays: [DriverOverlay] = []
            if GhostCursor.enabled(HeronHome.defaults()) {
                overlays.append(GhostCursorOverlay(view: GhostCursorPanel(), primaryHeight: { CGDisplayBounds(CGMainDisplayID()).height }))
            }
            // The dedicated display, when the owner chose one and it is connected.
            var frame: DisplayFramePanel?
            if let id = DisplayChoice.chosen(HeronHome.defaults()), DisplayFramePanel.screen(for: id) != nil {
                overlays.append(DedicatedDisplayOverlay(desktop: desktop, policy: DisplayPolicy(bounds: CGDisplayBounds(id))))
                let panel = DisplayFramePanel(displayID: id)
                panel.onStop = { stopDriving() }
                frame = panel
            }
            self.frame = frame
            if !overlays.isEmpty {
                let overlay = CompositeOverlay(overlays)
                self.overlay = overlay
                await bridge.setOverlay(overlay)
            }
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
        // An open card would otherwise keep the old driver waiting.
        surface?.closeAll()
        surface = nil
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
/// takes focus, which is the point: the owner is being asked. Each alert is shown as a window,
/// never with `runModal`, so the main thread keeps running while it is open.
@MainActor
final class AlertSurface: CardSurface {
    private var open: [OpenAlert] = []
    private var closeObservers: [ObjectIdentifier: NSObjectProtocol] = [:]

    func show(_ prompt: CardPrompt, answer: @escaping @MainActor (Int?) -> Void) {
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = prompt.detail
        for title in prompt.buttons { alert.addButton(withTitle: title) }
        let card = OpenAlert(alert)
        card.onAnswer = { [weak self] index in
            if let observer = self?.closeObservers.removeValue(forKey: ObjectIdentifier(card)) { NotificationCenter.default.removeObserver(observer) }
            alert.window.orderOut(nil)
            self?.open.removeAll { $0.alert === alert }
            answer(index)
        }
        for (index, button) in alert.buttons.enumerated() {
            button.tag = index
            button.target = card
            button.action = #selector(OpenAlert.pressed(_:))
        }
        open.append(card)
        // The close button ends the window without pressing a button: that is a Stop or Cancel,
        // not a card that stays unanswered while the driver waits.
        closeObservers[ObjectIdentifier(card)] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: alert.window, queue: .main
        ) { [weak card] _ in
            MainActor.assumeIsolated { card?.answer(nil) }
        }
        if let refusal = alert.buttons.last { alert.answersKeys(with: refusal) }
        alert.window.level = .modalPanel
        alert.window.center()
        NSApp.activate(ignoringOtherApps: true)
        alert.window.makeKeyAndOrderFront(nil)
    }

    /// Closes every open alert, answering none of its buttons, so no driver waits on it forever.
    func closeAll() {
        for card in open { card.answer(nil) }
    }
}

/// One open alert, the target of its buttons.
@MainActor
private final class OpenAlert: NSObject {
    let alert: NSAlert
    var onAnswer: (@MainActor (Int?) -> Void)?

    init(_ alert: NSAlert) {
        self.alert = alert
    }

    @objc func pressed(_ sender: NSButton) { answer(sender.tag) }

    func answer(_ index: Int?) {
        let onAnswer = self.onAnswer
        self.onAnswer = nil
        onAnswer?(index)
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
        label.stringValue = StopKey.pill(apps: live.permit.apps, step: live.steps, of: live.permit.maxSteps, keyWorks: StopHotKey.key.works)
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
        key.install()
    }

    /// Whether macOS gave Heron the keys. Each permit sheet asks again while it did not.
    static let key = StopKey(addHandler: {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), stopHotKeyCallback, 1, &spec, nil, &handler) == noErr
    }, addKey: {
        RegisterEventHotKey(UInt32(kVK_ANSI_Period), UInt32(controlKey | optionKey | cmdKey), stopHotKeyID, GetApplicationEventTarget(), 0, &hotKey) == noErr
    })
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
