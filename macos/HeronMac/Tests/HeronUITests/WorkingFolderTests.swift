import XCTest
import HeronCore
@testable import HeronUI

/// Settings › General › Working folder: pick, confirm, and work there once the core has started again.
@MainActor
final class WorkingFolderTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/sam", isDirectory: true)
    private let picked = URL(fileURLWithPath: "/Users/sam/Plans", isDirectory: true)

    private func loaded() async -> (AppModel, PreviewCoreClient) {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.refreshState()
        await model.settings.load()
        model.settings.homeFolder = home
        return (model, client)
    }

    func test_aPickedFolderIsUsedOnceTheCoreHasRestarted() async throws {
        let (model, client) = await loaded()
        let settings = model.settings
        settings.pickFolder(picked)
        XCTAssertEqual(settings.folderChoice, "/Users/sam/Plans")
        XCTAssertEqual(settings.workspace, "~/Work", "picking changes nothing yet")
        let saved = await settings.confirmFolder()
        XCTAssertTrue(saved)
        XCTAssertNil(settings.folderChoice)
        XCTAssertEqual(settings.folderWaiting, "/Users/sam/Plans")
        XCTAssertEqual(settings.workspace, "~/Work", "the running core still works in the old folder")
        await settings.checkFolder()
        XCTAssertEqual(settings.folderWaiting, "/Users/sam/Plans", "it waits until the core has started again")
        client.simulateCoreRestart()
        await settings.checkFolder()
        XCTAssertNil(settings.folderWaiting)
        XCTAssertEqual(settings.workspace, "/Users/sam/Plans")
        XCTAssertNil(settings.folderError)
    }

    func test_cancelOrAFailedSaveKeepsTheFolder() async throws {
        let (model, client) = await loaded()
        let settings = model.settings
        settings.pickFolder(picked)
        settings.cancelFolder()
        XCTAssertNil(settings.folderChoice)
        let nothing = await settings.confirmFolder()
        XCTAssertFalse(nothing)
        settings.pickFolder(picked)
        client.failWrites(with: .failed("disk full"))
        let saved = await settings.confirmFolder()
        XCTAssertFalse(saved)
        XCTAssertEqual(settings.folderError, "disk full")
        XCTAssertNil(settings.folderWaiting)
        client.simulateCoreRestart()
        await settings.checkFolder()
        XCTAssertEqual(settings.workspace, "~/Work")
    }

    func test_aFolderTheCoreRefusesIsNamedAndStaysPicked() async throws {
        let (model, client) = await loaded()
        let settings = model.settings
        client.failWrites(with: .failed("There is no folder at /Users/sam/Plans."))
        settings.pickFolder(picked)
        let folder = try XCTUnwrap(settings.folderChoice)
        // The dialog closes before its button's work begins.
        settings.cancelFolder()
        let saved = await settings.confirmFolder(folder)
        XCTAssertFalse(saved)
        XCTAssertEqual(settings.folderError, "There is no folder at /Users/sam/Plans.")
        XCTAssertEqual(settings.folderRefused, folder, "choosing again starts there")
        XCTAssertNil(settings.folderWaiting)
        client.failWrites(with: nil)
        settings.pickFolder(picked)
        XCTAssertNil(settings.folderRefused)
        let again = await settings.confirmFolder(folder)
        XCTAssertTrue(again)
        XCTAssertNil(settings.folderError)
    }

    func test_theWholeHomeFolderIsNotAWorkingFolder() async {
        let (model, _) = await loaded()
        for path in ["/", "/Users", "/Users/sam"] {
            model.settings.pickFolder(URL(fileURLWithPath: path, isDirectory: true))
            XCTAssertNil(model.settings.folderChoice, path)
            XCTAssertNotNil(model.settings.folderError, path)
        }
        model.settings.pickFolder(picked)
        XCTAssertNil(model.settings.folderError)
    }

    func test_pickingTheFolderInUseAgainTakesBackAWaitingOne() async throws {
        let (model, client) = await loaded()
        let settings = model.settings
        settings.pickFolder(picked)
        await settings.confirmFolder()
        client.simulateCoreRestart()
        await settings.checkFolder()
        settings.pickFolder(picked)
        XCTAssertNil(settings.folderChoice, "Heron works there already")
        settings.pickFolder(home.appendingPathComponent("Other"))
        await settings.confirmFolder()
        settings.pickFolder(picked)
        await settings.confirmFolder()
        XCTAssertNil(settings.folderWaiting, "nothing is left to wait for")
    }
}
