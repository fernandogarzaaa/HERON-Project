import AppKit
import CoreGraphics
import XCTest
@testable import HeronCore

/// Records glides, and the desktop calls made by then, so a test can prove the ghost arrives first.
final class RecordingGhostView: GhostCursorView, @unchecked Sendable {
    var glides: [(CGPoint, Double)] = []
    var callsAtGlide: [Int] = []
    weak var desktop: FakeDesktop?

    func glide(to point: CGPoint, seconds: Double) async {
        glides.append((point, seconds))
        callsAtGlide.append(desktop?.calls.count ?? -1)
    }

    func hide() {}
}

final class GhostCursorTests: XCTestCase {
    @MainActor
    func test_ghostPanelCannotTakeClicksFocusOrCaptures() async {
        _ = NSApplication.shared
        // Built as the app builds it (GhostCursorPanel.make).
        let panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 38, height: 38), styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        OverlayPanelSpec.ghost.apply(to: panel)
        XCTAssertTrue(panel.ignoresMouseEvents, "it can't take a click")
        XCTAssertFalse(panel.canBecomeKey, "it can't take keyboard focus")
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertEqual(panel.sharingType, .none, "left out of screen captures")
        XCTAssertTrue(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]))
        XCTAssertEqual(panel.level, .screenSaver)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(OverlayPanelSpec.border, OverlayPanelSpec.ghost, "the display border is drawn the same way")
    }

    func test_ghostPathConvertsAXToCocoa() {
        // A 1080-point-tall primary display: AX y=100 (from the top) is AppKit y=980 (from the bottom).
        let p = GhostCursor.target(forAXFrame: CGRect(x: 100, y: 80, width: 40, height: 40), primaryHeight: 1080)
        XCTAssertEqual(p, CGPoint(x: 120, y: 980))
    }

    func test_glideTimeFollowsDistanceWithinBounds() async {
        let view = RecordingGhostView()
        let overlay = GhostCursorOverlay(view: view, primaryHeight: { 1000 })
        // Element frames whose centres are at x = 5, 15, 5005 and 4465.
        for x: CGFloat in [0, 10, 5_000, 4_460] {
            await overlay.willAct(on: CGRect(x: x, y: 0, width: 10, height: 10), bundleID: Fixture.notes)
        }
        let seconds = view.glides.map { $0.1 }
        XCTAssertEqual(seconds.count, 4)
        XCTAssertEqual(seconds[0], GhostCursor.minGlide, "the first glide has nowhere to come from")
        XCTAssertEqual(seconds[1], GhostCursor.minGlide, "a short hop still takes the shortest glide")
        XCTAssertEqual(seconds[2], GhostCursor.maxGlide, "a long jump is capped")
        XCTAssertEqual(seconds[3], 540 / GhostCursor.pointsPerSecond, accuracy: 1e-9, "in between, time follows distance")
        XCTAssertEqual(view.glides.map { $0.0.x }, [5, 15, 5_005, 4_465], "each glide ends on the element's centre")
    }

    func test_ghostCursorIsOnUnlessTurnedOff() {
        let defaults = UserDefaults(suiteName: "ghost-\(UUID().uuidString)")!
        XCTAssertTrue(GhostCursor.enabled(defaults))
        defaults.set(false, forKey: GhostCursor.enabledKey)
        XCTAssertFalse(GhostCursor.enabled(defaults))
    }

    func test_driverWaitsForGhostBeforeActing() async {
        let desktop = FakeDesktop(Fixture.notesTree())
        let presenter = FakePresenter()
        let book = PermitBook()
        var limits = DriverBridge.Limits()
        limits.settle = .zero
        let view = RecordingGhostView()
        view.desktop = desktop
        let overlay = GhostCursorOverlay(view: view, primaryHeight: { 1000 })
        let bridge = DriverBridge(desktop: desktop, book: book, presenter: presenter, overlay: overlay,
                                  policy: { AppPolicy(allowed: [Fixture.notes]) }, limits: limits)
        _ = await bridge.handle(DriverRequest(id: "s", permit: nil, action: .start(goal: "g", apps: [Fixture.notes], allowTyping: true, maxSteps: 60, minutes: 20, tainted: false)))
        let id = book.current!.permit.id
        _ = await bridge.handle(DriverRequest(id: "o", permit: id, action: .observe(app: Fixture.notes)))
        let a = await bridge.handle(DriverRequest(id: "a", permit: id, action: .act(DriverAct(kind: .click, element: 5))))
        XCTAssertTrue(a.ok)
        XCTAssertEqual(view.glides.count, 1)
        XCTAssertEqual(view.callsAtGlide, [0], "the ghost glides before the press")
        XCTAssertEqual(desktop.calls, [.perform(.press, 5, Fixture.notes)])
        XCTAssertFalse(desktop.postedInput, "the owner's pointer never moved")
        let element = Fixture.notesTree().element(5)!
        XCTAssertEqual(view.glides[0].0, CGPoint(x: element.frame.midX, y: 1000 - element.frame.midY))
    }

    func test_refusedActionDrawsNoGhost() async {
        let desktop = FakeDesktop(Fixture.notesTree())
        let presenter = FakePresenter()
        presenter.stepAnswer = .skip
        let book = PermitBook()
        var limits = DriverBridge.Limits()
        limits.settle = .zero
        let view = RecordingGhostView()
        let overlay = GhostCursorOverlay(view: view, primaryHeight: { 1000 })
        let bridge = DriverBridge(desktop: desktop, book: book, presenter: presenter, overlay: overlay,
                                  policy: { AppPolicy(allowed: [Fixture.notes]) }, limits: limits)
        _ = await bridge.handle(DriverRequest(id: "s", permit: nil, action: .start(goal: "g", apps: [Fixture.notes], allowTyping: true, maxSteps: 60, minutes: 20, tainted: false)))
        let id = book.current!.permit.id
        _ = await bridge.handle(DriverRequest(id: "o", permit: id, action: .observe(app: Fixture.notes)))
        let a = await bridge.handle(DriverRequest(id: "a", permit: id, action: .act(DriverAct(kind: .click, element: 4))))
        XCTAssertEqual(a.error, .declined)
        XCTAssertTrue(view.glides.isEmpty, "a skipped Delete never shows a target")
    }
}
