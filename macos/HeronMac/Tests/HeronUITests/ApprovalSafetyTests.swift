import XCTest
@testable import HeronCore
@testable import HeronUI

/// The approval card says what the action really is, and Return allows nothing.
final class ApprovalSafetyTests: XCTestCase {
    private func request(_ tool: String, _ risk: String, summary: String = "x", detail: String = "", tainted: Bool = false) -> ApprovalRequest {
        ApprovalRequest(id: "a", tool: tool, summary: summary, risk: risk, detail: detail, alwaysRule: nil, canAlways: false,
                        canSession: false, tainted: tainted, outsideSource: nil, reason: nil, sessionID: "s")
    }

    func testTheTitleSaysWhichFileAndWhere() {
        XCTAssertEqual(ApprovalCopy.title(request("write_file", "write", summary: "notes/plan.md")), "Write “plan.md” in your working folder?")
        XCTAssertEqual(ApprovalCopy.title(request("shell", "outside", summary: "ls ~/Code")), "Look through a folder outside your working folder?")
        XCTAssertEqual(ApprovalCopy.impact(request("shell", "outside", summary: "ls ~/Code")).map(\.text), ["Only reads. It changes nothing."])
        XCTAssertFalse(ApprovalCopy.cannotBeUndone(request("shell", "outside", summary: "ls ~/Code")))
        XCTAssertEqual(ApprovalCopy.title(request("edit_file", "DANGEROUS", summary: "/etc/hosts")), "Change “hosts” outside your working folder?")
        XCTAssertEqual(ApprovalCopy.title(request("edit_file", "sensitive-write", summary: "~/.zshrc")), "Change “.zshrc”, a protected file?")
        XCTAssertEqual(ApprovalCopy.title(request("write_file", "write", summary: String(repeating: "a", count: 300))), "Write a file in your working folder?")
    }

    func testUndoIsPromisedOnlyWhereItExists() {
        let promises = { (r: ApprovalRequest) in ApprovalCopy.impact(r).contains { $0.text.contains("undo it") } }
        XCTAssertTrue(promises(request("write_file", "write")))
        XCTAssertFalse(promises(request("make_picture", "write")))
        for tool in ["schedule_add", "remember", "task_add", "anything"] {
            let r = request(tool, "state")
            XCTAssertFalse(promises(r), tool)
            XCTAssertFalse(ApprovalCopy.impact(r).contains { $0.text.contains("working folder") }, tool)
        }
        XCTAssertTrue(ApprovalCopy.impact(request("schedule_add", "state"))[0].text.contains("again on its own"))
    }

    @MainActor
    func testReturnAnswersNothingAndEscapeIsDontAllowAfterAMoment() throws {
        for (tool, risk) in [("write_file", "write"), ("shell", "exec"), ("remember", "state"), ("read_file", "outside"), ("send_email", "external")] {
            var answers: [ApprovalDecision] = []
            let hosted = Snapshot.makeHosted(ApprovalSheetView(request: request(tool, risk)) { answers.append($0) }, size: CGSize(width: 520, height: 600))
            let press = { (key: String, code: UInt16) in
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: hosted.window.windowNumber,
                                                           context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
                _ = hosted.window.performKeyEquivalent(with: event)
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            try press("\r", 36)
            try press("\u{1b}", 53)
            XCTAssertEqual(answers, [], "\(tool): a key pressed as the sheet opens")
            RunLoop.current.run(until: Date().addingTimeInterval(1.4))
            try press("\r", 36)
            XCTAssertEqual(answers, [], "\(tool): Return")
            try press("\u{1b}", 53)
            XCTAssertEqual(answers, [.deny], "\(tool): Escape")
        }
    }

    /// Escape on the second question goes back. It never answers for good, and neither does Return.
    @MainActor
    func testTheSecondQuestionOfAlwaysAllowIsNotAnsweredByAKey() throws {
        var serious = request("browser_click", "sensitive-write")
        serious.alwaysRule = "always=sensitive-write:browser_click:*"
        serious.canAlways = true
        serious.alwaysSerious = true
        serious.alwaysText = "Heron stops asking before buying or paying on any website."
        var answers: [ApprovalDecision] = []
        let hosted = Snapshot.makeHosted(ApprovalSheetView(request: serious, confirming: true) { answers.append($0) }, size: CGSize(width: 520, height: 700))
        let press = { (key: String, code: UInt16) in
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: hosted.window.windowNumber,
                                                       context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            _ = hosted.window.performKeyEquivalent(with: event)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.4))
        try press("\r", 36)
        try press("\u{1b}", 53)
        XCTAssertEqual(answers, [], "Return and Escape")
        RunLoop.current.run(until: Date().addingTimeInterval(1.4))
        try press("\u{1b}", 53)
        XCTAssertEqual(answers, [.deny], "back at the first question, Escape is Don't allow")
    }

    func testASignInPromisesToAskAgainOnlyWhereNothingCanBeSaved() {
        var r = request("browser_sign_in", "sensitive-write", summary: "sign in to a.example with saved login mine")
        guard PasswordsCopy.signIn(r) != nil else { return XCTFail("not read as a sign-in") }
        let promises = { (r: ApprovalRequest) in ApprovalCopy.impact(r).contains { $0.text.contains("asks again next time") } }
        XCTAssertTrue(promises(r))
        r.canAlways = true
        XCTAssertFalse(promises(r))
        XCTAssertFalse(ApprovalCopy.untaintedNoScope.contains("outside content"), "a rule of the owner's can be the reason as well")
    }

    func testOneSiteIsOfferedOnlyWhenTheCoreSentAllOfIt() {
        var r = request("browser_click", "sensitive-write")
        r.canAlways = true
        XCTAssertNil(r.siteChoice)
        XCTAssertFalse(ApprovalCopy.asksAgain(r))
        r.alwaysSite = "shop.example"
        XCTAssertNil(r.siteChoice, "no sentence for it")
        r.alwaysSiteText = ""
        XCTAssertNil(r.siteChoice)
        r.alwaysSiteText = "On shop.example only."
        XCTAssertEqual(r.siteChoice?.site, "shop.example")
        XCTAssertTrue(ApprovalCopy.asksAgain(r), "it always takes the second question")
        r.canAlways = false
        XCTAssertNil(r.siteChoice, "nothing may be saved")

        var parked = ParkedApproval(id: 1, timestamp: Date(), sessionID: "s", tool: "browser_click", summary: "Pay", detail: "", risk: "sensitive-write",
                                    tainted: false, origin: "Job", status: "new", card: "c1", alwaysSite: "shop.example", alwaysSiteText: "On shop.example only.")
        XCTAssertNil(parked.siteChoice, "nothing may be saved")
        parked.alwaysText = "Anywhere."
        XCTAssertEqual(parked.siteChoice?.site, "shop.example")

        XCTAssertEqual(ApprovalDecision.alwaysSite.rawValue, "always_site")
        XCTAssertEqual(ParkedAction.alwaysSite.rawValue, "always_site")
    }

    /// The two answers for a site are no default button and take no key.
    @MainActor
    func testTheChoiceOfSiteIsNotAnsweredByAKey() throws {
        var serious = request("browser_click", "sensitive-write")
        serious.canAlways = true
        serious.alwaysSerious = true
        serious.alwaysText = "Heron stops asking before buying or paying on any website."
        serious.alwaysSite = "shop.example"
        serious.alwaysSiteText = "Heron stops asking before buying or paying on shop.example."
        var answers: [ApprovalDecision] = []
        let hosted = Snapshot.makeHosted(ApprovalSheetView(request: serious, confirming: true) { answers.append($0) }, size: CGSize(width: 520, height: 800))
        let press = { (key: String, code: UInt16) in
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: hosted.window.windowNumber,
                                                       context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            _ = hosted.window.performKeyEquivalent(with: event)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.4))
        try press("\r", 36)
        try press(" ", 49)
        XCTAssertEqual(answers, [], "Return and Space")
        try press("\u{1b}", 53)
        XCTAssertEqual(answers, [], "Escape goes back")
    }

    @MainActor
    func testAPermissionSaysWhenItWasGivenAndUsed() {
        let day = Date(timeIntervalSince1970: 1_798_977_600)
        let later = Date(timeIntervalSince1970: 1_799_150_400)
        XCTAssertEqual(GrantCopy.dates(Grant(rule: "a", kind: "tool", given: day, lastUsed: later)), "Allowed on 3 Jan 2027 · Last used 5 Jan 2027")
        XCTAssertEqual(GrantCopy.dates(Grant(rule: "a", kind: "tool", given: day)), "Allowed on 3 Jan 2027 · Not used lately")
        XCTAssertEqual(GrantCopy.dates(Grant(rule: "a", kind: "tool")), "Not used lately")
    }

    func testALongActionSaysThereIsMoreAndRepeatsWhatTheCoreAdded() {
        XCTAssertEqual(ApprovalCopy.moreBelow(request("shell", "exec", detail: "a\n\nb")), "There is more below. Scroll to read all 3 lines.")
        XCTAssertEqual(ApprovalCopy.moreBelow(request("shell", "exec", detail: "a")), "There is more below. Scroll to read all of it.")
        let command = "npm run dev\n\nThis keeps running after the reply, until it is stopped.\n\nInstalls left-pad (npm)."
        XCTAssertEqual(ApprovalCopy.notes(request("shell", "DANGEROUS", detail: command)).count, 2)
        XCTAssertEqual(ApprovalCopy.notes(request("shell", "exec", detail: "ls")), [])
    }

    func testOnlyWebPagesOpenAndTheRealSiteIsNamed() throws {
        let site = { (s: String) in try WebLink.site(XCTUnwrap(URL(string: s))) }
        XCTAssertEqual(try site("https://Example.com/a?b=c"), "example.com")
        XCTAssertEqual(try site("https://bank.example@evil.example/login"), "evil.example")
        for refused in ["file:///tmp/report.command", "smb://host/share", "shortcuts://run-shortcut?name=x", "javascript:alert(1)", "report.command", "https:///x"] {
            XCTAssertNil(try site(refused), refused)
        }
        let long = try XCTUnwrap(URL(string: "https://example.com/" + String(repeating: "a", count: 5000)))
        XCTAssertLessThan(WebLink.shown(long).count, 300)
    }

    @MainActor func testReturnDoesNotOpenALink() throws {
        let buttons = try XCTUnwrap(WebLink.question(XCTUnwrap(URL(string: "https://example.com")))).buttons
        XCTAssertEqual(buttons.map(\.title), ["Open", "Cancel"])
        XCTAssertEqual(buttons.map(\.keyEquivalent), ["", "\r"])
    }

    @MainActor func testKeysRefuseWhatAnAlertAsks() throws {
        @MainActor final class Pressed: NSObject {
            var tags: [Int] = []
            @objc func press(_ sender: NSButton) { tags.append(sender.tag) }
        }
        let proposal = PermitProposal(goal: "pack", apps: ["Notes"], allowTyping: true, maxSteps: 10, minutes: 5, tainted: false)
        let step = StepCard(app: "Notes", window: "List", reason: .irreversibleKey("return"), modelReason: nil)
        for prompt in [CardPresenter.prompt(proposal), CardPresenter.prompt(step), CardPresenter.prompt(.ownerInput), CardPresenter.prompt(.windowLeftDisplay)] {
            let alert = NSAlert(), pressed = Pressed()
            for title in prompt.buttons { alert.addButton(withTitle: title) }
            let refusal = try XCTUnwrap(alert.buttons.last)
            alert.answersKeys(with: refusal)
            for (index, button) in alert.buttons.enumerated() {
                button.tag = index
                button.target = pressed
                button.action = #selector(Pressed.press(_:))
            }
            for (key, code) in [("\r", UInt16(36)), ("\u{1b}", UInt16(53))] {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: alert.window.windowNumber,
                                                           context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
                XCTAssertTrue(alert.window.performKeyEquivalent(with: event), prompt.title)
            }
            let last = prompt.buttons.count - 1
            XCTAssertEqual(pressed.tags, [last, last], prompt.title)
            XCTAssertTrue(alert.window.initialFirstResponder === refusal, prompt.title)
            XCTAssertTrue(alert.window.firstResponder === refusal, prompt.title)
        }
    }
}
