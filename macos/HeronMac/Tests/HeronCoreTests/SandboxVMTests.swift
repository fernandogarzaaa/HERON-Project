import CoreGraphics
import XCTest
@testable import HeronCore

final class SandboxVMTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("heron-vm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func library() -> VMLibrary { VMLibrary(root: root.appendingPathComponent("vm", isDirectory: true)) }

    func test_newVMDefaultsAreClosed() {
        let spec = VMSpec(name: "Scratch")
        XCTAssertNil(spec.sharedFolder, "no folder is shared")
        XCTAssertTrue(spec.sharedReadOnly, "a share is read-only unless the owner changes it")
        XCTAssertFalse(spec.clipboard, "no clipboard sharing")
        XCTAssertFalse(spec.network, "no network")
        XCTAssertFalse(SandboxVM.enabled(UserDefaults(suiteName: "vm-\(UUID().uuidString)")!), "the sandbox Mac is off by default")
    }

    func test_createLaysOutFilesUnderHeronHome() throws {
        let lib = library()
        let p = try lib.create(VMSpec(name: "Scratch", diskGB: 1), appleSilicon: true)
        XCTAssertEqual(p.folder.lastPathComponent, "Scratch")
        XCTAssertEqual(p.folder.deletingLastPathComponent().lastPathComponent, "vm")
        XCTAssertTrue(FileManager.default.fileExists(atPath: p.spec.path))
        let size = try FileManager.default.attributesOfItem(atPath: p.disk.path)[.size] as? NSNumber
        XCTAssertEqual(size?.uint64Value, 1_073_741_824, "a sparse 1 GB disk")
        XCTAssertEqual(lib.list().map(\.name), ["Scratch"])
        XCTAssertEqual(SandboxVM.heronHome(environment: ["HERON_HOME": "/tmp/h"]).path, "/tmp/h")
    }

    func test_thirdVMRefused() throws {
        let lib = library()
        try lib.create(VMSpec(name: "One", diskGB: 1), appleSilicon: true)
        try lib.create(VMSpec(name: "Two", diskGB: 1), appleSilicon: true)
        XCTAssertThrowsError(try lib.create(VMSpec(name: "Three", diskGB: 1), appleSilicon: true)) { error in
            XCTAssertEqual(error as? VMError, .limitReached)
        }
        XCTAssertEqual(SandboxVM.maxMachines, 2, "Apple's licence: two additional macOS VMs per Mac")
    }

    func test_intelHostRefusedWithMessage() {
        XCTAssertEqual(VMHost.refusal(appleSilicon: false), "The sandbox Mac needs a Mac with Apple silicon.")
        XCTAssertNil(VMHost.refusal(appleSilicon: true))
        XCTAssertThrowsError(try library().create(VMSpec(name: "X", diskGB: 1), appleSilicon: false)) { error in
            XCTAssertEqual(error as? VMError, .intel)
        }
    }

    func test_badNamesRefused() {
        for name in ["", " lead", "../escape", "a/b", ".hidden", String(repeating: "x", count: 41)] {
            XCTAssertFalse(VMLibrary.validName(name), name)
        }
        XCTAssertTrue(VMLibrary.validName("Shopping sandbox-1"))
    }

    func test_lifecycleMoves() {
        XCTAssertTrue(VMState.stopped.canMove(to: .starting))
        XCTAssertTrue(VMState.running.canMove(to: .stopping))
        XCTAssertFalse(VMState.notInstalled.canMove(to: .running), "install first")
        XCTAssertFalse(VMState.running.canMove(to: .installing))
    }

    func test_deleteRefusedWhileRunning() throws {
        let lib = library()
        try lib.create(VMSpec(name: "Scratch", diskGB: 1), appleSilicon: true)
        XCTAssertThrowsError(try lib.delete("Scratch", state: .running)) { XCTAssertEqual($0 as? VMError, .running) }
        try lib.delete("Scratch", state: .stopped)
        XCTAssertTrue(lib.list().isEmpty)
        XCTAssertThrowsError(try lib.delete("Scratch", state: .stopped)) { XCTAssertEqual($0 as? VMError, .notFound) }
    }

    func test_saveAndResetToClean() throws {
        let lib = library()
        let p = try lib.create(VMSpec(name: "Scratch", diskGB: 1), appleSilicon: true)
        let marker = Data("clean".utf8)
        let handle = try FileHandle(forWritingTo: p.disk)
        try handle.write(contentsOf: marker)
        try handle.close()
        do {
            try lib.saveClean("Scratch", state: .stopped)
        } catch VMError.cloneUnsupported {
            throw XCTSkip("this volume can't clone files")
        }
        XCTAssertTrue(lib.hasCleanState("Scratch"))
        // The guest writes after the clean state.
        let dirty = try FileHandle(forWritingTo: p.disk)
        try dirty.write(contentsOf: Data("dirty".utf8))
        try dirty.close()
        XCTAssertThrowsError(try lib.resetToClean("Scratch", state: .running)) { XCTAssertEqual($0 as? VMError, .running) }
        try lib.resetToClean("Scratch", state: .stopped)
        let read = try FileHandle(forReadingFrom: p.disk)
        XCTAssertEqual(try read.read(upToCount: 5), marker)
        try read.close()
    }

    func test_resetWithoutCleanStateRefused() throws {
        let lib = library()
        try lib.create(VMSpec(name: "Scratch", diskGB: 1), appleSilicon: true)
        XCTAssertThrowsError(try lib.resetToClean("Scratch", state: .stopped)) { XCTAssertEqual($0 as? VMError, .noCleanState) }
    }

    func test_sharingHomeOrHeronRefused() throws {
        let home = root.appendingPathComponent("home", isDirectory: true)
        let heron = home.appendingPathComponent(".heron", isDirectory: true)
        let docs = home.appendingPathComponent("Documents/Trip", isDirectory: true)
        let library = home.appendingPathComponent("Library/Mail", isDirectory: true)
        for dir in [heron, docs, library] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        func check(_ url: URL) -> VMError? { SharePolicy.check(url, home: home, heronHome: heron) }
        XCTAssertNotNil(check(home), "the whole home folder")
        XCTAssertNotNil(check(root), "a folder that contains the home folder")
        XCTAssertNotNil(check(URL(fileURLWithPath: "/")))
        XCTAssertNotNil(check(library), "Library")
        XCTAssertNotNil(check(heron), "Heron's own files")
        XCTAssertNotNil(check(home.appendingPathComponent("missing")), "it must exist")
        XCTAssertNil(check(docs), "one ordinary folder is fine")
    }

    func test_updateRefusedWhileRunning() throws {
        let lib = library()
        try lib.create(VMSpec(name: "Scratch", diskGB: 1), appleSilicon: true)
        var spec = VMSpec(name: "Scratch", diskGB: 1)
        spec.network = true
        XCTAssertThrowsError(try lib.update(spec, state: .running)) { XCTAssertEqual($0 as? VMError, .running) }
        try lib.update(spec, state: .stopped)
        XCTAssertEqual(lib.list().first?.network, true)
    }

    // MARK: Driving the guest

    func test_remoteDesktopRunsEveryCheckOnTheHost() async {
        // The guest helper's desktop, reached only through the line protocol.
        let guest = FakeDesktop(Fixture.notesTree())
        let server = RemoteDesktopServer(desktop: guest)
        let remote = RemoteDesktop(exchange: { server.handle($0) })
        let presenter = FakePresenter()
        presenter.stepAnswer = .skip
        var limits = DriverBridge.Limits()
        limits.settle = .zero
        let book = PermitBook()
        let bridge = DriverBridge(desktop: remote, book: book, presenter: presenter, policy: { AppPolicy(allowed: [Fixture.notes]) }, limits: limits)
        _ = await bridge.handle(DriverRequest(id: "s", permit: nil, action: .start(goal: "g", apps: [Fixture.notes], allowTyping: true, maxSteps: 60, minutes: 20, tainted: false)))
        let id = book.current!.permit.id
        let o = await bridge.handle(DriverRequest(id: "o", permit: id, action: .observe(app: Fixture.notes)))
        XCTAssertEqual(o.observation?.element(5)?.label, "Show Completed")
        XCTAssertEqual(o.observation?.element(2)?.value, "", "the secure value is dropped on the host too")
        let delete = await bridge.handle(DriverRequest(id: "d", permit: id, action: .act(DriverAct(kind: .click, element: 4))))
        XCTAssertEqual(delete.error, .declined, "the step card is the host's")
        XCTAssertFalse(guest.calls.contains(.perform(.press, 4, Fixture.notes)))
        let secure = await bridge.handle(DriverRequest(id: "t", permit: id, action: .act(DriverAct(kind: .type, element: 2, text: "x"))))
        XCTAssertEqual(secure.error, .secureField)
        let plain = await bridge.handle(DriverRequest(id: "p", permit: id, action: .act(DriverAct(kind: .click, element: 5))))
        XCTAssertTrue(plain.ok)
        XCTAssertEqual(guest.calls, [.perform(.press, 5, Fixture.notes)], "the guest only executed the one allowed press")
    }

    func test_guestHelperRechecksChords() {
        let guest = FakeDesktop(Fixture.notesTree())
        let server = RemoteDesktopServer(desktop: guest)
        let line = try! JSONSerialization.data(withJSONObject: ["call": "post_key", "keys": "cmd+space", "bundle_id": Fixture.notes])
        let reply = (try? JSONSerialization.jsonObject(with: server.handle(line))) as? [String: Any]
        XCTAssertEqual(reply?["ok"] as? Bool, false)
        XCTAssertFalse(guest.postedInput)
    }

    func test_goneGuestFailsClosed() {
        let remote = RemoteDesktop(exchange: { _ in nil })
        XCTAssertNil(remote.observe(bundleID: Fixture.notes))
        XCTAssertFalse(remote.perform(.press, element: 1, bundleID: Fixture.notes))
        XCTAssertTrue(remote.secureInputOn(), "no answer means don't type")
        XCTAssertEqual(remote.secondsSinceUserInput(), 0, "no answer means pause")
    }

    func test_switchingTargetEndsPermitAndVMWithoutGuestDoesNothing() {
        let host = FakeDesktop(Fixture.notesTree())
        let guests = GuestDesktops()
        let target = Box(DesktopTarget.host)
        let desktop = SwitchableDesktop(targetSource: { target.value }, resolve: { t in
            switch t {
            case .host: return host
            case .sandbox(let name): return guests.desktop(name)
            }
        })
        let switched = Box<[DesktopTarget]>([])
        desktop.onSwitch = { switched.value.append($0) }
        XCTAssertNotNil(desktop.observe(bundleID: Fixture.notes))
        target.value = .sandbox("Scratch")
        XCTAssertNil(desktop.observe(bundleID: Fixture.notes), "a sandbox with no guest helper reads nothing")
        XCTAssertFalse(desktop.perform(.press, element: 5, bundleID: Fixture.notes))
        XCTAssertTrue(desktop.secureInputOn())
        XCTAssertEqual(switched.value, [.sandbox("Scratch")], "the switch ends the permit")
        XCTAssertTrue(host.calls.isEmpty, "a permit for the VM never acts on the host")
        XCTAssertEqual(DesktopTarget(stored: "vm:Scratch"), .sandbox("Scratch"))
        XCTAssertEqual(DesktopTarget(stored: nil), .host)
    }

    func test_hostOverlaysOffWhileDrivingTheVM() async {
        let view = RecordingGhostView()
        let active = Box(false)
        let gated = GatedOverlay(GhostCursorOverlay(view: view, primaryHeight: { 1000 }), active: { active.value })
        await gated.willAct(on: CGRect(x: 0, y: 0, width: 10, height: 10), bundleID: Fixture.notes)
        XCTAssertTrue(view.glides.isEmpty)
        active.value = true
        await gated.willAct(on: CGRect(x: 0, y: 0, width: 10, height: 10), bundleID: Fixture.notes)
        XCTAssertEqual(view.glides.count, 1)
    }
}
