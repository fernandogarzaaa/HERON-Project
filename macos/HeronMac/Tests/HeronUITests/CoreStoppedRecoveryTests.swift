import XCTest
@testable import HeronUI

final class CoreStoppedRecoveryTests: XCTestCase {
    private let backups = URL(fileURLWithPath: "/Users/sam/.heron/backups", isDirectory: true)

    func testAnOrdinaryStopLeavesTheCardAsItWas() {
        XCTAssertNil(CoreStoppedRecovery.parse(details: "Heron's core exited with status 1.\nlast log line", defaultBackups: backups))
        XCTAssertNil(CoreStoppedRecovery.parse(details: "Heron's core couldn't start (/usr/bin/heron): denied", defaultBackups: backups))
    }

    func testASchemaDowngradeWithTheCommandAndFolderInTheDetails() throws {
        let details = """
        /Users/sam/.heron/heron.db was last used by a newer version of Heron (data format 12; this version understands up to 11). Nothing was changed. Install the newer version, or restore an older copy from /Users/sam/.heron/backups with `heron restore`.
        """
        let found = try XCTUnwrap(CoreStoppedRecovery.parse(details: details, defaultBackups: backups))
        XCTAssertEqual(found.restoreCommand, "heron restore")
        XCTAssertEqual(found.backupsFolder.path, "/Users/sam/.heron/backups")
    }

    func testAMissingSnapshotWithoutAPathUsesTheDefaultBackupsFolder() throws {
        let found = try XCTUnwrap(CoreStoppedRecovery.parse(details: "The pre-upgrade snapshot is missing, so this schema downgrade cannot go on.", defaultBackups: backups))
        XCTAssertEqual(found.backupsFolder, backups)
        XCTAssertTrue(found.restoreCommand.hasPrefix("heron restore"), found.restoreCommand)
        XCTAssertTrue(found.restoreCommand.contains("/Users/sam/.heron/backups"), found.restoreCommand)
    }

    func testAnExplicitRestoreCommandAndBackupFileAreKept() throws {
        let details = #"Close Heron, then restore a copy from /tmp/heron-home/backups with `heron restore /tmp/heron-home/backups/heron-before-upgrade-from-v8-1.db`."#
        let found = try XCTUnwrap(CoreStoppedRecovery.parse(details: details, defaultBackups: backups))
        XCTAssertEqual(found.restoreCommand, "heron restore /tmp/heron-home/backups/heron-before-upgrade-from-v8-1.db")
        XCTAssertEqual(found.backupsFolder.path, "/tmp/heron-home/backups")
    }
}
