import CoreGraphics
import XCTest
@testable import HeronCore

/// Answers the app's surfaces as a test says, and records what it was asked.
final class FakePresenter: DriverPresenter, @unchecked Sendable {
    var permitAnswer: ((PermitProposal) -> PermitProposal?) = { $0 }
    var stepAnswer: StepChoice = .allowOnce
    var pauseAnswer: PauseChoice = .resume
    private(set) var proposals: [PermitProposal] = []
    private(set) var cards: [StepCard] = []
    private(set) var pauses: [PauseReason] = []

    func askPermit(_ proposal: PermitProposal) async -> PermitProposal? {
        proposals.append(proposal)
        return permitAnswer(proposal)
    }

    func askStep(_ card: StepCard) async -> StepChoice {
        cards.append(card)
        return stepAnswer
    }

    func paused(_ reason: PauseReason) async -> PauseChoice {
        pauses.append(reason)
        return pauseAnswer
    }
}

enum Fixture {
    static let notes = "com.apple.Notes"

    static func el(_ n: Int, _ role: String, _ label: String, subrole: String = "", value: String = "", actions: [String] = ["AXPress"],
                   x: CGFloat = 100, y: CGFloat = 100, focused: Bool = false, inFilePanel: Bool = false, services: Bool = false,
                   onScreen: Bool = true) -> ElementInfo {
        ElementInfo(n: n, role: role, subrole: subrole, label: label, value: value, frame: CGRect(x: x, y: y + CGFloat(n) * 30, width: 80, height: 24),
                    actions: actions, focused: focused, onScreen: onScreen, inFilePanel: inFilePanel, inServicesMenu: services)
    }

    /// A Notes window with a text area, a secure field, Send, Delete, a plain button, a link and an icon button.
    static func notesTree() -> ElementTree {
        ElementTree(app: "Notes", bundleID: notes, window: "Packing list", windowFrame: CGRect(x: 0, y: 0, width: 1200, height: 800), elements: [
            el(1, "AXTextArea", "Note body", value: "passport", actions: [], focused: true),
            el(2, "AXTextField", "Password", subrole: "AXSecureTextField", value: "hunter2", actions: []),
            el(3, "AXButton", "Send"),
            el(4, "AXButton", "Delete"),
            el(5, "AXButton", "Show Completed"),
            el(6, "AXLink", "More"),
            el(7, "AXButton", ""),
            el(8, "AXButton", "Pin note", actions: []),
            el(9, "AXSearchField", "Search", actions: ["AXConfirm"]),
        ])
    }
}

final class ComputerUseTests: XCTestCase {
    var desktop: FakeDesktop!
    var presenter: FakePresenter!
    var book: PermitBook!
    var bridge: DriverBridge!
    var allowed: Set<String> = [Fixture.notes]

    override func setUp() {
        build()
    }

    /// Builds the driver over a fresh fake desktop with the current allow list. Tests that
    /// change the allow list call it again (not `setUp`, whose async overload an async test picks).
    func build() {
        desktop = FakeDesktop(Fixture.notesTree())
        presenter = FakePresenter()
        book = PermitBook()
        var limits = DriverBridge.Limits()
        limits.settle = .zero
        let allowed = self.allowed
        bridge = DriverBridge(desktop: desktop, book: book, presenter: presenter, policy: { AppPolicy(allowed: allowed) }, limits: limits)
    }

    // MARK: helpers

    @discardableResult
    func start(apps: [String] = [Fixture.notes], typing: Bool = true, steps: Int = 60) async -> DriverAnswer {
        await bridge.handle(DriverRequest(id: "start", permit: nil, runID: "run1",
                                          action: .start(goal: "pack", apps: apps, allowTyping: typing, maxSteps: steps, minutes: 20, tainted: false)))
    }

    func permitID() -> String { book.current?.permit.id ?? "none" }

    @discardableResult
    func observe() async -> DriverAnswer {
        await bridge.handle(DriverRequest(id: "obs", permit: permitID(), action: .observe(app: Fixture.notes)))
    }

    func act(_ a: DriverAct) async -> DriverAnswer {
        await bridge.handle(DriverRequest(id: "act", permit: permitID(), action: .act(a)))
    }

    func driving() async {
        let s = await start()
        XCTAssertTrue(s.ok, "\(String(describing: s.error))")
        let o = await observe()
        XCTAssertTrue(o.ok)
    }

    // MARK: Classifier

    func test_classifierMarksDeleteIrreversible() {
        XCTAssertEqual(Classifier.classify(Fixture.el(4, "AXButton", "Delete")), .irreversible)
        XCTAssertEqual(Classifier.classify(Fixture.el(3, "AXButton", "Send Now")), .irreversible)
        XCTAssertEqual(Classifier.classify(Fixture.el(5, "AXButton", "Show Completed")), .plain)
        XCTAssertEqual(Classifier.classify(Fixture.el(5, "AXButton", "Sender details")), .plain, "whole words only")
        XCTAssertEqual(Classifier.classify(Fixture.el(5, "AXButton", "Don’t Save")), .irreversible)
        XCTAssertEqual(Classifier.classify(Fixture.el(5, "AXButton", "Tidy"), extraWords: ["tidy"]), .irreversible, "the owner's own words")
    }

    func test_classifierMarksSecureFieldBySubroleAndLabel() {
        XCTAssertEqual(Classifier.classify(Fixture.el(2, "AXTextField", "Code", subrole: "AXSecureTextField")), .secureField)
        XCTAssertEqual(Classifier.classify(Fixture.el(2, "AXTextField", "Card number")), .secureField)
        XCTAssertEqual(Classifier.classify(Fixture.el(2, "AXTextField", "Enter your PIN")), .secureField)
        XCTAssertEqual(Classifier.classify(Fixture.el(2, "AXTextField", "Title")), .textInput)
        XCTAssertEqual(Classifier.classify(Fixture.el(8, "AXButton", "Pin note")), .plain, "a button named pin is not a field")
    }

    func test_unlabelledButtonIsIrreversible() {
        XCTAssertEqual(Classifier.classify(Fixture.el(7, "AXButton", "")), .irreversible)
    }

    func test_savePanelActionsAreIrreversible() {
        XCTAssertEqual(Classifier.classify(Fixture.el(1, "AXButton", "Save", inFilePanel: true)), .irreversible)
        XCTAssertEqual(Classifier.classify(Fixture.el(1, "AXTextField", "Save As", inFilePanel: true)), .irreversible)
        XCTAssertEqual(Classifier.classify(Fixture.el(1, "AXButton", "Cancel", inFilePanel: true)), .plain)
    }

    func test_cardNumberShape() {
        XCTAssertTrue(Classifier.isCardNumber("4242 4242 4242 4242"))
        XCTAssertTrue(Classifier.isCardNumber("4111-1111-1111-1111"))
        XCTAssertFalse(Classifier.isCardNumber("4242 4242 4242 4241"), "fails Luhn")
        XCTAssertFalse(Classifier.isCardNumber("123456"))
        XCTAssertTrue(Classifier.containsCardNumber("pay with 4242 4242 4242 4242 please"))
    }

    // MARK: Keys

    func test_chordOutsideAllowListRefused() async {
        await driving()
        for keys in ["cmd+space", "cmd+tab", "option+f4", "cmd+q", "ctrl+c"] {
            let a = await act(DriverAct(kind: .key, keys: keys))
            XCTAssertEqual(a.error, .keyNotAllowed, keys)
        }
        XCTAssertTrue(KeyChords.allowed(KeyChord.parse("cmd+shift+z")!))
        XCTAssertFalse(KeyChords.allowed(KeyChord.parse("cmd+shift+a")!))
    }

    func test_bareDeleteOnSelectionIsIrreversible() {
        let delete = KeyChord(key: "delete")
        XCTAssertTrue(KeyChords.irreversible(delete, focusedClass: .plain, focusedRole: "AXRow"))
        XCTAssertFalse(KeyChords.irreversible(delete, focusedClass: .textInput, focusedRole: "AXTextArea"))
    }

    func test_returnKeyInTextAreaIsIrreversible() {
        let ret = KeyChord(key: "return")
        XCTAssertTrue(KeyChords.irreversible(ret, focusedClass: .textInput, focusedRole: "AXTextArea"))
        XCTAssertFalse(KeyChords.irreversible(ret, focusedClass: .textInput, focusedRole: "AXSearchField"))
    }

    // MARK: App policy

    func test_hardDeniedAppRefusedEvenIfAllowed() async {
        allowed = [Fixture.notes, "com.apple.Terminal"]
        build()
        desktop.trees["com.apple.Terminal"] = ElementTree(app: "Terminal", bundleID: "com.apple.Terminal", window: "zsh", elements: [])
        let s = await start(apps: [Fixture.notes, "com.apple.Terminal"])
        XCTAssertEqual(s.permit?.apps, [Fixture.notes], "a hard-denied app never reaches the permit")
        let open = await bridge.handle(DriverRequest(id: "o", permit: permitID(), action: .openApp("com.apple.Terminal")))
        XCTAssertEqual(open.error, .appDenied)
        XCTAssertFalse(desktop.calls.contains(.open("com.apple.Terminal", activate: false)))
        XCTAssertTrue(AppPolicy.isDenied("com.jetbrains.pycharm"))
    }

    func test_developerToolsCategoryDenied() {
        XCTAssertTrue(AppPolicy.isDenied("com.example.ide", category: "public.app-category.developer-tools"))
        XCTAssertTrue(AppPolicy.isDenied("com.example.bank", category: "public.app-category.finance"))
        XCTAssertFalse(AppPolicy(allowed: ["com.example.ide"]).mayPermit("com.example.ide", category: "public.app-category.developer-tools"))
    }

    func test_messagingAppsDenied() {
        for id in ["com.apple.mail", "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "com.hnc.Discord", "com.apple.Safari", "com.apple.finder"] {
            XCTAssertTrue(AppPolicy.isDenied(id), id)
        }
        XCTAssertTrue(AppPolicy.isDenied("com.example.chat", category: "public.app-category.social-networking"))
    }

    func test_appNotOnAllowListIsDropped() async {
        let s = await start(apps: ["com.apple.reminders"])
        XCTAssertEqual(s.error, .appNotInPermit)
        XCTAssertTrue(presenter.proposals.isEmpty, "no sheet for an empty permit")
    }

    // MARK: Permit

    func test_requestWithoutPermitRefused() async {
        let a = await bridge.handle(DriverRequest(id: "x", permit: "made-up", action: .act(DriverAct(kind: .click, element: 5))))
        XCTAssertEqual(a.error, .noPermit)
        let o = await bridge.handle(DriverRequest(id: "y", permit: nil, action: .observe(app: Fixture.notes)))
        XCTAssertEqual(o.error, .noPermit)
        XCTAssertTrue(desktop.calls.isEmpty)
    }

    func test_cancelledSheetStartsNothing() async {
        presenter.permitAnswer = { _ in nil }
        let s = await start()
        XCTAssertEqual(s.error, .sheetCancelled)
        XCTAssertNil(book.current)
    }

    func test_sheetMayNarrowButNotWiden() async {
        presenter.permitAnswer = { p in var p = p; p.apps += ["com.apple.reminders"]; p.maxSteps = 500; return p }
        let s = await start(steps: 10)
        XCTAssertEqual(s.permit?.apps, [Fixture.notes])
        XCTAssertEqual(s.permit?.maxSteps, 10)
    }

    func test_secondStartAnswersBusy() async {
        await start()
        let again = await start()
        XCTAssertEqual(again.error, .busy)
    }

    func test_limitEndsPermitOnLastStep() async {
        _ = await start(steps: 2)
        _ = await observe()
        let one = await act(DriverAct(kind: .click, element: 5))
        XCTAssertTrue(one.ok)
        let two = await act(DriverAct(kind: .click, element: 5))
        XCTAssertEqual(two.error, .limit)
        XCTAssertNotNil(two.observation, "the last step still answers with what it saw")
        XCTAssertNil(book.current)
    }

    func test_refusalsCountAsSteps() async {
        _ = await start(steps: 2)
        _ = await observe()
        _ = await act(DriverAct(kind: .key, keys: "cmd+q"))
        let second = await act(DriverAct(kind: .key, keys: "cmd+q"))
        XCTAssertEqual(second.error, .limit, "a model looping on refused actions still runs into max_steps")
    }

    func test_stopClearsPermitWithoutCore() async {
        await driving()
        bridge.stopNow()
        XCTAssertNil(book.current)
        let a = await act(DriverAct(kind: .click, element: 5))
        XCTAssertEqual(a.error, .noPermit)
    }

    func test_runEndDropsPermit() async {
        await driving()
        _ = await bridge.handle(.runEnded(runID: "other"))
        XCTAssertNotNil(book.current)
        _ = await bridge.handle(.runEnded(runID: "run1"))
        XCTAssertNil(book.current)
    }

    func test_permitEndedFromCoreDropsPermit() async {
        await driving()
        _ = await bridge.handle(.permitEnded(permit: permitID(), reason: "done"))
        XCTAssertNil(book.current)
    }

    func test_expiredPermitIsNotLive() {
        let clock = Box(Date(timeIntervalSince1970: 1_000))
        let book = PermitBook(now: { clock.value })
        book.begin(DrivingPermit(id: "p", goal: "g", apps: [Fixture.notes], allowTyping: true, maxSteps: 5, expiresAt: 1_060), sessionID: "s", runID: "r")
        XCTAssertNotNil(book.live(id: "p"))
        clock.value = Date(timeIntervalSince1970: 1_061)
        XCTAssertNil(book.live(id: "p"))
    }

    // MARK: Typing

    func test_typeRefusedInSecureField() async {
        await driving()
        let a = await act(DriverAct(kind: .type, element: 2, text: "hunter2"))
        XCTAssertEqual(a.error, .secureField)
        XCTAssertFalse(desktop.calls.contains { if case .insertText = $0 { return true }; return false })
    }

    func test_typeRefusedWhenSecureInputOn() async {
        await driving()
        desktop.secureInput = true
        let a = await act(DriverAct(kind: .type, element: 1, text: "charger"))
        XCTAssertEqual(a.error, .secureInputOn)
    }

    func test_typeRefusedForCardNumber() async {
        await driving()
        let a = await act(DriverAct(kind: .type, element: 1, text: "4242 4242 4242 4242"))
        XCTAssertEqual(a.error, .cardNumber)
        let b = await act(DriverAct(kind: .type, element: 1, text: "card 4111111111111111 ok"))
        XCTAssertEqual(b.error, .cardNumber)
    }

    func test_typingNotAllowed() async {
        _ = await start(typing: false)
        _ = await observe()
        let a = await act(DriverAct(kind: .type, element: 1, text: "x"))
        XCTAssertEqual(a.error, .typingNotAllowed)
    }

    func test_typeInsertsWithoutFocusOrKeyboard() async {
        await driving()
        let a = await act(DriverAct(kind: .type, element: 1, text: ", charger"))
        XCTAssertTrue(a.ok)
        XCTAssertTrue(desktop.calls.contains(.insertText(", charger", 1, Fixture.notes)))
        XCTAssertFalse(desktop.postedInput, "typing never uses the keyboard or the pointer")
        XCTAssertEqual(a.observation?.element(1)?.value, "passport, charger")
    }

    func test_newlineInTypeIsIrreversible() async {
        await driving()
        presenter.stepAnswer = .skip
        let a = await act(DriverAct(kind: .type, element: 1, text: "line\nbreak"))
        XCTAssertEqual(a.error, .declined)
        XCTAssertEqual(presenter.cards.count, 1)
    }

    func test_secureFieldValueNeverObserved() async {
        await start()
        let o = await observe()
        XCTAssertEqual(o.observation?.element(2)?.value, "", "the driver drops a secure field's value")
        let json = ComputerWire.observationJSON(Fixture.notesTree())
        let elements = json["elements"] as? [[String: Any]] ?? []
        XCTAssertEqual(elements.first { ($0["n"] as? Int) == 2 }?["value"] as? String, "")
        XCTAssertEqual(elements.first { ($0["n"] as? Int) == 2 }?["class"] as? String, "secure_field")
    }

    // MARK: Step cards

    func test_irreversibleActionWaitsForStepCard() async {
        await driving()
        presenter.stepAnswer = .allowOnce
        let a = await act(DriverAct(kind: .click, element: 4))
        XCTAssertTrue(a.ok)
        XCTAssertEqual(presenter.cards.first?.reason, .irreversible(role: "AXButton", title: "Delete"))
        XCTAssertTrue(desktop.calls.contains(.perform(.press, 4, Fixture.notes)))
    }

    func test_skipAnswersDeclinedAndKeepsPermit() async {
        await driving()
        presenter.stepAnswer = .skip
        let a = await act(DriverAct(kind: .click, element: 3))
        XCTAssertEqual(a.error, .declined)
        XCTAssertNotNil(book.current)
        XCTAssertFalse(desktop.calls.contains(.perform(.press, 3, Fixture.notes)))
    }

    func test_stopDrivingOnCardEndsPermit() async {
        await driving()
        presenter.stepAnswer = .stop
        let a = await act(DriverAct(kind: .click, element: 4))
        XCTAssertEqual(a.error, .ownerStopped)
        XCTAssertNil(book.current)
    }

    func test_linkClickWaitsForStepCard() async {
        await driving()
        presenter.stepAnswer = .skip
        _ = await act(DriverAct(kind: .click, element: 6))
        XCTAssertEqual(presenter.cards.count, 1)
    }

    func test_plainClickRunsWithoutCard() async {
        await driving()
        let a = await act(DriverAct(kind: .click, element: 5))
        XCTAssertTrue(a.ok)
        XCTAssertTrue(presenter.cards.isEmpty)
    }

    func test_unresolvedTargetWaitsForStepCard() async {
        await driving()
        presenter.stepAnswer = .skip
        let a = await act(DriverAct(kind: .click, x: 300, y: 300))
        XCTAssertEqual(a.error, .declined)
        XCTAssertEqual(presenter.cards.first?.reason, .unresolvedTarget(x: 300, y: 300))
        XCTAssertFalse(desktop.postedInput)
    }

    func test_servicesMenuItemRefused() async {
        desktop.trees[Fixture.notes]?.elements.append(Fixture.el(20, "AXMenuItem", "New Terminal at Folder", services: true))
        await driving()
        let a = await act(DriverAct(kind: .click, element: 20))
        XCTAssertEqual(a.error, .appDenied)
        XCTAssertTrue(presenter.cards.isEmpty, "refused, not carded")
    }

    // MARK: Co-pilot: no pointer, no focus

    func test_clickUsesAXPressNotPointer() async {
        await driving()
        _ = await act(DriverAct(kind: .click, element: 5))
        XCTAssertTrue(desktop.calls.contains(.perform(.press, 5, Fixture.notes)))
        XCTAssertFalse(desktop.postedInput)
    }

    func test_postedFallbackNeedsStepCard() async {
        await driving()
        presenter.stepAnswer = .skip
        let a = await act(DriverAct(kind: .click, element: 8)) // "Pin note" has no AXPress
        XCTAssertEqual(a.error, .declined)
        XCTAssertEqual(presenter.cards.count, 1)
        if case .needsPointer = presenter.cards[0].reason {} else { XCTFail("expected a pointer card") }
        XCTAssertFalse(desktop.postedInput)
    }

    func test_postedClickRequiresHitTest() async {
        await driving()
        presenter.stepAnswer = .allowOnce
        desktop.hit = Fixture.el(0, "AXButton", "Something else")
        let a = await act(DriverAct(kind: .click, element: 8))
        XCTAssertEqual(a.error, .targetMoved)
        XCTAssertFalse(desktop.postedInput)
        desktop.hit = Fixture.el(0, "AXButton", "Pin note")
        let b = await act(DriverAct(kind: .click, element: 8))
        XCTAssertTrue(b.ok)
        XCTAssertTrue(desktop.postedInput)
    }

    func test_openAppDoesNotActivate() async {
        allowed = [Fixture.notes, "com.apple.reminders"]
        build()
        desktop.trees["com.apple.reminders"] = ElementTree(app: "Reminders", bundleID: "com.apple.reminders", window: "Groceries", elements: [])
        _ = await start(apps: [Fixture.notes, "com.apple.reminders"])
        let a = await bridge.handle(DriverRequest(id: "o", permit: permitID(), action: .openApp("com.apple.reminders")))
        XCTAssertTrue(a.ok)
        XCTAssertTrue(desktop.calls.contains(.open("com.apple.reminders", activate: false)))
        XCTAssertFalse(desktop.calls.contains(.open("com.apple.reminders", activate: true)))
    }

    func test_activateNeedsStepCard() async {
        await driving()
        presenter.stepAnswer = .skip
        let raisedWithoutOk = await bridge.bringToFront(Fixture.notes)
        XCTAssertFalse(raisedWithoutOk)
        XCTAssertEqual(presenter.cards.last?.reason, .bringToFront(app: "Notes"))
        XCTAssertFalse(desktop.calls.contains(.open(Fixture.notes, activate: true)))
        presenter.stepAnswer = .allowOnce
        let raised = await bridge.bringToFront(Fixture.notes)
        XCTAssertTrue(raised)
        XCTAssertTrue(desktop.calls.contains(.open(Fixture.notes, activate: true)))
    }

    func test_keyWithoutAXActionNeedsStepCard() async {
        await driving()
        presenter.stepAnswer = .skip
        let a = await act(DriverAct(kind: .key, keys: "tab"))
        XCTAssertEqual(a.error, .declined)
        XCTAssertFalse(desktop.postedInput)
    }

    // MARK: Staleness and pauses

    func test_staleElementRefused() async {
        await driving()
        desktop.trees[Fixture.notes]?.elements[4].frame.origin.y += 200
        let a = await act(DriverAct(kind: .click, element: 5))
        XCTAssertEqual(a.error, .staleElement)
        desktop.trees[Fixture.notes]?.elements[4].frame.origin.y -= 200
        desktop.trees[Fixture.notes]?.elements[4].label = "Hide Completed"
        let b = await act(DriverAct(kind: .click, element: 5))
        XCTAssertEqual(b.error, .staleElement)
    }

    func test_physicalInputPausesBeforeNextAction() async {
        await driving()
        desktop.idleSeconds = 0
        try? await Task.sleep(for: .milliseconds(5))
        presenter.pauseAnswer = .stop
        let a = await act(DriverAct(kind: .click, element: 5))
        XCTAssertEqual(presenter.pauses, [.ownerInput])
        XCTAssertEqual(a.error, .ownerStopped)
        XCTAssertFalse(desktop.calls.contains(.perform(.press, 5, Fixture.notes)))
    }

    func test_pauseHoldsRequestUntilResume() async {
        await driving()
        desktop.idleSeconds = 0
        try? await Task.sleep(for: .milliseconds(5))
        presenter.pauseAnswer = .resume
        let a = await act(DriverAct(kind: .click, element: 5))
        XCTAssertEqual(presenter.pauses, [.ownerInput])
        XCTAssertTrue(a.ok, "the held request runs after Resume")
    }

    func test_unpermittedFrontAppPauses() async {
        await driving()
        desktop.front = "com.apple.SecurityAgent"
        presenter.pauseAnswer = .stop
        let a = await act(DriverAct(kind: .click, element: 5))
        XCTAssertEqual(presenter.pauses, [.systemPrompt("com.apple.SecurityAgent")])
        XCTAssertEqual(a.error, .ownerStopped)
    }

    // MARK: Observation cap

    func test_observationCapKeepsFocusedAndDropsOffscreen() {
        var elements: [ElementInfo] = (1...500).map { Fixture.el($0, "AXStaticText", "row \($0)", actions: []) }
        elements[0].onScreen = false
        elements[499].focused = true
        let tree = ElementTree(app: "Notes", bundleID: Fixture.notes, window: "w", elements: elements)
        let capped = DriverBridge.capped(tree, maxElements: 300, maxCharacters: 12_000)
        XCTAssertLessThanOrEqual(capped.elements.count, 300)
        XCTAssertNotNil(capped.element(500), "the focused element is always kept")
        XCTAssertNil(capped.element(1), "off-screen elements go first")
    }

    // MARK: Wire

    func test_wireDecodesRequestsAndEvents() {
        let json = #"{"type":"computer_request","id":"r1","permit":"p1","session_id":"s","run_id":"run","action":{"kind":"act","act":"click","element":4,"x":null,"y":null,"text":null,"keys":null,"direction":null,"amount":null}}"#
        guard case .request(let r)? = ComputerWire.event(Data(json.utf8)) else { return XCTFail("not decoded") }
        XCTAssertEqual(r.id, "r1")
        XCTAssertEqual(r.permit, "p1")
        XCTAssertEqual(r.runID, "run")
        XCTAssertEqual(r.action, .act(DriverAct(kind: .click, element: 4)))
        XCTAssertEqual(ComputerWire.event(Data(#"{"type":"permit_ended","permit":"p1","reason":"done"}"#.utf8)), .permitEnded(permit: "p1", reason: "done"))
        XCTAssertNil(ComputerWire.event(Data(#"{"type":"text","text":"hi"}"#.utf8)))
        let body = String(data: ComputerWire.body(.refused("r1", .declined)), encoding: .utf8)
        XCTAssertEqual(body, #"{"error":"declined","id":"r1","ok":false}"#)
    }

    func test_cardDigitsMaskedInObservation() {
        var tree = Fixture.notesTree()
        tree.elements[0].value = "my card 4242 4242 4242 4242"
        let elements = ComputerWire.observationJSON(tree)["elements"] as? [[String: Any]] ?? []
        XCTAssertEqual(elements[0]["value"] as? String, "[card number hidden]")
    }

    func test_reconnectRepostsReadyAndFetchesPending() async {
        let log = Box<[String]>([])
        let opens = Box(0)
        let pendingJSON = #"[{"type":"computer_request","id":"missed","permit":null,"action":{"kind":"observe","app":null}}]"#
        let connection = DriverConnection(driverID: "d1", retryDelay: .milliseconds(10), send: { method, path, _, _ in
            log.value.append("\(method) \(path)")
            if path == "/computer/pending" { return (200, Data(pendingJSON.utf8)) }
            return (204, Data())
        }, open: { query in
            opens.value += 1
            XCTAssertEqual(query.first?.value, "d1")
            // Each connection drops at once, so the driver reconnects.
            return AsyncThrowingStream { $0.finish() }
        })
        let stream = connection.events()
        let collector = Task { () -> [DriverEvent] in
            var got: [DriverEvent] = []
            for await event in stream { got.append(event) }
            return got
        }
        try? await Task.sleep(for: .milliseconds(300))
        collector.cancel()
        let got = await collector.value
        XCTAssertGreaterThanOrEqual(opens.value, 2, "the driver reconnects after a drop")
        XCTAssertEqual(got.count, 1, "a request replayed by /pending is yielded once, however often it is replayed")
        XCTAssertGreaterThanOrEqual(log.value.filter { $0 == "POST /computer/ready" }.count, 1)
        XCTAssertTrue(log.value.contains("GET /computer/pending"))
    }
}

/// A mutable box for closures in tests.
final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}
