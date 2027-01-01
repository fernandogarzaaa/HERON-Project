import Virtualization
import XCTest
@testable import HeronCore

/// Leaves half an install behind.
private final class FailingInstaller: MacOSGuestInstaller {
    func install(ipsw: URL?, machineDirectory: URL, imageDirectory: URL, resources: VMResources, progress: @escaping (MacOSInstallEvent) -> Void) async throws -> MacOSPreparedGuest {
        try FileManager.default.createDirectory(at: machineDirectory, withIntermediateDirectories: true)
        try Data("half".utf8).write(to: machineDirectory.appendingPathComponent("disk.img"))
        throw VMError.unavailable("the download stopped")
    }
}

private final class PhaseLog {
    var phases: [String] = []
}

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

    func testAnImageStaysUntilItsSuccessorIsWhole() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appendingPathComponent("disk.img")
        try EphemeralClone.replacing(image) { try Data("one".utf8).write(to: $0) }
        XCTAssertThrowsError(try EphemeralClone.replacing(image) {
            try Data("half".utf8).write(to: $0)
            throw VMError.rejected("the disk is full")
        })
        XCTAssertEqual(try Data(contentsOf: image), Data("one".utf8))
        try EphemeralClone.replacing(image) { try Data("two".utf8).write(to: $0) }
        XCTAssertEqual(try Data(contentsOf: image), Data("two".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["disk.img"])
    }

    func testAScreenActionThatFailedInTheGuestIsAFailure() throws {
        func answer(_ gui: String, _ code: Int) -> String {
            #"{"v":1,"id":"a","stream":"gui",\#(gui)}"# + "\n" + #"{"v":1,"id":"a","stream":"exit","code":\#(code)}"# + "\n"
        }
        XCTAssertThrowsError(try VMFrames.collectGui(transcript: answer(#""ok":false,"error":"no display in the guest""#, 1), action: "click")) {
            XCTAssertTrue($0.localizedDescription.contains("no display in the guest"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try VMFrames.collectGui(transcript: answer(#""ok":true"#, 1), action: "click"))
        XCTAssertThrowsError(try VMFrames.collectGui(transcript: answer(#""ok":true"#, 0), action: "screenshot"), "no picture")
        XCTAssertThrowsError(try VMFrames.collectGui(transcript: #"{"v":1,"id":"a","stream":"exit","code":0}"#, action: "click"), "nothing about the click")
        XCTAssertEqual(try VMFrames.collectGui(transcript: answer(#""ok":true"#, 0), action: "click").message, "click ok")
        XCTAssertEqual(try VMFrames.collectGui(transcript: answer(#""ok":true,"png_base64":"cG5n""#, 0), action: "screenshot").pngBase64, "cG5n")
    }

    func testALinuxVMKeepsItsDiskAndSettings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), workspace = root.appendingPathComponent("ws")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let image = VMPathPolicy.defaultImage(home: home)
        try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("image".utf8).write(to: image)
        func backend() -> LinuxVMBackend {
            let backend = LinuxVMBackend(userHome: root.appendingPathComponent("user"))
            backend.setLocations(home: home, workspace: workspace)
            return backend
        }
        let first = backend()
        _ = try await first.create(VMCreateSpec(resources: VMResources(cpu: 2, memoryMib: 2048, diskGib: 8)))
        let shared = try await first.setShares(id: "linux", grants: [VMShareGrant(hostPath: workspace.path)])
        let directory = try VMPathPolicy.machineDirectory(home: home, id: "linux")
        func length() throws -> Int { try XCTUnwrap(directory.appendingPathComponent("disk.img").resourceValues(forKeys: [.fileSizeKey]).fileSize) }
        XCTAssertEqual(try length(), 8 << 30)

        do {
            _ = try await first.create(VMCreateSpec())
            XCTFail("created the VM a second time")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("already exists"), error.localizedDescription)
        }
        var listed = try await first.list()
        XCTAssertEqual(listed, [shared])

        do {
            _ = try await first.configure(id: "linux", resources: VMResources(cpu: 2, memoryMib: 2048, diskGib: 64))
            XCTFail("took a disk size it does not apply")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("disk"), error.localizedDescription)
        }
        XCTAssertEqual(try length(), 8 << 30)
        let configured = try await first.configure(id: "linux", resources: VMResources(cpu: 3, memoryMib: 2048, diskGib: 8))
        XCTAssertEqual(configured.resources.cpu, 3)

        // Settings written down with another size than the disk has.
        let config = directory.appendingPathComponent("config.json")
        let text = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(text.contains(#""disk_gib" : 8"#), text)
        try text.replacingOccurrences(of: #""disk_gib" : 8"#, with: #""disk_gib" : 64"#).write(to: config, atomically: true, encoding: .utf8)
        listed = try await backend().list()
        XCTAssertEqual(listed.map(\.resources), [VMResources(cpu: 3, memoryMib: 2048, diskGib: 8)])
    }

    func testAMacDesktopKeepsTheDiskSizeItWasMadeWith() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let backend = MacOSDesktopVMBackend(userHome: home, installer: MockMacOSInstaller(), identifiers: MockMacIdentifiers())
        backend.setLocations(home: home, workspace: home.appendingPathComponent("ws"))
        let made = try await backend.create(VMCreateSpec(id: "desktop", resources: .persistentDefault))
        var bigger = made.resources
        bigger.diskGib = 64
        do {
            _ = try await backend.configure(id: "desktop", resources: bigger)
            XCTFail("took a disk size it does not apply")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("disk"), error.localizedDescription)
        }
    }

    func testABrokenRestoreImageIsFetchedAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = folder.appendingPathComponent("macOS.ipsw")
        var next = "error page", downloads = 0
        func fetch() async throws -> String {
            try await RestoreImageCache.image(saved: saved, load: { url in
                let text = try String(contentsOf: url, encoding: .utf8)
                guard text.hasPrefix("image") else { throw VMError.unavailable("not a restore image") }
                return text
            }, download: { url in
                downloads += 1
                try Data(next.utf8).write(to: url)
            })
        }
        // A bad download is not kept.
        do {
            _ = try await fetch()
            XCTFail("took a bad download")
        } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        // One kept from before is replaced, and stays until its successor was read.
        try Data("half".utf8).write(to: saved)
        do {
            _ = try await fetch()
            XCTFail("took a bad download")
        } catch {}
        XCTAssertEqual(downloads, 2, "one download for each try")
        next = "image 2"
        let fetched = try await fetch()
        XCTAssertEqual(fetched, "image 2")
        XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), "image 2")
        let again = try await fetch()
        XCTAssertEqual(again, "image 2")
        XCTAssertEqual(downloads, 3, "a good one is used again")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["macOS.ipsw"])
    }

    func testAnErrorAnswerIsNotARestoreImage() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/macOS.ipsw"))
        for (status, fine) in [(200, true), (206, true), (403, false), (503, false)] {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            XCTAssertEqual(RestoreImageCache.refusal(response) == nil, fine, "\(status)")
        }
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

    func testMacOSDesktopSymbolsAndPolicyGates() {
        XCTAssertEqual(VMBackendKind.macOSDesktop.phase2Symbols.first, "VZMacOSVirtualMachine")
        for symbol in ["VZMacOSConfigurationRequirements", "VZMacHardwareModel", "VZMacMachineIdentifier", "VZMacAuxiliaryStorage", "VZMacOSBootLoader", "VZMacOSRestoreImage", "VZMacOSInstaller", "VZMacGraphicsDeviceConfiguration"] {
            XCTAssertTrue(VMBackendKind.macOSDesktop.phase2Symbols.contains(symbol), symbol)
        }
        XCTAssertEqual(MacOSVMPolicy.refusal(op: "exec", kind: "macos_desktop", tainted: false, shareCount: 0, guiAction: nil), MacOSVMPolicy.noShell)
        XCTAssertEqual(MacOSVMPolicy.refusal(op: "gui", kind: "macos_desktop", tainted: true, shareCount: 0, guiAction: "launch_browser"), MacOSVMPolicy.noBrowser)
        XCTAssertEqual(MacOSVMPolicy.refusal(op: "shares", kind: "macos_desktop", tainted: true, shareCount: 1, guiAction: nil), MacOSVMPolicy.taintedShare)
        XCTAssertEqual(MacOSVMPolicy.refusal(op: "spawn_ephemeral", kind: "linux", tainted: false, shareCount: 1, guiAction: nil), MacOSVMPolicy.ephemeralShare)
        XCTAssertNil(MacOSVMPolicy.refusal(op: "gui", kind: "macos_desktop", tainted: true, shareCount: 0, guiAction: "click"))
        XCTAssertNil(MacOSVMPolicy.refusal(op: "shares", kind: "macos_desktop", tainted: false, shareCount: 1, guiAction: nil))
    }

    func testMacOSConfigurationPlanNamesTheGuestDevices() throws {
        let directory = URL(fileURLWithPath: "/tmp/heron-macos-plan")
        let plan = try MacOSVMPlanner.plan(resources: .persistentDefault, directory: directory, shares: [], ephemeral: false)
        XCTAssertEqual(plan.bootLoader, "VZMacOSBootLoader")
        XCTAssertEqual(plan.platform, "VZMacPlatformConfiguration")
        XCTAssertEqual(plan.requirements, "VZMacOSConfigurationRequirements")
        XCTAssertEqual(plan.graphicsDevice, "VZMacGraphicsDeviceConfiguration")
        XCTAssertEqual(plan.keyboards, MacOSVMConfigurationPlan.keyboardsBoth)
        XCTAssertEqual(plan.pointingDevices, MacOSVMConfigurationPlan.pointingBoth)
        XCTAssertEqual(plan.displayWidth, 1280)
        XCTAssertEqual(plan.displayHeight, 800)
        XCTAssertEqual(plan.network, "nat")
        XCTAssertEqual(plan.shareCount, 0)
        XCTAssertEqual(plan.cpuCount, 4)
        XCTAssertEqual(plan.memoryMib, 4096)
        XCTAssertThrowsError(try MacOSVMPlanner.plan(resources: .ephemeralDefault, directory: directory, shares: [VMShareGrant(hostPath: "/tmp")], ephemeral: true))
        let bumped = try MacOSVMPlanner.plan(resources: VMResources(cpu: 2, memoryMib: 2048, diskGib: 32), directory: directory, shares: [], ephemeral: false, minimumCPU: 4, minimumMemoryBytes: 4 * 1024 * 1024 * 1024)
        XCTAssertEqual(bumped.cpuCount, 4)
        XCTAssertEqual(bumped.memoryMib, 4096)
        XCTAssertThrowsError(try MacOSVMPlanner.plan(resources: .persistentDefault, directory: directory, shares: [], ephemeral: false, minimumCPU: 9, minimumMemoryBytes: 1024 * 1024 * 1024))
    }

    func testHardwareModelBytesAndMachineIdentifierRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let hardware = Data("hw-model-v1".utf8)
        let identifier = Data("machine-a".utf8)
        try MacOSVMBundle.savePlatform(hardware: hardware, identifier: identifier, directory: root)
        let loaded = try MacOSVMBundle.loadPlatform(directory: root)
        XCTAssertEqual(loaded.hardware, hardware)
        XCTAssertEqual(loaded.identifier, identifier)
        let model = VZMacHardwareModel(dataRepresentation: Data("not-a-model".utf8))
        XCTAssertTrue(model == nil || model?.isSupported == false)
        let first = VZMacMachineIdentifier()
        let data = first.dataRepresentation
        XCTAssertEqual(VZMacMachineIdentifier(dataRepresentation: data)?.dataRepresentation, data)
        XCTAssertNotEqual(VZMacMachineIdentifier().dataRepresentation, data)
    }

    func testMacOSCloneLifecycleAndTaintedShares() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let workspace = root.appendingPathComponent("ws", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let identifiers = MockMacIdentifiers()
        let installer = MockMacOSInstaller()
        let backend = MacOSDesktopVMBackend(userHome: root, installer: installer, identifiers: identifiers)
        let log = PhaseLog()
        backend.onProgress = { log.phases.append($0.phase) }
        backend.setLocations(home: home, workspace: workspace)
        let created = try await backend.create(VMCreateSpec(id: "desktop", resources: .persistentDefault))
        XCTAssertEqual(created.power, .stopped)
        XCTAssertEqual(created.kind, .macOSDesktop)
        XCTAssertEqual(log.phases, ["download", "download", "install", "install"])
        let machine = try VMPathPolicy.macosMachineDirectory(home: home, id: "desktop")
        XCTAssertEqual(try Data(contentsOf: machine.appendingPathComponent("disk.img")), Data("macos-disk".utf8))
        XCTAssertEqual(try Data(contentsOf: machine.appendingPathComponent("aux.img")), Data("macos-aux".utf8))
        _ = try await backend.promoteGolden(id: "desktop")
        let golden = VMPathPolicy.macosGoldenDirectory(home: home)
        let clone = try backend.cloneEphemeral(taskId: "task_1", resources: .ephemeralDefault)
        XCTAssertTrue(clone.shares.isEmpty)
        XCTAssertTrue(clone.ephemeral)
        let directory = try VMPathPolicy.ephemeralDirectory(home: home, taskId: "task_1")
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("disk.img")), try Data(contentsOf: golden.appendingPathComponent("disk.img")))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("aux.img")), try Data(contentsOf: golden.appendingPathComponent("aux.img")))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("hardware.bin")), try Data(contentsOf: golden.appendingPathComponent("hardware.bin")))
        XCTAssertNotEqual(try Data(contentsOf: directory.appendingPathComponent("machine.bin")), try Data(contentsOf: golden.appendingPathComponent("machine.bin")))
        XCTAssertEqual(identifiers.minted.count, 1)
        try await backend.teardownEphemeral(taskId: "task_1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: golden.appendingPathComponent("disk.img").path))
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let linked = try VMPathPolicy.ephemeralDirectory(home: home, taskId: "linked")
        try FileManager.default.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)
        do {
            try await backend.teardownEphemeral(taskId: "linked")
            XCTFail("tore down a symlinked ephemeral path")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        let tainted = await backend.perform(VMHostRequest(id: "s", op: "shares", vmId: "desktop", kind: "macos_desktop", shares: [VMShareGrant(hostPath: workspace.path)], tainted: true))
        XCTAssertFalse(tainted.ok)
        XCTAssertTrue(tainted.error.contains("tainted"))
        let shell = await backend.perform(VMHostRequest(id: "e", op: "exec", vmId: "desktop", kind: "macos_desktop", command: "true"))
        XCTAssertFalse(shell.ok)
        XCTAssertTrue(shell.error.contains("no shell"))
        do {
            _ = try await backend.boot(id: "desktop")
            XCTFail("booted a VM whose hardware model is not real")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("hardware model"))
        }
        let stopped = try await backend.list()
        XCTAssertTrue(stopped.contains { $0.id == "desktop" && $0.power == .stopped })
    }

    func testMacOSGuestBridgeSerializesPixelsWithoutTheHost() throws {
        let display = MockGuestDisplay()
        let click = try MacOSGuestBridge.perform(GuiAction(action: "click", x: 12, y: 34), on: display)
        XCTAssertEqual(click.message, "click ok")
        XCTAssertEqual(display.clicks.first?.0, 12)
        XCTAssertEqual(display.clicks.first?.1, 34)
        _ = try MacOSGuestBridge.perform(GuiAction(action: "double_click", x: 1, y: 2), on: display)
        XCTAssertEqual(display.clicks.last?.2, 2)
        _ = try MacOSGuestBridge.perform(GuiAction(action: "scroll", dx: 0, dy: -3), on: display)
        XCTAssertEqual(display.scrolls.count, 1)
        XCTAssertEqual(display.scrolls.first?.0, 0)
        XCTAssertEqual(display.scrolls.first?.1, -3)
        _ = try MacOSGuestBridge.perform(GuiAction(action: "type_text", text: "hi"), on: display)
        XCTAssertEqual(display.typed, ["hi"])
        _ = try MacOSGuestBridge.perform(GuiAction(action: "key_press", key: "command-q"), on: display)
        XCTAssertEqual(display.keys, ["command-q"])
        let shot = try MacOSGuestBridge.perform(GuiAction(action: "screenshot"), on: display)
        XCTAssertEqual(shot.pngBase64, Data("png".utf8).base64EncodedString())
        XCTAssertEqual(try GuestPointer.viewPoint(x: 0, y: 0, width: 1280, height: 800).y, 799)
        XCTAssertThrowsError(try MacOSGuestBridge.perform(GuiAction(action: "click", x: 9000, y: 1), on: display))
        XCTAssertThrowsError(try MacOSGuestBridge.perform(GuiAction(action: "launch_browser", url: "https://example.com"), on: display))
        let stroke = try GuestKeyParser.parse("command-q")
        XCTAssertTrue(stroke.command)
        XCTAssertEqual(stroke.characters, "q")
        let line = try VMFrames.guiLine(id: "g", action: GuiAction(action: "click", x: 12, y: 34, dx: 1, dy: 2, text: "hi", key: "a"))
        let trimmed = line.dropLast()
        let object = try JSONSerialization.jsonObject(with: Data(trimmed)) as? [String: Any]
        XCTAssertEqual(object?["action"] as? String, "click")
        XCTAssertEqual(object?["x"] as? Int, 12)
        XCTAssertEqual(object?["y"] as? Int, 34)
        XCTAssertEqual(object?["op"] as? String, "gui")
    }

    func testMacOSSourcesStayOffTheHostDesktop() throws {
        let root = repoRoot()
        let assembler = try String(contentsOf: root.appendingPathComponent("macos/HeronMac/Sources/HeronCore/VM/MacOSVMAssembler.swift"), encoding: .utf8)
        let input = try String(contentsOf: root.appendingPathComponent("macos/HeronMac/Sources/HeronCore/VM/MacOSGuestInput.swift"), encoding: .utf8)
        for symbol in ["VZMacOSVirtualMachine", "VZMacOSConfigurationRequirements", "VZMacHardwareModel", "VZMacMachineIdentifier", "VZMacAuxiliaryStorage", "VZMacOSBootLoader", "VZMacOSRestoreImage", "VZMacOSInstaller", "VZMacGraphicsDeviceConfiguration", "VZUSBKeyboardConfiguration", "VZMacKeyboardConfiguration", "VZUSBScreenCoordinatePointingDeviceConfiguration", "VZMacTrackpadConfiguration", "clonefile"] {
            let haystack = symbol == "clonefile" ? try String(contentsOf: root.appendingPathComponent("macos/HeronMac/Sources/HeronCore/VM/EphemeralClone.swift"), encoding: .utf8) : assembler
            XCTAssertTrue(haystack.contains(symbol), symbol)
        }
        for banned in ["CGEvent.post", "CGDisplay", "CGWarpMouse", "kCGHIDEventTap", "osascript", "NSWorkspace.shared.open"] {
            XCTAssertFalse(input.contains(banned), banned)
            XCTAssertFalse(assembler.contains(banned), banned)
        }
        XCTAssertTrue(input.contains("VZVirtualMachineView"))
        XCTAssertTrue(input.contains("mouseDown"))
        XCTAssertFalse(assembler.contains("Process("))
    }

    func testLinuxGuestNetworkFailsClosed() {
        let closed = LinuxVMNetworkPlan.resolve(optIn: nil)
        XCTAssertEqual(closed, .closed)
        XCTAssertFalse(closed.attachesNat)
        XCTAssertEqual(closed.mode, "none")
        XCTAssertTrue(closed.blocksPrivateEgress)
        XCTAssertTrue(closed.blocksLoopbackEgress)
        XCTAssertTrue(closed.blocksLinkLocalEgress)
        XCTAssertEqual(LinuxVMNetworkPlan.resolve(optIn: "open"), .closed)
        let restricted = LinuxVMNetworkPlan.resolve(optIn: "restricted")
        XCTAssertTrue(restricted.attachesNat)
        XCTAssertTrue(restricted.blocksPrivateEgress)
        for dest in ["10.0.0.0/8", "192.168.0.0/16", "127.0.0.0/8", "169.254.0.0/16", "fc00::/7"] {
            XCTAssertTrue(GuestEgressFirewall.script.contains(dest), dest)
            XCTAssertTrue(GuestEgressFirewall.destinations.contains(dest), dest)
        }
        let rendered = CloudInit.render(script: "print('hi')").userData
        XCTAssertTrue(rendered.contains("egress-firewall.sh"))
        XCTAssertFalse(rendered.contains("VZNATNetworkDeviceAttachment"))
    }

    func testALinuxCloneThatCannotStartIsCleanedUp() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let backend = LinuxVMBackend(userHome: home)
        backend.setLocations(home: home, workspace: home.appendingPathComponent("ws"))
        let golden = VMPathPolicy.goldenDisk(home: home)
        try FileManager.default.createDirectory(at: golden.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a disk".utf8).write(to: golden)
        do {
            _ = try await backend.spawnEphemeral(taskId: "task1", resources: .ephemeralDefault)
            XCTFail("a disk without a system started")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: try VMPathPolicy.ephemeralDirectory(home: home, taskId: "task1").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: golden.path))
    }

    func testLinuxBackendIgnoresMacOSClones() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let backend = LinuxVMBackend(userHome: home)
        backend.setLocations(home: home, workspace: home.appendingPathComponent("ws"))
        let directory = try VMPathPolicy.ephemeralDirectory(home: home, taskId: "mac1")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let instance = VMInstance(id: "eph-mac1", kind: .macOSDesktop, power: .stopped, resources: .ephemeralDefault, ephemeral: true, taskId: "mac1")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        try encoder.encode(instance).write(to: directory.appendingPathComponent("config.json"))
        let listed = try await backend.list()
        XCTAssertFalse(listed.contains { $0.kind == .macOSDesktop })
    }

    func testTearDownLeavesTheOtherPlatformsTaskAlone() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let workspace = home.appendingPathComponent("ws")
        let linux = LinuxVMBackend(userHome: home)
        let mac = MacOSDesktopVMBackend(userHome: home, installer: MockMacOSInstaller(), identifiers: MockMacIdentifiers())
        linux.setLocations(home: home, workspace: workspace)
        mac.setLocations(home: home, workspace: workspace)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        func clone(_ task: String, _ kind: VMBackendKind) throws -> URL {
            let directory = try VMPathPolicy.ephemeralDirectory(home: home, taskId: task)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(VMInstance(id: "eph-\(task)", kind: kind, power: .stopped, resources: .ephemeralDefault, ephemeral: true, taskId: task))
                .write(to: directory.appendingPathComponent("config.json"))
            return directory
        }
        let macs = try clone("sample", .macOSDesktop), linuxs = try clone("other", .linux)
        for (backend, task, directory) in [(linux as any HeronVMBackend, "sample", macs), (mac, "other", linuxs)] {
            do {
                try await backend.teardownEphemeral(taskId: task)
                XCTFail("tore down a task it does not have")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("another kind of VM"), error.localizedDescription)
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("config.json").path))
        }
        try await linux.teardownEphemeral(taskId: "other")
        try await mac.teardownEphemeral(taskId: "sample")
        XCTAssertFalse(FileManager.default.fileExists(atPath: macs.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: linuxs.path))
    }

    func testAVMLeftRunningIsListedAsStopped() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let linux = try VMPathPolicy.machineDirectory(home: home, id: "linux")
        let mac = try VMPathPolicy.macosMachineDirectory(home: home, id: "desktop")
        for (directory, id, kind) in [(linux, "linux", VMBackendKind.linux), (mac, "desktop", VMBackendKind.macOSDesktop)] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let instance = VMInstance(id: id, kind: kind, power: .running, resources: .persistentDefault, message: "running")
            try encoder.encode(instance).write(to: directory.appendingPathComponent("config.json"))
        }
        let first = LinuxVMBackend(userHome: home)
        first.setLocations(home: home, workspace: home.appendingPathComponent("ws"))
        let linuxListed = try await first.list()
        XCTAssertEqual(linuxListed.map(\.power), [.stopped])
        do {
            _ = try await first.boot(id: "linux")
            XCTFail("booted without a disk")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("disk is missing"), error.localizedDescription)
        }
        let second = MacOSDesktopVMBackend(userHome: home, installer: MockMacOSInstaller(), identifiers: MockMacIdentifiers())
        second.setLocations(home: home, workspace: home.appendingPathComponent("ws"))
        let macListed = try await second.list()
        XCTAssertEqual(macListed.map(\.power), [.stopped])
    }

    func testAFailedMacOSInstallCanBeTriedAgain() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let workspace = home.appendingPathComponent("ws")
        let failing = MacOSDesktopVMBackend(userHome: home, installer: FailingInstaller(), identifiers: MockMacIdentifiers())
        failing.setLocations(home: home, workspace: workspace)
        let directory = try VMPathPolicy.macosMachineDirectory(home: home, id: "desktop")
        do {
            _ = try await failing.create(VMCreateSpec(id: "desktop", resources: .persistentDefault))
            XCTFail("created a VM without an install")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("the download stopped"), error.localizedDescription)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))

        // What an install that was cut off by a quit leaves.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("half".utf8).write(to: directory.appendingPathComponent("disk.img"))
        let working = MacOSDesktopVMBackend(userHome: home, installer: MockMacOSInstaller(), identifiers: MockMacIdentifiers())
        working.setLocations(home: home, workspace: workspace)
        let created = try await working.create(VMCreateSpec(id: "desktop", resources: .persistentDefault))
        XCTAssertEqual(created.power, .stopped)
        do {
            _ = try await working.create(VMCreateSpec(id: "desktop", resources: .persistentDefault))
            XCTFail("replaced a finished VM")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("already exists"), error.localizedDescription)
        }
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("disk.img")), Data("macos-disk".utf8))

        _ = try await working.promoteGolden(id: "desktop")
        do {
            _ = try await working.create(VMCreateSpec(id: "golden", resources: .persistentDefault))
            XCTFail("installed over the golden image")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: VMPathPolicy.macosGoldenDirectory(home: home).appendingPathComponent("disk.img").path))
    }

    func testEveryTypedCharacterHasItsOwnKey() throws {
        let cases: [(Character, UInt16, Bool)] = [("h", 4, false), ("H", 4, true), (" ", 49, false), (".", 47, false), ("@", 19, true),
                                                  ("-", 27, false), ("_", 27, true), ("5", 23, false), ("%", 23, true), ("\n", 36, false)]
        for (character, code, shift) in cases {
            let stroke = try GuestKeyParser.character(character)
            XCTAssertEqual(stroke.keyCode, code, "\(character)")
            XCTAssertEqual(stroke.shift, shift, "\(character)")
        }
        for value in UInt8(32)...UInt8(126) {
            XCTAssertNoThrow(try GuestKeyParser.character(Character(UnicodeScalar(value))))
        }
        XCTAssertThrowsError(try GuestKeyParser.character("é"))
        XCTAssertThrowsError(try GuestKeyParser.character("送"))
    }

    func testRealMacOSBootIsLocalOnly() async throws {
        guard ProcessInfo.processInfo.environment["HERON_VM_BOOT"] == "1" else {
            throw XCTSkip("Set HERON_VM_BOOT=1 on an Apple silicon Mac to boot a real macOS desktop VM")
        }
        let backend = VMHost.shared.macosDesktop
        _ = try await backend.boot(id: "desktop")
        let running = try await backend.list()
        XCTAssertTrue(running.contains { $0.id == "desktop" && $0.power == .running })
    }

    private func repoRoot() -> URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return root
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

    private actor Core {
        var got: [VMHostResult] = []
        var refusals: Int
        init(refusals: Int) { self.refusals = refusals }
        func take(_ result: VMHostResult) throws {
            if refusals > 0 { refusals -= 1; throw VMError.unavailable("no") }
            got.append(result)
        }
    }

    func testAResultIsSentAgainAndTheWorkIsNotDoneAgain() async {
        let result = VMHostResult(id: "a", ok: true, stdout: "done")
        for (refusals, ok) in [(0, true), (2, true), (3, false)] {
            let core = Core(refusals: refusals)
            let told = await VMHost.deliver(result, pause: .zero) { try await core.take($0) }
            XCTAssertTrue(told)
            let got = await core.got
            XCTAssertEqual(got.map(\.id), ["a"])
            XCTAssertEqual(got.first?.ok, ok, "after \(refusals) refusals")
        }
        let gone = Core(refusals: 9)
        let told = await VMHost.deliver(result, pause: .zero) { try await gone.take($0) }
        XCTAssertFalse(told)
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
