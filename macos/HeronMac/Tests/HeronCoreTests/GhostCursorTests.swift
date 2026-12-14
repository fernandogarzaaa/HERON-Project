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
    func test_ghostPanelSpecIsClickThrough() {
        let spec = OverlayPanelSpec.ghost
        XCTAssertTrue(spec.ignoresMouseEvents, "it can't take a click")
        XCTAssertFalse(spec.canBecomeKey, "it can't take keyboard focus")
        XCTAssertFalse(spec.canBecomeMain)
        XCTAssertTrue(spec.nonactivating)
        XCTAssertTrue(spec.borderless)
        XCTAssertTrue(spec.excludedFromCapture)
        XCTAssertTrue(spec.joinsAllSpaces && spec.fullScreenAuxiliary && spec.ignoresCycle)
        XCTAssertEqual(OverlayPanelSpec.border, spec, "the display border is drawn the same way")
    }

    func test_ghostPathConvertsAXToCocoa() {
        // A 1080-point-tall primary display: AX y=100 (from the top) is AppKit y=980 (from the bottom).
        let p = GhostCursor.target(forAXFrame: CGRect(x: 100, y: 80, width: 40, height: 40), primaryHeight: 1080)
        XCTAssertEqual(p, CGPoint(x: 120, y: 980))
    }

    func test_ghostGlideIsEasedAndBounded() {
        let a = CGPoint(x: 0, y: 0)
        XCTAssertEqual(GhostCursor.duration(from: a, to: CGPoint(x: 1, y: 0)), GhostCursor.minGlide)
        XCTAssertEqual(GhostCursor.duration(from: a, to: CGPoint(x: 10_000, y: 0)), GhostCursor.maxGlide)
        let path = GhostCursor.path(from: a, to: CGPoint(x: 900, y: 0))
        XCTAssertEqual(path.last, CGPoint(x: 900, y: 0), "it ends on the target")
        XCTAssertEqual(GhostCursor.ease(0), 0)
        XCTAssertEqual(GhostCursor.ease(1), 1)
        XCTAssertLessThan(GhostCursor.ease(0.1), 0.1, "slow start")
        XCTAssertGreaterThan(GhostCursor.ease(0.9), 0.9, "slow finish")
        XCTAssertEqual(path.map(\.x), path.map(\.x).sorted(), "it never doubles back")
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
