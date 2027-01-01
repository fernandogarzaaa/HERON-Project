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

    func testRestoreAndOpenFolderUseTheSameSpacedPath() throws {
        let folder = "/Users/sam/Library/Application Support/Heron/backups"
        let file = "\(folder)/heron-before-upgrade-from-v11-1.db"
        let details = "Use `heron restore \"\(file)\"`."
        let found = try XCTUnwrap(CoreStoppedRecovery.parse(details: details, defaultBackups: backups))
        XCTAssertEqual(found.backupsFolder.path, folder)
        XCTAssertEqual(found.restoreCommand, "heron restore '\(file)'")
    }

    func testDowngradeUsesOnlyTheNamedFormatInTheReportedBackupsFolder() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("Heron data \(UUID().uuidString)", isDirectory: true)
        let folder = home.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let details = "\(home.path)/heron.db was last used by a newer version of Heron (data format 21; this version understands up to 11). Restore an older copy from \(folder.path) with `heron restore`."
        func add(_ name: String, at time: TimeInterval) throws -> String {
            let url = folder.appendingPathComponent(name)
            try Data("fixture".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: url.path)
            return "heron restore \(CoreStoppedRecovery.shellQuote(url.standardizedFileURL.resolvingSymlinksInPath().path))"
        }
        _ = try add("heron-before-upgrade-from-v21-1.db", at: 500)
        _ = try add("heron-before-upgrade-from-v110-1.db", at: 600)
        let mismatch = try XCTUnwrap(CoreStoppedRecovery.parse(details: details, defaultBackups: home))
        XCTAssertEqual(mismatch.backupsFolder.path, folder.path)
        XCTAssertNil(mismatch.restoreCommand)
        let first = try add("heron-before-upgrade-from-v11-1.db", at: 100)
        XCTAssertEqual(CoreStoppedRecovery.parse(details: details, defaultBackups: home)?.restoreCommand, first)
        let second = try add("heron-pre-upgrade-v11-2.db", at: 200)
        XCTAssertEqual(CoreStoppedRecovery.parse(details: details, defaultBackups: home)?.restoreCommand, second)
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
