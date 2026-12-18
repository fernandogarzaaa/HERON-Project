import XCTest
import HeronCore

@MainActor
final class VMTests: XCTestCase {
    func testGuestAgentMatchesThePackagingScript() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let file = try String(contentsOf: root.appendingPathComponent("packaging/vm/guest-agent.py"), encoding: .utf8)
        XCTAssertEqual(GuestAgent.source, file)
        XCTAssertTrue(GuestAgent.source.contains("AF_VSOCK"))
        XCTAssertTrue(GuestAgent.source.contains("launch_browser"))
    }

    func testTheAppEntitlementIncludesVirtualization() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let entitlements = try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("packaging/macos/Heron.entitlements")), options: [], format: nil) as? [String: Any]
        XCTAssertEqual(entitlements?["com.apple.security.virtualization"] as? Bool, true)
    }

    func testCloudInitCarriesTheAgentAndNoHostPath() {
        let rendered = CloudInit.render(script: "print('hi')\n")
        XCTAssertTrue(rendered.userData.hasPrefix("#cloud-config"))
        XCTAssertTrue(rendered.userData.contains("heron-guest-agent"))
        XCTAssertTrue(rendered.userData.contains(Data("print('hi')\n".utf8).base64EncodedString()))
        XCTAssertFalse(rendered.userData.contains("/Users"))
        XCTAssertFalse(rendered.userData.contains(".ssh"))
        XCTAssertTrue(rendered.metaData.contains("instance-id: heron-linux"))
    }

    func testFramesRoundTripAnExecTranscript() throws {
        let line = try VMFrames.execLine(id: "a", command: "uname -a", timeout: 5)
        let text = String(decoding: line, as: UTF8.self)
        XCTAssertTrue(text.hasSuffix("\n"))
        let transcript = text + #"{"v":1,"id":"a","stream":"stdout","data":"Linux\n"}"# + "\n" + #"{"v":1,"id":"a","stream":"exit","code":0}"# + "\n"
        let collected = try VMFrames.collect(transcript: transcript)
        XCTAssertEqual(collected.stdout, "Linux\n")
        XCTAssertEqual(collected.code, 0)
    }

    func testShareAndEphemeralPathsFailClosed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let workspace = root.appendingPathComponent("ws", isDirectory: true)
        let heron = root.appendingPathComponent("home", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: heron, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: user.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: user.appendingPathComponent("Library/Keychains"), withIntermediateDirectories: true)
        try VMPathPolicy.checkShare(path: workspace, workspace: workspace, heronHome: heron, userHome: user)
        XCTAssertThrowsError(try VMPathPolicy.checkShare(path: heron, workspace: workspace, heronHome: heron, userHome: user))
        XCTAssertThrowsError(try VMPathPolicy.checkShare(path: user, workspace: workspace, heronHome: heron, userHome: user))
        XCTAssertThrowsError(try VMPathPolicy.checkShare(path: user.appendingPathComponent(".ssh"), workspace: workspace, heronHome: heron, userHome: user))
        XCTAssertThrowsError(try VMPathPolicy.checkShare(path: user.appendingPathComponent("Library/Keychains"), workspace: workspace, heronHome: heron, userHome: user))
        let secret = workspace.appendingPathComponent(".ssh", isDirectory: true)
        try FileManager.default.createDirectory(at: secret, withIntermediateDirectories: true)
        XCTAssertThrowsError(try VMPathPolicy.checkShare(path: secret, workspace: workspace, heronHome: heron, userHome: user))
        XCTAssertThrowsError(try VMPathPolicy.ephemeralDirectory(home: heron, taskId: "../linux"))
        let dir = try VMPathPolicy.ephemeralDirectory(home: heron, taskId: "task_1")
        XCTAssertTrue(dir.path.hasSuffix("/vms/ephemeral/task_1"))
        XCTAssertThrowsError(try VMPathPolicy.requireURL("javascript:alert(1)"))
        XCTAssertNoThrow(try VMPathPolicy.requireURL("https://example.com/a"))
        XCTAssertThrowsError(try GuiAction(action: "click", x: -1, y: 2).validate())
        XCTAssertNoThrow(try GuiAction(action: "click", x: 1, y: 2).validate())
    }

    func testCopyOnWriteClonesASmallFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("golden")
        let destination = root.appendingPathComponent("clone")
        try Data("golden-disk".utf8).write(to: source)
        let outcome = try EphemeralClone.copyOnWrite(from: source, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("golden-disk".utf8))
        XCTAssertTrue(outcome.usedClonefile)
        XCTAssertThrowsError(try EphemeralClone.copyOnWrite(from: source, to: destination))
    }

    func testMockLifecycleNeverTouchesTheHost() async throws {
        let backend = MockVMBackend()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let workspace = root.appendingPathComponent("ws", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        backend.setLocations(home: root.appendingPathComponent("home"), workspace: workspace)
        let created = try await backend.create(VMCreateSpec())
        XCTAssertEqual(created.power, .stopped)
        let running = try await backend.boot(id: "linux")
        XCTAssertEqual(running.power, .running)
        let exec = try await backend.exec(id: "linux", command: "touch ran-on-host", timeout: 5, taskId: "")
        XCTAssertEqual(exec.stdout, "vm-ok\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("ran-on-host").path))
        let gui = try await backend.gui(id: "linux", action: GuiAction(action: "click", x: 4, y: 5), taskId: "")
        XCTAssertEqual(gui.message, "click ok")
        do {
            _ = try await backend.spawnEphemeral(taskId: "task1", resources: .ephemeralDefault)
            XCTFail("spawned without a golden image")
        } catch {}
        _ = try await backend.stop(id: "linux")
        _ = try await backend.promoteGolden(id: "linux")
        let ephemeral = try await backend.spawnEphemeral(taskId: "task1", resources: .ephemeralDefault)
        XCTAssertEqual(ephemeral.taskId, "task1")
        XCTAssertTrue(ephemeral.shares.isEmpty)
        try await backend.teardownEphemeral(taskId: "task1")
        do {
            try await backend.teardownEphemeral(taskId: "../x")
            XCTFail("tore down a path that leaves the ephemeral directory")
        } catch {}
        _ = try await backend.stop(id: "linux")
        do {
            _ = try await backend.exec(id: "linux", command: "true", timeout: 1, taskId: "")
            XCTFail("ran a command after the VM stopped")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("will not run this on the host"))
        }
    }

    func testMacOSDesktopBackendIsPhase2() async {
        let backend = MacOSDesktopVMBackend()
        do {
            _ = try await backend.boot(id: "desktop")
            XCTFail("phase 2 booted")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("VZMacOSVirtualMachine"))
        }
        XCTAssertEqual(VMBackendKind.macOSDesktop.phase2Symbols.first, "VZMacOSVirtualMachine")
    }

    func testLinuxCreateFailsClosedWithoutAnImage() async {
        let backend = LinuxVMBackend(userHome: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        backend.setLocations(home: home, workspace: home.appendingPathComponent("ws"))
        do {
            _ = try await backend.create(VMCreateSpec())
            XCTFail("created a VM without an image")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("cloud image"))
        }
        do {
            _ = try await backend.exec(id: "linux", command: "true", timeout: 1, taskId: "")
            XCTFail("ran without a VM")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("will not run this on the host"))
        }
    }

    func testRealBootIsLocalOnly() async throws {
        guard ProcessInfo.processInfo.environment["HERON_VM_BOOT"] == "1" else {
            throw XCTSkip("Set HERON_VM_BOOT=1 on a Mac with a cloud image to boot a real VM")
        }
        let backend = VMHost.shared.linux
        _ = try await backend.boot(id: "linux")
        let running = try await backend.list()
        XCTAssertTrue(running.contains { $0.id == "linux" && $0.power == .running })
    }
}
