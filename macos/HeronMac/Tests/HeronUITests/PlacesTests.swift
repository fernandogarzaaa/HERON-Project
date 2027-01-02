import XCTest
import HeronCore
@testable import HeronUI

/// Five places hold every page, and the search finds each one by its old name too.
@MainActor
final class PlacesTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private func makeModel() async throws -> AppModel {
        let client = PreviewCoreClient()
        try await client.acceptRiskNotice(version: 3)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.bootstrap()
        await model.finishFirstRun()
        model.showsWayAround = false
        return model
    }

    func testEveryPageIsInExactlyOnePlace() {
        XCTAssertEqual(Place.rows.map(\.title), ["Home", "Chat", "Projects", "Agents", "Office"])
        XCTAssertEqual(Place.rows.compactMap(\.shortcutDigit), [1, 2, 3, 4, 5])
        let pages = Place.allCases.flatMap(\.pages)
        XCTAssertEqual(pages.count, Destination.allCases.count)
        XCTAssertEqual(Set(pages), Set(Destination.allCases))
        for page in Destination.allCases where page != page.place.front && !page.place.segments.contains(page) {
            XCTAssertNotNil(page.parent, "\(page) has no way back")
        }
    }

    func testAdvancedHoldsEveryTabAndEveryPageOfSettingsOnce() {
        let entries = SettingsEntry.groups.flatMap(\.entries)
        XCTAssertEqual(entries.count, Set(entries).count)
        for tab in SettingsTab.allCases { XCTAssertTrue(entries.contains(.tab(tab)), tab.title) }
        // Connectors holds the apps and plugins to add.
        for page in Place.settings.pages where page != .settings && page != .plugins { XCTAssertTrue(entries.contains(.page(page)), page.title) }
    }

    func testTheSearchFindsEveryPageByItsNewAndItsOldName() async throws {
        let model = try await makeModel()
        model.search.open()
        XCTAssertTrue(model.search.isOpen)
        for page in Destination.allCases where page != .settings {
            for name in [page.title, page.formerName].compactMap({ $0 }) {
                model.search.query = name
                let found = try XCTUnwrap(model.search.items.first { $0.title == page.title }, "\(name) finds nothing")
                model.search.choose(found)
                XCTAssertEqual(model.selection, page, name)
                model.search.open()
            }
        }
        model.search.query = "sign in"
        XCTAssertEqual(model.search.items.first?.title, "AI accounts")
        model.search.query = "connections"
        XCTAssertEqual(model.search.items.first?.title, "Connectors")
    }

    func testTheSearchDoesSmallThings() async throws {
        let model = try await makeModel()
        model.search.open()
        model.search.query = "dark mode on"
        model.search.chooseMarked()
        XCTAssertEqual(model.preferences.appearance, .dark)
        XCTAssertFalse(model.search.isOpen)
        model.search.open()
        model.search.query = "Pause Heron"
        XCTAssertEqual(model.search.items.first?.title, "Pause Heron")
        model.search.query = "call heron"
        XCTAssertEqual(model.search.items.first?.title, "Call Heron")
        model.search.query = "something nobody has"
        XCTAssertTrue(model.search.items.isEmpty, "only Ask Heron is left")
    }

    func testAReminderIsReadIntoWhatAndWhen() {
        let friday = Reminder.read("remind me to pay the internet on January 8, 2027")
        XCTAssertEqual(friday?.title, "pay the internet")
        XCTAssertEqual(friday?.due, "2027-01-08")
        XCTAssertEqual(Reminder.read("Remind me to water the plants"), Reminder(title: "water the plants", day: nil))
        XCTAssertNotNil(Reminder.read("remind me to call Mia tomorrow")?.day)
        XCTAssertEqual(Reminder.read("remind me to call Mia tomorrow")?.hasTime, false)
        XCTAssertEqual(Reminder.read("remind me to call Mia tomorrow at 5pm")?.hasTime, true)
        XCTAssertNil(Reminder.read("remind me to "))
        XCTAssertNil(Reminder.read("what should I be reminded of?"))
    }

    func testSettingsKeepsItsListAndItsWayBack() async throws {
        let model = try await makeModel()
        model.openSettingsList()
        XCTAssertTrue(model.showsSimpleSettings)
        model.openSettings(.voice)
        XCTAssertFalse(model.showsSimpleSettings)
        XCTAssertEqual(model.settingsEntry, .tab(.voice))
        model.goBack()
        XCTAssertTrue(model.showsSimpleSettings)
        model.go(.memory)
        XCTAssertEqual(model.settingsEntry, .page(.memory))
        model.goBack()
        XCTAssertTrue(model.showsSimpleSettings)
        model.preferences.advancedSettings = true
        XCTAssertFalse(model.showsSimpleSettings)
        model.go(.schedules)
        model.goBack()
        XCTAssertEqual(model.selection, .jobs)
    }

    func testHomeSaysWhatMatters() {
        let day = Date(timeIntervalSince1970: 1_798_876_800) // Saturday, January 2, 2027, noon UTC
        XCTAssertTrue(HomeWords.line(now: day, waiting: 2, running: 1, done: 3, agent: "Heron").hasSuffix("January 2. Two things need you."))
        XCTAssertTrue(HomeWords.line(now: day, waiting: 0, running: 0, done: 5, agent: "Heron").hasSuffix("Nothing needs you. Heron finished five things today."))
    }
}
