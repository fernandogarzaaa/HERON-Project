import Combine
import Foundation
import HeronUI
import Sparkle
import SwiftUI

/// Sparkle 2 auto-updates (docs/designs/sparkle-updater.md).
///
/// The feed, the public EdDSA key and the daily check come from Info.plist, which
/// packaging/macos/build-app.sh writes. A build made without a public key (CI, a local build before the
/// owner has run `generate_keys`, `swift run`) has neither `SUPublicEDKey` nor `SUFeedURL`, and then no
/// updater is started, no menu item is shown and Settings › General says updates aren't set up: an ad-hoc signed app without a key could never accept an
/// update, so a "Check for Updates…" item would only ever show an error.
@MainActor
final class AppUpdates: UpdateSystem {
    let controller: SPUStandardUpdaterController
    private var watches: Set<AnyCancellable> = []

    private init(controller: SPUStandardUpdaterController) {
        self.controller = controller
    }

    /// The updater, started, or nil when this bundle is not set up for updates.
    static func startIfConfigured(bundle: Bundle = .main) -> AppUpdates? {
        guard isConfigured(info: bundle.infoDictionary ?? [:]) else { return nil }
        // Starting checks once a day in the background (SUEnableAutomaticChecks, SUScheduledCheckInterval).
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        return AppUpdates(controller: controller)
    }

    // MARK: Settings › General › Updates

    private var updater: SPUUpdater { controller.updater }
    var canCheck: Bool { updater.canCheckForUpdates }
    var checksAutomatically: Bool {
        get { updater.automaticallyChecksForUpdates }
        set { updater.automaticallyChecksForUpdates = newValue }
    }
    var installsAutomatically: Bool { updater.automaticallyDownloadsUpdates }
    var lastCheck: Date? { updater.lastUpdateCheckDate }
    func check() { updater.checkForUpdates() }

    /// The date of the last check sends no change of its own. A check that ends makes `canCheckForUpdates` true again,
    /// and the date is read then.
    func onChange(_ changed: @escaping @MainActor () -> Void) {
        watches.removeAll()
        let keys: [KeyPath<SPUUpdater, Bool>] = [\.canCheckForUpdates, \.automaticallyChecksForUpdates, \.automaticallyDownloadsUpdates]
        for key in keys {
            updater.publisher(for: key)
                .receive(on: RunLoop.main)
                .sink { _ in MainActor.assumeIsolated { changed() } }
                .store(in: &watches)
        }
    }

    /// True when Info.plist names a feed and carries a public key that is not the build placeholder.
    nonisolated static func isConfigured(info: [String: Any]) -> Bool {
        guard let feed = info["SUFeedURL"] as? String, !feed.isEmpty,
              let key = info["SUPublicEDKey"] as? String else { return false }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.hasPrefix("__")
    }
}

/// Follows `SPUUpdater.canCheckForUpdates`, so the menu item is disabled while a check is already running.
@MainActor
final class CheckForUpdatesModel: ObservableObject {
    @Published var canCheckForUpdates = false

    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .assign(to: &$canCheckForUpdates)
    }
}

struct CheckForUpdatesButton: View {
    @ObservedObject private var model: CheckForUpdatesModel
    private let updater: SPUUpdater

    init(updater: SPUUpdater) {
        self.updater = updater
        model = CheckForUpdatesModel(updater: updater)
    }

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!model.canCheckForUpdates)
    }
}

/// "Check for Updates…" in the app menu, under "About Heron". Nothing when updates are not set up.
struct UpdateCommands: Commands {
    let updates: AppUpdates?

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if let updates {
                CheckForUpdatesButton(updater: updates.controller.updater)
            }
        }
    }
}
