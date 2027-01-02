import SwiftUI
import AppKit
import HeronCore
import HeronUI

/// The app's runtime: the bundled core, and the client that follows it across restarts.
///
/// `HERON_PREVIEW=1` runs on `PreviewCoreClient` instead, for working on the screens without a core binary
/// (`swift run Heron`, debug builds only). Anything else is the real thing: `CoreClient` over `CoreProcess`.
@MainActor
final class Runtime {
    let client: any CoreClientProtocol
    let process: CoreProcess?

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        #if DEBUG
        if environment["HERON_PREVIEW"] == "1" {
            client = PreviewCoreClient(pace: .milliseconds(450))
            process = nil
            return
        }
        #endif
        let process = CoreProcess(launch: .bundled(environment: environment), pidFile: HeronHome.corePidFile())
        self.process = process
        client = ManagedCoreClient(process: process)
    }

    /// Starts the core and feeds its status to the model (the banners and the "core stopped" card).
    func start(model: AppModel) {
        guard let process else { return }
        model.restartCore = { [process] in process.restart() }
        let statuses = process.statuses()
        Task { @MainActor in
            for await status in statuses {
                switch status {
                case .starting: model.coreStatus = .starting
                case .upgrading: model.coreStatus = .upgrading
                case .running(let endpoint):
                    ShortcutBridge.remember(endpoint)
                    ComputerUseApp.coreChanged(endpoint)
                    VMHost.shared.coreChanged(endpoint)
                    model.coreStatus = .running
                    Task { await model.coreAnswers() }
                case .restarted(let endpoint):
                    ShortcutBridge.remember(endpoint)
                    ComputerUseApp.coreChanged(endpoint)
                    VMHost.shared.coreChanged(endpoint)
                    model.coreStatus = .restarted; model.dismissedRestartBanner = false
                    Task { await model.coreAnswers() }
                    model.chat.coreWentAway()
                    model.quick.chat.coreWentAway()
                case .stopped(let details):
                    ComputerUseApp.coreStopped()
                    VMHost.shared.coreStopped()
                    model.coreStatus = .stopped(details: details)
                    model.chat.coreWentAway()
                    model.quick.chat.coreWentAway()
                }
            }
        }
        process.start()
        // Quitting closes the core's stdin, which is how it learns the app is gone.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            process.stop()
        }
    }
}

@main
struct HeronApp: App {
    @State private var model: AppModel
    /// Sparkle, when this build carries a public update key (AppUpdates.swift).
    private let updates: AppUpdates?
    private let showPill: ShowPillPanel
    private let quickPanel: QuickPanel
    private let callPanel: IncomingCallPanel

    init() {
        let runtime = Runtime()
        let poster = UserNotificationPoster()
        let model = AppModel(client: runtime.client, preferences: DisplayPreferences(defaults: HeronHome.defaults()), notifier: poster,
                             showProbe: SystemShowProbe(), quickSource: SystemQuickSource(), callDesk: SystemCallDesk(), urlOpener: URLOpener { NSWorkspace.shared.open($0) }, keepWorkingSystem: MacKeepWorking())
        poster?.onOffer = { id, answer in Task { await model.answerNotification(suggestion: id, answer) } }
        model.ownerSeesHeron = {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            guard NSApp.isActive, session?["CGSSessionScreenIsLocked"] as? Bool != true else { return false }
            return NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
        }
        model.confirmResumeSharing = {
            let alert = NSAlert()
            alert.messageText = "Resume background work and share activity with your AI model?"
            alert.informativeText = "Memory suggestions are on. Your model can receive file and folder names, your Git branch and earlier Awareness memories, including suggestions awaiting review. This can use paid tokens. Turn off memory suggestions in Connections to resume without sharing this activity."
            alert.addButton(withTitle: "Resume and share")
            alert.answersKeys(with: alert.addButton(withTitle: "Cancel"))
            return alert.runModal() == .alertFirstButtonReturn
        }
        runtime.start(model: model)
        TalkHotKeyInstaller.install { Task { await model.voice.toggle() } }
        LivingWorldBridge.model = model
        callPanel = IncomingCallPanel(model: model)
        _model = State(initialValue: model)
        updates = AppUpdates.startIfConfigured()
        if let updates { model.updates.connect(updates) }
        showPill = ShowPillPanel(store: model.show)
        quickPanel = QuickPanel(model: model)
        ShortcutBridge.panel = quickPanel
        model.bringForward = { [quickPanel] in
            NSApp.activate(ignoringOtherApps: true)
            quickPanel.openWindow?()
        }
        poster?.onQuestion = { [quickPanel] id in
            NSApp.activate(ignoringOtherApps: true)
            quickPanel.openWindow?()
            Task { await model.openQuestion(id) }
        }
    }

    /// Without the menu bar item, closing the window quits the app. So it stays while Heron keeps working, whatever the
    /// preference says, and the preference is left as it was.
    private var menuBarShown: Binding<Bool> {
        Binding(get: { model.preferences.showMenuBarExtra || model.keepWorking.isOn },
                set: { if !model.keepWorking.isOn { model.preferences.showMenuBarExtra = $0 } })
    }

    var body: some Scene {
        Window("Heron", id: "main") {
            RootView(model: model).modifier(MainWindowOpener(panel: quickPanel))
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            HeronCommands(model: model)
            UpdateCommands(updates: updates)
        }

        MenuBarExtra(isInserted: menuBarShown) {
            MenuBarContent(model: model)
        } label: {
            Image(nsImage: MenuBarIcon.image(waiting: model.waitingCount > 0, link: model.link.status,
                                             showing: model.show.isShowing, agentName: model.agentName))
        }
        .menuBarExtraStyle(.window)
    }
}
