import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Every page and every Settings tab at the standard and the largest text size, when `HERON_PROOF_DIR` names a folder.
@MainActor
final class TextSizeProofTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    func testDrawEveryPage() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for choice in [TextSizeChoice.m, .xl] {
            let client = PreviewCoreClient()
            client.seedLongConversation()
            let preferences = DisplayPreferences(defaults: TestDefaults.make())
            preferences.textSize = choice
            let model = AppModel(client: client, preferences: preferences, userFirstName: "Sam")
            await model.refreshState()
            await model.chat.open(id: "s-long")
            await model.inbox.load()
            await model.tasks.load()
            await model.settings.load()
            // The smallest window for the largest words, which is where they have least room.
            let window = choice == .m ? CGSize(width: 1100, height: 760) : WindowMinimum.main
            for page in Destination.allCases {
                model.selection = page
                let view = HeronThemed(preferences: preferences) {
                    HStack(spacing: 0) {
                        SidebarView(model: model).frame(width: 240)
                        DestinationView(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                try await write(view, to: dir.appendingPathComponent("\(choice.rawValue)-\(page).png"), size: window)
            }
            for tab in SettingsTab.allCases {
                let view = HeronThemed(preferences: preferences) { SettingsTabContent(model: model, tab: tab) }
                try await write(view, to: dir.appendingPathComponent("\(choice.rawValue)-settings-\(tab).png"), size: CGSize(width: 780, height: 560))
            }
        }
    }

    private func write<V: View>(_ view: V, to file: URL, size: CGSize) async throws {
        let content = view.environment(\.colorScheme, .light).environment(\.heronSnapshotMode, true)
            .frame(width: size.width, height: size.height, alignment: .topLeading).background(HeronTheme.default.window)
        // Shown once first: a page loads what it shows when it appears, and only while this test waits.
        let shown = Snapshot.makeHosted(content, size: size)
        Snapshot.settle(shown.view)
        try await Task.sleep(for: .milliseconds(500))
        withExtendedLifetime(shown) {}
        try Snapshot.pngData(try Snapshot.renderHosted(content, size: size, dark: false)).write(to: file)
    }
}
