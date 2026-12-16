import Combine
import Foundation
import Sparkle
import SwiftUI

/// Sparkle 2 auto-updates (docs/designs/sparkle-updater.md).
///
/// The feed, the public EdDSA key and the daily check come from Info.plist, which
/// packaging/macos/build-app.sh writes. A build made without a public key (CI, a local build before the
/// owner has run `generate_keys`, `swift run`) has neither `SUPublicEDKey` nor `SUFeedURL`, and then no
/// updater is started and no menu item is shown: an ad-hoc signed app without a key could never accept an
/// update, so a "Check for Updates…" item would only ever show an error.
@MainActor
final class AppUpdates {
    let controller: SPUStandardUpdaterController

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
