import SwiftUI
import XCTest
import HeronCore
@testable import HeronUI

@MainActor
private final class FakeUpdater: UpdateSystem {
    var canCheck = true { didSet { changed?() } }
    var checksAutomatically = true
    var installsAutomatically = false
    var lastCheck: Date?
    var checks = 0
    private var changed: (@MainActor () -> Void)?
    func check() { checks += 1; canCheck = false }
    func onChange(_ changed: @escaping @MainActor () -> Void) { self.changed = changed }
}

@MainActor
final class UpdatesTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    func testABuildWithoutAnUpdaterSaysSoAndChecksNothing() {
        let store = UpdatesStore(version: "0.4.2")
        store.check()
        store.setChecksAutomatically(true)
        XCTAssertFalse(store.isSetUp || store.canCheck || store.checksAutomatically)
        XCTAssertEqual(store.version, "0.4.2")
    }

    func testACheckRunsOnceAndTheButtonComesBackWhenItEnds() {
        let updater = FakeUpdater(), store = UpdatesStore(version: "0.4.2")
        store.connect(updater)
        XCTAssertTrue(store.isSetUp && store.canCheck)
        XCTAssertNil(store.lastCheck)

        store.check()
        store.check()
        XCTAssertEqual(updater.checks, 1, "a second click while it looks does nothing")
        XCTAssertFalse(store.canCheck)

        let ended = Date(timeIntervalSince1970: 1_798_800_000)
        updater.lastCheck = ended
        updater.canCheck = true
        XCTAssertTrue(store.canCheck)
        XCTAssertEqual(store.lastCheck, ended)
    }

    func testTheSwitchIsTheUpdatersOwnAndTheNoteFollowsIt() {
        let updater = FakeUpdater(), store = UpdatesStore(version: "0.4.2")
        store.connect(updater)
        XCTAssertTrue(store.checksAutomatically)
        XCTAssertTrue(store.automaticNote.contains("asks before it installs"))

        updater.installsAutomatically = true
        store.refresh()
        XCTAssertTrue(store.automaticNote.contains("installs it when you quit"))

        store.setChecksAutomatically(false)
        XCTAssertFalse(updater.checksAutomatically || store.checksAutomatically)
        XCTAssertTrue(store.automaticNote.contains("only when you ask"))
    }

    /// Pictures of Settings › General with and without an updater, when `HERON_PROOF_DIR` names a folder.
    func testRenderUpdatesInSettings() throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true), size = CGSize(width: 780, height: 560)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, connected, dark) in [("updates-light", true, false), ("updates-dark", true, true), ("updates-not-set-up", false, false)] {
            let model = AppModel(client: PreviewCoreClient(), preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
            let updater = FakeUpdater()
            updater.lastCheck = Date(timeIntervalSince1970: 1_798_800_000)
            if connected { model.updates.connect(updater) }
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let view = SettingsTabContent(model: model, tab: .general)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.heronTheme, theme)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(theme.window)
            let rep = NSBitmapImageRep(cgImage: try Snapshot.renderHosted(view, size: size, dark: dark))
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 2_000, "it drew something")
            try png.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }
}
