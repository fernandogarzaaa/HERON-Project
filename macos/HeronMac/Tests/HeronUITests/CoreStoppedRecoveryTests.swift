import XCTest
@testable import HeronUI

final class CoreStoppedRecoveryTests: XCTestCase {
    private let backups = URL(fileURLWithPath: "/Users/sam/.heron/backups", isDirectory: true)

    func testAnOrdinaryStopLeavesTheCardAsItWas() {
        XCTAssertNil(CoreStoppedRecovery.parse(details: "Heron's core exited with status 1.\nlast log line", defaultBackups: backups))
        XCTAssertNil(CoreStoppedRecovery.parse(details: "Heron's core couldn't start (/usr/bin/heron): denied", defaultBackups: backups))
    }

    func testBareRestoreAndAngleBracketPlaceholdersAreNotCopyableCommands() throws {
        let bare = """
        /Users/sam/.heron/heron.db was last used by a newer version of Heron (data format 12; this version understands up to 11). Nothing was changed. Install the newer version, or restore an older copy from /Users/sam/.heron/backups with `heron restore`.
        """
        let foundBare = try XCTUnwrap(CoreStoppedRecovery.parse(details: bare, defaultBackups: backups))
        XCTAssertNil(foundBare.restoreCommand)
        XCTAssertEqual(foundBare.backupsFolder.path, "/Users/sam/.heron/backups")

        let placeholder = #"Close Heron, move heron.db aside, then restore a copy from /Users/sam/.heron/backups with `heron restore <file>`."#
        let foundPlaceholder = try XCTUnwrap(CoreStoppedRecovery.parse(details: placeholder, defaultBackups: backups))
        XCTAssertNil(foundPlaceholder.restoreCommand)

        let pathPlaceholder = #"restore with `heron restore <path>`."#
        XCTAssertNil(try XCTUnwrap(CoreStoppedRecovery.parse(details: pathPlaceholder, defaultBackups: backups)).restoreCommand)
    }

    func testAConcreteRealPathInTheErrorDetailsIsPreservedAndShellQuoted() throws {
        let details = #"Close Heron, then restore a copy from /tmp/heron-home/backups with `heron restore /tmp/heron-home/backups/heron-before-upgrade-from-v8-1.db`."#
        let found = try XCTUnwrap(CoreStoppedRecovery.parse(details: details, defaultBackups: backups))
        XCTAssertEqual(found.restoreCommand, "heron restore '/tmp/heron-home/backups/heron-before-upgrade-from-v8-1.db'")
        XCTAssertEqual(found.backupsFolder.path, "/tmp/heron-home/backups")
        XCTAssertFalse(try XCTUnwrap(found.restoreCommand).contains("<"))
    }

    func testTheNewestBeforeUpgradeSnapshotInTheBackupsFolderIsDiscoveredAndShellQuoted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("heron-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let older = folder.appendingPathComponent("heron-before-upgrade-from-v7-1.db")
        let newer = folder.appendingPathComponent("heron-before-upgrade-from-v8-2.db")
        try Data("old".utf8).write(to: older)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: older.path)
        try Data("new".utf8).write(to: newer)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 200)], ofItemAtPath: newer.path)

        let found = try XCTUnwrap(CoreStoppedRecovery.parse(details: "The pre-upgrade snapshot is missing, so this schema downgrade cannot go on.", defaultBackups: folder))
        let resolved = newer.standardizedFileURL.resolvingSymlinksInPath()
        XCTAssertEqual(found.restoreCommand, "heron restore \(CoreStoppedRecovery.shellQuote(resolved.path))")
        XCTAssertEqual(found.backupsFolder.standardizedFileURL.resolvingSymlinksInPath(), folder.standardizedFileURL.resolvingSymlinksInPath())
        XCTAssertFalse(try XCTUnwrap(found.restoreCommand).contains("<"))
        XCTAssertFalse(try XCTUnwrap(found.restoreCommand).contains("heron-before-upgrade.db'"))
    }

    func testAnEmptyOrMissingBackupsFolderProducesNoBogusCommandAndNoPlaceholder() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("heron-missing-\(UUID().uuidString)", isDirectory: true)
        let foundMissing = try XCTUnwrap(CoreStoppedRecovery.parse(details: "schema downgrade: restore with `heron restore <file>`.", defaultBackups: missing))
        XCTAssertNil(foundMissing.restoreCommand)
        XCTAssertEqual(foundMissing.backupsFolder, missing)

        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("heron-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        let foundEmpty = try XCTUnwrap(CoreStoppedRecovery.parse(details: "The pre-upgrade snapshot is missing.", defaultBackups: empty))
        XCTAssertNil(foundEmpty.restoreCommand)
    }
}
