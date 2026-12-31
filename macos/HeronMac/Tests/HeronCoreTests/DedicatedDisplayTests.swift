import CoreGraphics
import XCTest
@testable import HeronCore

final class DedicatedDisplayTests: XCTestCase {
    /// A second screen to the right of a 1440-wide primary one.
    let second = DisplayPolicy(bounds: CGRect(x: 1440, y: 0, width: 1920, height: 1080))

    func makeBridge(_ desktop: FakeDesktop, presenter: FakePresenter, overlay: DriverOverlay, allowed: Set<String> = [Fixture.notes]) -> (DriverBridge, PermitBook) {
        var limits = DriverBridge.Limits()
        limits.settle = .zero
        let book = PermitBook()
        return (DriverBridge(desktop: desktop, book: book, presenter: presenter, overlay: overlay, policy: { AppPolicy(allowed: allowed) }, limits: limits), book)
    }

    func test_containmentNeedsNinetyPercent() {
        XCTAssertTrue(second.contains(window: CGRect(x: 1500, y: 100, width: 800, height: 600)))
        XCTAssertFalse(second.contains(window: CGRect(x: 100, y: 100, width: 800, height: 600)), "on the owner's screen")
        XCTAssertFalse(second.contains(window: CGRect(x: 1340, y: 100, width: 800, height: 600)), "straddling: 87.5% on")
        let placed = second.placement(for: CGRect(x: 100, y: 100, width: 3000, height: 600))
        XCTAssertTrue(second.contains(window: placed))
        XCTAssertLessThanOrEqual(placed.width, 1920)
        XCTAssertGreaterThanOrEqual(placed.minY, 28, "below the menu bar")
    }

    func test_onlyPermittedWindowsMove() async {
        // Notes (permitted) and Reminders (running, not permitted) both sit on the owner's screen.
        var reminders = ElementTree(app: "Reminders", bundleID: "com.apple.reminders", window: "Groceries",
                                    windowFrame: CGRect(x: 0, y: 0, width: 800, height: 600), elements: [])
        reminders.windowCount = 1
        let desktop = FakeDesktop(trees: [Fixture.notes: Fixture.notesTree(), "com.apple.reminders": reminders],
                                  apps: [Fixture.notes: AppInfo(name: "Notes"), "com.apple.reminders": AppInfo(name: "Reminders")], front: Fixture.notes)
        let presenter = FakePresenter()
        let overlay = DedicatedDisplayOverlay(desktop: desktop, policy: second)
        let (bridge, book) = makeBridge(desktop, presenter: presenter, overlay: overlay)
        _ = await bridge.handle(DriverRequest(id: "s", permit: nil, action: .start(goal: "g", apps: [Fixture.notes, "com.apple.reminders"], allowTyping: true, maxSteps: 60, minutes: 20, tainted: false)))
        let id = book.current!.permit.id
        let refused = await bridge.handle(DriverRequest(id: "r", permit: id, action: .observe(app: "com.apple.reminders")))
        XCTAssertEqual(refused.error, .appNotInPermit, "Reminders isn't on the allow list, so it's not in the permit")
        let o = await bridge.handle(DriverRequest(id: "o", permit: id, action: .openApp(Fixture.notes)))
        XCTAssertTrue(o.ok)
        let moves = desktop.calls.compactMap { call -> String? in if case let .moveWindow(b, _) = call { return b }; return nil }
        XCTAssertEqual(moves, [Fixture.notes], "only the permitted window moved")
        XCTAssertTrue(second.contains(window: o.observation!.windowFrame), "the observation is of the moved window")
        XCTAssertFalse(desktop.calls.contains(.open(Fixture.notes, activate: true)), "moving never raises the window")
    }

    func test_actionOutsideDisplayRefused() async {
        let desktop = FakeDesktop(Fixture.notesTree())
        let presenter = FakePresenter()
        presenter.pauseAnswer = .resume
        let overlay = DedicatedDisplayOverlay(desktop: desktop, policy: second)
        let (bridge, book) = makeBridge(desktop, presenter: presenter, overlay: overlay)
        _ = await bridge.handle(DriverRequest(id: "s", permit: nil, action: .start(goal: "g", apps: [Fixture.notes], allowTyping: true, maxSteps: 60, minutes: 20, tainted: false)))
        let id = book.current!.permit.id
        _ = await bridge.handle(DriverRequest(id: "o", permit: id, action: .observe(app: Fixture.notes)))
        // The owner drags the window back onto their own screen.
        _ = desktop.moveWindow(bundleID: Fixture.notes, to: CGRect(x: 0, y: 0, width: 1200, height: 800))
        let before = desktop.calls.count
        let a = await bridge.handle(DriverRequest(id: "a", permit: id, action: .act(DriverAct(kind: .click, element: 5))))
        XCTAssertEqual(a.error, .windowOutsideDisplay)
        XCTAssertEqual(presenter.pauses, [.windowLeftDisplay], "D3: the run pauses")
        XCTAssertFalse(desktop.calls[before...].contains { if case .perform = $0 { return true }; return false }, "nothing was pressed")
        XCTAssertTrue(second.contains(window: desktop.trees[Fixture.notes]!.windowFrame), "Resume moved it back")
    }

    func test_windowLeftDisplayStopEndsPermit() async {
        let desktop = FakeDesktop(Fixture.notesTree())
        let presenter = FakePresenter()
        presenter.pauseAnswer = .stop
        let overlay = DedicatedDisplayOverlay(desktop: desktop, policy: second)
        let (bridge, book) = makeBridge(desktop, presenter: presenter, overlay: overlay)
        _ = await bridge.handle(DriverRequest(id: "s", permit: nil, action: .start(goal: "g", apps: [Fixture.notes], allowTyping: true, maxSteps: 60, minutes: 20, tainted: false)))
        let id = book.current!.permit.id
        _ = await bridge.handle(DriverRequest(id: "o", permit: id, action: .observe(app: Fixture.notes)))
        _ = desktop.moveWindow(bundleID: Fixture.notes, to: CGRect(x: 0, y: 0, width: 1200, height: 800))
        let a = await bridge.handle(DriverRequest(id: "a", permit: id, action: .act(DriverAct(kind: .click, element: 5))))
        XCTAssertEqual(a.error, .ownerStopped)
        XCTAssertNil(book.current)
    }

    func test_actionInsideDisplayRuns() async {
        let desktop = FakeDesktop(Fixture.notesTree())
        let presenter = FakePresenter()
        let overlay = DedicatedDisplayOverlay(desktop: desktop, policy: second)
        let (bridge, book) = makeBridge(desktop, presenter: presenter, overlay: overlay)
        _ = await bridge.handle(DriverRequest(id: "s", permit: nil, action: .start(goal: "g", apps: [Fixture.notes], allowTyping: true, maxSteps: 60, minutes: 20, tainted: false)))
        let id = book.current!.permit.id
        _ = await bridge.handle(DriverRequest(id: "o", permit: id, action: .openApp(Fixture.notes)))
        let a = await bridge.handle(DriverRequest(id: "a", permit: id, action: .act(DriverAct(kind: .click, element: 5))))
        XCTAssertTrue(a.ok, "\(String(describing: a.error))")
        XCTAssertTrue(presenter.pauses.isEmpty)
    }

    func test_displayChoiceDefaultsToWholeDesktop() {
        let defaults = UserDefaults(suiteName: "display-\(UUID().uuidString)")!
        XCTAssertNil(DisplayChoice.chosen(defaults))
        defaults.set(NSNumber(value: UInt32(69_733_382)), forKey: DisplayChoice.key)
        XCTAssertEqual(DisplayChoice.chosen(defaults), 69_733_382)
    }

    func test_virtualDisplayIsOptional() {
        XCTAssertFalse(VirtualDisplaySupport.available(lookup: { _ in nil }), "missing private class: real screens only")
        XCTAssertTrue(VirtualDisplaySupport.available(lookup: { _ in NSObject.self }))
    }

    func test_compositeRunsEveryOverlay() async {
        let view = RecordingGhostView()
        let desktop = FakeDesktop(Fixture.notesTree())
        let composite = CompositeOverlay([GhostCursorOverlay(view: view, primaryHeight: { 1000 }), DedicatedDisplayOverlay(desktop: desktop, policy: second)])
        XCTAssertTrue(composite.place(bundleID: Fixture.notes, windowFrame: CGRect(x: 0, y: 0, width: 100, height: 100)))
        XCTAssertEqual(composite.refusal(forWindow: CGRect(x: 0, y: 0, width: 100, height: 100), bundleID: Fixture.notes), .windowOutsideDisplay)
        await composite.willAct(on: CGRect(x: 1500, y: 10, width: 10, height: 10), bundleID: Fixture.notes)
        XCTAssertEqual(view.glides.count, 1)
    }

    func test_observationNeverMovesWindow() async {
        let desktop = FakeDesktop(Fixture.notesTree())
        let presenter = FakePresenter()
        presenter.pauseAnswer = .resume
        let overlay = DedicatedDisplayOverlay(desktop: desktop, policy: second)
        let (bridge, book) = makeBridge(desktop, presenter: presenter, overlay: overlay)
        _ = await bridge.handle(DriverRequest(id: "s", permit: nil, action: .start(goal: "g", apps: [Fixture.notes], allowTyping: true, maxSteps: 60, minutes: 20, tainted: false)))
        let id = book.current!.permit.id
        let before = desktop.trees[Fixture.notes]!.windowFrame
        let o = await bridge.handle(DriverRequest(id: "o", permit: id, action: .observe(app: Fixture.notes)))
        XCTAssertTrue(o.ok)
        XCTAssertEqual(o.observation?.windowFrame, before)
        XCTAssertEqual(desktop.trees[Fixture.notes]?.windowFrame, before, "reading a window leaves it where the owner has it")
        // Acting on it there asks the owner, and only their answer moves it.
        let a = await bridge.handle(DriverRequest(id: "a", permit: id, action: .act(DriverAct(kind: .click, element: 5))))
        XCTAssertEqual(a.error, .windowOutsideDisplay)
        XCTAssertEqual(presenter.pauses, [.windowLeftDisplay])
        XCTAssertTrue(second.contains(window: desktop.trees[Fixture.notes]!.windowFrame))
    }

    func test_openingAnAppPutsItsWindowOnTheDisplay() async {
        let desktop = FakeDesktop(Fixture.notesTree())
        let overlay = DedicatedDisplayOverlay(desktop: desktop, policy: second)
        let presenter = FakePresenter()
        let (bridge, book) = makeBridge(desktop, presenter: presenter, overlay: overlay)
        _ = await bridge.handle(DriverRequest(id: "s", permit: nil, action: .start(goal: "g", apps: [Fixture.notes], allowTyping: true, maxSteps: 60, minutes: 20, tainted: false)))
        let id = book.current!.permit.id
        // Also when Heron looked at the window before.
        _ = await bridge.handle(DriverRequest(id: "o", permit: id, action: .observe(app: Fixture.notes)))
        _ = desktop.moveWindow(bundleID: Fixture.notes, to: CGRect(x: 0, y: 0, width: 1200, height: 800))
        let opened = await bridge.handle(DriverRequest(id: "p", permit: id, action: .openApp(Fixture.notes)))
        XCTAssertTrue(second.contains(window: opened.observation!.windowFrame))
    }
}
