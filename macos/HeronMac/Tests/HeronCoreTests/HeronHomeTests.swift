import XCTest
@testable import HeronCore

/// A copy of the app with a data folder of its own must not stop the usual Heron's core or change its preferences.
final class HeronHomeTests: XCTestCase {
    private let userHome = URL(fileURLWithPath: "/Users/sam", isDirectory: true)

    private func separate(_ path: String?) -> URL? {
        HeronHome.separate(environment: path.map { ["HERON_HOME": $0] } ?? [:], userHome: userHome)
    }

    func testTheBackupsFolderFollowsTheActiveHeronHome() {
        XCTAssertEqual(HeronHome.backupsFolder(environment: [:], userHome: userHome).path, "/Users/sam/.heron/backups")
        XCTAssertEqual(HeronHome.backupsFolder(environment: ["HERON_HOME": "/Users/sam/HeronTest/data"], userHome: userHome).path, "/Users/sam/HeronTest/data/backups")
    }

    func testOnlyAnotherFolderCountsAsSeparate() {
        XCTAssertNil(separate(nil))
        XCTAssertNil(separate(""))
        XCTAssertNil(separate("/Users/sam/.heron"))
        XCTAssertNil(separate("/Users/sam/.heron/"))
        XCTAssertNil(separate("/Users/sam/HeronTest/../.heron"))
        XCTAssertEqual(separate("/Users/sam/HeronTest/data")?.path, "/Users/sam/HeronTest/data")
    }

    func testEachDataFolderHasItsOwnNoteOfTheCore() {
        let usual = HeronHome.corePidFile(separate: nil)
        XCTAssertTrue(usual.path.hasSuffix("Application Support/Heron/core.pid"), "the usual Heron still finds the core of the version before")
        let test = HeronHome.corePidFile(separate: separate("/Users/sam/HeronTest/data"))
        XCTAssertEqual(test.path, "/Users/sam/HeronTest/data/core.pid")
    }

    func testEachDataFolderHasItsOwnPreferences() throws {
        XCTAssertTrue(HeronHome.defaults(separate: nil) === UserDefaults.standard)
        let home = try XCTUnwrap(separate("/Users/sam/heron-test-\(UUID().uuidString)"))
        let name = HeronHome.suiteName(for: home)
        let defaults = HeronHome.defaults(separate: home)
        defer { defaults.removePersistentDomain(forName: name) }
        let key = "heron.test.\(UUID().uuidString)"
        defaults.set(true, forKey: key)
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
        XCTAssertTrue(HeronHome.defaults(separate: home).bool(forKey: key), "the next launch finds them again")
        XCTAssertNotEqual(name, HeronHome.suiteName(for: userHome))
    }
}
