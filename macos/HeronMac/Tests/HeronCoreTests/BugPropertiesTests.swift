import CoreGraphics
import XCTest
@testable import HeronCore

/// SplitMix64 with a fixed seed: no dependency, and a failing case prints its seed.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func chance(_ oneIn: Int) -> Bool { below(oneIn) == 0 }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

/// Properties for the 0.4.2 co-pilot driver and wire fixes (audit A3, #214, #218, B3, B5, B8).
/// The ledger is orchestrate/heron-fixall/bug-properties.md.
final class BugPropertiesTests: XCTestCase {
    var desktop: FakeDesktop!
    var presenter: FakePresenter!
    var book: PermitBook!
    var bridge: DriverBridge!

    func build() {
        desktop = FakeDesktop(Fixture.notesTree())
        presenter = FakePresenter()
        book = PermitBook()
        var limits = DriverBridge.Limits()
        limits.settle = .zero
        bridge = DriverBridge(desktop: desktop, book: book, presenter: presenter, policy: { AppPolicy(allowed: [Fixture.notes]) }, limits: limits)
    }

    func driving(typing: Bool = true) async -> Bool {
        let s = await bridge.handle(DriverRequest(id: "start", permit: nil, runID: "run1",
                                                  action: .start(goal: "pack", apps: [Fixture.notes], allowTyping: typing, maxSteps: 60, minutes: 20, tainted: false)))
        let o = await bridge.handle(DriverRequest(id: "obs", permit: book.current?.permit.id ?? "none", action: .observe(app: Fixture.notes)))
        return s.ok && o.ok
    }

    func act(_ a: DriverAct) async -> DriverAnswer {
        await bridge.handle(DriverRequest(id: "act", permit: book.current?.permit.id ?? "none", action: .act(a)))
    }

    private func clicks() -> [CGPoint] {
        desktop.calls.compactMap { if case .postClick(let p, _) = $0 { return p }; return nil }
    }

    /// A coordinate click is posted only where the window is now, on a display, over the permitted
    /// app: for every window, display set, point and owner under the point.
    func test_aCoordinateClickLandsOnlyInsideTheFreshWindowOnADisplayOverThePermittedApp() async {
        var landed = 0
        for seed in 0..<200 as Range<UInt64> {
            var r = SeededRandom(seed: seed)
            build()
            let started = await driving()
            XCTAssertTrue(started, "seed \(seed)")
            presenter.stepAnswer = .allowOnce
            let window = r.chance(5) ? CGRect.zero : CGRect(x: r.below(400), y: r.below(300), width: 100 + r.below(1000), height: 100 + r.below(700))
            var displays = (0..<r.below(3)).map { _ in CGRect(x: r.below(700), y: r.below(400), width: 200 + r.below(1200), height: 200 + r.below(800)) }
            if r.chance(2) { displays.append(CGRect(x: 0, y: 0, width: 1600, height: 1000)) }
            let point = r.chance(2) && window != .zero
                ? CGPoint(x: Int(window.minX) + r.below(Int(window.width)), y: Int(window.minY) + r.below(Int(window.height)))
                : CGPoint(x: r.below(1600), y: r.below(1000))
            let owners: [String?] = [Fixture.notes, Fixture.notes, nil, "com.example.other", "com.apple.Terminal"]
            let owner = r.pick(owners)
            desktop.trees[Fixture.notes]?.windowFrame = window
            desktop.displays = displays
            desktop.hit = owner.map { DesktopHit(element: Fixture.el(0, "AXStaticText", "Packing list"), bundleID: $0) }
            let answer = await act(DriverAct(kind: .click, x: Double(point.x), y: Double(point.y)))
            let geometry = window != .zero && window.contains(point) && displays.contains { $0.contains(point) }
            let inside = geometry && owner == Fixture.notes
            if !geometry { XCTAssertTrue(presenter.cards.isEmpty, "seed \(seed): a click that cannot land must not ask first") }
            XCTAssertEqual(clicks().isEmpty, !inside, "seed \(seed): window \(window) displays \(displays) point \(point) owner \(String(describing: owner)) -> \(String(describing: answer.error))")
            if !inside { XCTAssertFalse(answer.ok, "seed \(seed)") }
            if inside { landed += 1 }
        }
        XCTAssertGreaterThan(landed, 15, "the generator must reach the landing case")
    }

    /// The world can change while the card is open: the click is posted only if the point still
    /// lands, on the state read after the owner answered.
    func test_aCoordinateClickIsCheckedAgainAfterTheOwnerAnswersTheCard() async {
        var blocked = 0
        for seed in 0..<150 as Range<UInt64> {
            var r = SeededRandom(seed: seed)
            build()
            let started = await driving()
            XCTAssertTrue(started, "seed \(seed)")
            presenter.stepAnswer = .allowOnce
            let point = CGPoint(x: 300, y: 300)
            desktop.trees[Fixture.notes]?.windowFrame = CGRect(x: 0, y: 0, width: 1200, height: 800)
            desktop.displays = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
            desktop.hit = DesktopHit(element: Fixture.el(0, "AXStaticText", "Packing list"), bundleID: Fixture.notes)
            let change = r.below(5)
            let after = CGRect(x: r.below(250), y: r.below(250), width: 20 + r.below(600), height: 20 + r.below(600))
            presenter.whileCardOpen = { [desktop] in
                switch change {
                case 0: desktop!.trees[Fixture.notes]?.windowFrame = after
                case 1: desktop!.displays = [CGRect(x: 1000, y: 0, width: 400, height: 400)]
                case 2: desktop!.hit = DesktopHit(element: Fixture.el(0, "AXButton", "Buy"), bundleID: "com.example.other")
                case 3: desktop!.hit = nil
                default: break
                }
            }
            let answer = await act(DriverAct(kind: .click, x: Double(point.x), y: Double(point.y)))
            let stillInside: Bool = switch change {
            case 0: after.contains(point)
            case 1, 2, 3: false
            default: true
            }
            XCTAssertEqual(clicks().count, stillInside ? 1 : 0, "seed \(seed): change \(change) window \(after) -> \(String(describing: answer.error))")
            if !stillInside { blocked += 1 }
        }
        XCTAssertGreaterThan(blocked, 30)
    }

    /// A paste goes through the typing rules: for every combination of permit, clipboard, secure
    /// input and focus, Cmd+V is sent exactly when typing the same text would be.
    func test_aPasteIsSentOnlyWhenTypingTheSameTextWouldBe() async {
        var sentCount = 0
        let clipboards: [String?] = [nil, "charger", "4242 4242 4242 4242", "pay with 4242 4242 4242 4242 now", "4242-4242-4242-4242", "line one\nline two"]
        for typing in [true, false] {
            for clipboard in clipboards {
                for secureInput in [true, false] {
                    for secureFocus in [true, false] {
                        build()
                        let started = await driving(typing: typing)
                        XCTAssertTrue(started)
                        presenter.stepAnswer = .allowOnce
                        desktop.pasteboard = clipboard
                        desktop.secureInput = secureInput
                        desktop.trees[Fixture.notes]?.elements[0].focused = !secureFocus
                        desktop.trees[Fixture.notes]?.elements[1].focused = secureFocus
                        let answer = await act(DriverAct(kind: .key, keys: "cmd+v"))
                        let text = clipboard ?? ""
                        let cardLike = Classifier.isCardNumber(text) || Classifier.containsCardNumber(text)
                        let sent = desktop.calls.contains(.postKey("cmd+v", Fixture.notes))
                        let allowed = typing && !secureInput && !secureFocus && !cardLike
                        let ctx = "typing \(typing) clipboard \(String(describing: clipboard)) secureInput \(secureInput) secureFocus \(secureFocus) -> \(String(describing: answer.error))"
                        XCTAssertEqual(sent, allowed, ctx)
                        if !allowed { XCTAssertFalse(answer.ok, ctx) }
                        if sent { sentCount += 1 }
                    }
                }
            }
        }
        XCTAssertGreaterThan(sentCount, 2)
    }

    /// Typed text is refused exactly when the field is secure, secure input is on, or the text holds a card number, judged against the focus as it is now.
    func test_typedTextIsRefusedInASecureFieldOrSecureInputOrAsACardNumber() async {
        let pieces = ["hello", " ", "4242 4242 4242 4242", "4242", "-", "x", "\n", "charger", "12"]
        for seed in 0..<120 as Range<UInt64> {
            var r = SeededRandom(seed: seed)
            let text = (0..<(1 + r.below(5))).map { _ in r.pick(pieces) }.joined()
            let secureFocus = r.chance(3)
            let secureInput = r.chance(4)
            build()
            let started = await driving()
            XCTAssertTrue(started)
            presenter.stepAnswer = .allowOnce
            desktop.secureInput = secureInput
            desktop.trees[Fixture.notes]?.elements[0].focused = !secureFocus
            desktop.trees[Fixture.notes]?.elements[1].focused = secureFocus
            let typed = await act(DriverAct(kind: .type, text: text))
            let wasRefused = typed.error == .secureField || typed.error == .secureInputOn || typed.error == .cardNumber
            let shouldRefuse = secureFocus || secureInput || Classifier.isCardNumber(text) || Classifier.containsCardNumber(text)
            XCTAssertEqual(wasRefused, shouldRefuse, "seed \(seed): \(text.debugDescription) secureFocus \(secureFocus) secureInput \(secureInput) -> \(String(describing: typed.error))")
        }
    }

    /// Every error the app can raise says something a person can read: never the type name and a number.
    func test_everyCoreErrorHasItsOwnReadableMessage() {
        var r = SeededRandom(seed: 11)
        let words = ["Not found", "database is locked", "é", "", "x", "The key was refused (401)"]
        var errors: [CoreError] = [.sessionBusy, .riskNoticeNotAccepted, .riskNoticeOutdated, .notFound]
        for _ in 0..<300 {
            let text = (0..<r.below(5)).map { _ in r.pick(words) }.joined(separator: " ")
            errors.append(.failed(text))
            errors.append(.coreStopped(details: text + "\nstderr line"))
        }
        for error in errors {
            let shown = error.localizedDescription
            XCTAssertFalse(shown.contains("HeronCore.CoreError"), "\(error): \(shown)")
            XCTAssertFalse(shown.hasSuffix("error \(0)") || shown.range(of: #"error \d+\.?$"#, options: .regularExpression) != nil, "\(error): \(shown)")
            if case .failed(let message) = error { XCTAssertEqual(shown, message) }
            if case .coreStopped(let details) = error { XCTAssertFalse(shown.contains(details), "details are for the Copy button, not the screen") }
        }
    }

    /// A suggestion card decodes whether or not it carries a prompt, a class or fields the app
    /// does not know yet, and a card without a prompt shows an empty one.
    func test_aSuggestionCardDecodesWithOrWithoutOptionalFields() throws {
        for seed in 0..<300 as Range<UInt64> {
            var r = SeededRandom(seed: seed)
            var card: [String: Any] = ["id": r.below(10_000), "ts": 1_800_000_000 + r.below(1_000_000), "title": "T\(seed)", "why": "because", "status": r.pick(["new", "prepared", "done", "dismissed"])]
            let hasPrompt = r.chance(2)
            let hasClass = r.chance(2)
            if hasPrompt { card["prompt"] = "do it \(seed)" }
            if hasClass { card["class"] = r.pick(["run", "direct"]) }
            if r.chance(2) { card["evidence"] = ["E1", "E2"]; card["future_field"] = ["a": 1] }
            let data = try JSONSerialization.data(withJSONObject: [card])
            let decoded = try CoreWire.suggestions(data)
            XCTAssertEqual(decoded.count, 1, "seed \(seed)")
            XCTAssertEqual(decoded[0].prompt, hasPrompt ? "do it \(seed)" : "", "seed \(seed)")
            XCTAssertEqual(decoded[0].cardClass != nil, hasClass, "seed \(seed)")
        }
    }
}
