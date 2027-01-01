import XCTest
@testable import HeronCore

final class ShowTests: XCTestCase {
    private func spot(_ name: String, app: String = "Numbers", title: String = "Costs", secret: Bool = false) -> ShownSpot {
        ShownSpot(window: FrontWindow(app: app, bundle: "com.test.\(app.lowercased())", title: title), name: name, isSecret: secret)
    }

    func test_typingInOneFieldIsOneLineAndBackspaceTakesItBack() {
        var tape = ShowTape()
        for letter in ["8", "4", ".", "3"] { tape.type(letter, in: spot("Amount"), at: 0) }
        tape.backspace(in: spot("Amount"), at: 0)
        tape.type("2", in: spot("Amount"), at: 0)
        tape.type("x", in: spot("Note"), at: 0)
        tape.backspace(in: spot("Note"), at: 0)
        tape.backspace(in: spot("Note"), at: 0)
        tape.key("⌘S", in: spot("Amount"), at: 0)
        XCTAssertEqual(tape.actions.map(\.value), ["84.2", "⌘S"], "nothing is taken back from another field")
        XCTAssertEqual(tape.actions.map(\.did), [.type, .key])
    }

    func test_nothingTypedInAPasswordFieldIsHeld() {
        var tape = ShowTape()
        for letter in ["h", "u", "n", "t"] { tape.type(letter, in: spot("Password", secret: true), at: 0) }
        tape.key("⌘V", in: spot("Password", secret: true), at: 0)
        XCTAssertEqual(tape.actions.map(\.did), [.secret], "said once")
        XCTAssertEqual(tape.actions[0].value + tape.actions[0].target, "")
        XCTAssertEqual(tape.status, .password)
        tape.type("a", in: spot("Name"), at: 0)
        XCTAssertEqual(tape.status, .recording)
    }

    func test_aWindowThatIsLeftOutLeavesNoName() {
        var tape = ShowTape(limits: ShowLimits(exclude: ["com.test.diary"]))
        tape.click(spot("Transfer", app: "Safari", title: "Example Bank"))
        tape.click(spot("A link", app: "Safari", title: ""))
        tape.type("dear diary", in: spot("Body", app: "Diary", title: "Monday"), at: 0)
        XCTAssertEqual(tape.actions, [ShownAction(did: .hidden)])
        XCTAssertEqual(tape.status, .leftOut)
        tape.drag(spot("bill.pdf", app: "Finder", title: "Downloads"), to: spot("Vault", app: "Diary", title: "Monday"))
        XCTAssertEqual(tape.actions.last?.target, "bill.pdf")
        XCTAssertEqual(tape.actions.last?.value, "")
        tape.look(at: FrontWindow(app: "Finder", bundle: "com.apple.finder", title: ""))
        XCTAssertEqual(tape.status, .recording)
    }

    func test_nothingTypedInATerminalIsHeld() {
        var tape = ShowTape()
        for (app, name) in [("ghostty", ""), ("vscode", "Terminal 1, zsh"), ("vscode", "")] { tape.type("hunter2", in: spot(name, app: app), at: 0) }
        XCTAssertEqual(tape.actions.map(\.did), [.secret, .secret])
        XCTAssertFalse(tape.actions.contains { $0.value.contains("hunter2") })
        XCTAssertEqual(tape.status, .terminal)
        tape.type("todo", in: spot("Search", app: "vscode"), at: 0)
        XCTAssertEqual(tape.actions.last?.value, "todo")
    }

    func test_whatWasTypedJustBeforeAPrivateFieldGoesToo() {
        var tape = ShowTape()
        tape.type("S", in: spot("Name"), at: 1)
        tape.type("a", in: spot("Name"), at: 1.2)
        tape.type("h", in: spot("Name"), at: 4.5)
        tape.type("u", in: spot("Other"), at: 4.8)
        tape.hush(spot("", secret: true), at: 5)
        tape.hush(spot("", secret: true), at: 5.1)
        XCTAssertEqual(tape.actions.map(\.value), ["Sa…", ""])
    }

    func test_pagesOfBanksAndSignInsAreLeftOut() {
        let limits = ShowLimits(), window = FrontWindow(app: "Safari", bundle: "com.apple.Safari", title: "Welcome")
        for host in ["www.mybank.example", "accounts.example.com", "shop.example login.pay.example", "PAYPAL.com"] { XCTAssertTrue(limits.leavesOut(window, host: host), host) }
        for host in ["", "shop.example", "blog.login-tips.example"] { XCTAssertFalse(limits.leavesOut(window, host: host), host) }
        XCTAssertTrue(ShowLimits(skipsBrowsers: true).leavesOut(window))
        XCTAssertTrue(limits.leavesOut(FrontWindow(app: "KeePassXC", bundle: "org.keepassxc.keepassxc", title: "x")))
    }

    // MARK: Which field a key belongs to

    private let front = FrontWindow(app: "Safari", bundle: "com.apple.Safari", title: "Shop")

    func test_aLateOrMovedLookupIsNotTrusted() throws {
        var keys = ShowKeys()
        let field = ShownSpot(window: front, name: "Search")
        func judge(_ pressed: Double, stayed: Bool = true, now: Double) -> ShownSpot? {
            keys.spot(pressed: pressed, field: field, front: front, stayed: stayed, now: now, limits: ShowLimits())
        }
        XCTAssertEqual(judge(10, now: 10.02), field)
        for late in [judge(10, now: 10.3), judge(10, stayed: false, now: 10.02), judge(11, now: 10)] {
            let spot = try XCTUnwrap(late)
            XCTAssertTrue(spot.isUnsure)
            var tape = ShowTape()
            tape.type("h", in: spot, at: 10)
            XCTAssertEqual(tape.actions.map(\.did), [.secret])
        }
        // Return often moves the focus. What was typed before it stays.
        var tape = ShowTape()
        tape.type("shoes", in: field, at: 10)
        tape.key("Return", in: try XCTUnwrap(judge(10.1, stayed: false, now: 10.12)), at: 10.12)
        XCTAssertEqual(tape.actions.map(\.value), ["shoes", "Return"])
    }

    func test_keysRightAfterAPrivateFieldAreNotTrusted() {
        var keys = ShowKeys()
        let field = ShownSpot(window: front, name: "Search")
        func isSecret(_ pressed: Double, _ field: ShownSpot?, front: FrontWindow?) -> Bool? {
            keys.spot(pressed: pressed, field: field, front: front, stayed: true, now: pressed + 0.01, limits: ShowLimits())?.isSecret
        }
        // Seen by the look each second, while macOS holds the keys back.
        keys.sawSecret(at: 20)
        XCTAssertEqual(isSecret(20.3, field, front: front), true)
        XCTAssertEqual(isSecret(20.6, field, front: front), false)
        // A pop-up of a password manager over another app, and a field nobody can find.
        let popup = ShownSpot(window: FrontWindow(app: "1Password", bundle: "com.1password.1password", title: "Quick Access"), name: "Search")
        XCTAssertEqual(isSecret(30, popup, front: front), true)
        XCTAssertEqual(isSecret(30.3, field, front: front), true, "still held")
        XCTAssertEqual(isSecret(40, nil, front: front), true)
        XCTAssertNil(isSecret(50, nil, front: nil), "Heron's own window")
    }

    func test_aTapeHasAnEnd() {
        var tape = ShowTape()
        for i in 0..<2_000 { tape.click(spot("Button \(i)")) }
        XCTAssertTrue(tape.isFull)
        XCTAssertEqual(tape.actions.count, ShowTape.maxActions)
    }

    func test_eachRequestNamesItsRoute() {
        let record = ShowRequest.record(name: "Bill", actions: [ShownAction(did: .secret, app: "Shop")]).wire
        XCTAssertEqual(record.path, "/show")
        XCTAssertEqual(record.body, .object(["name": .string("Bill"), "actions": .array([.object([
            "did": .string("private"), "app": .string("Shop"), "bundle": .string(""), "window": .string(""), "target": .string(""), "value": .string(""),
        ])])]))
        XCTAssertEqual(ShowRequest.steps(keep: [1, 3]).wire.body, .object(["keep": .array([.number(1), .number(3)])]))
        XCTAssertEqual(ShowRequest.run(skill: "bill", values: ["month": "May"]).wire.path, "/show/learned/bill/run")
        XCTAssertEqual(ShowRequest.forget(skill: "bill").wire.method, "DELETE")
        let plan = ShownPlan(steps: [ShownStep(text: "Pay", how: .you, asks: true)], inputs: [ShownInput(name: "a", value: "1", changes: true)], rules: "r")
        XCTAssertEqual(ShowRequest.practise(plan).wire.body, .object([
            "steps": .array([.object(["text": .string("Pay"), "how": .string("you"), "asks": .bool(true)])]),
            "inputs": .array([.object(["name": .string("a"), "value": .string("1"), "changes": .bool(true)])]), "rules": .string("r"),
        ]))
    }

    func test_aDecisionNamesTheRecordingThatWasShown() async throws {
        XCTAssertEqual(ShowRequest.steps(keep: [1], revision: "r1").wire.body, .object(["keep": .array([.number(1)]), "revision": .string("r1")]))
        XCTAssertEqual(ShowRequest.save(revision: "r1").wire.body, .object(["revision": .string("r1")]))
        XCTAssertEqual(ShowRequest.practise(ShownPlan(steps: []), revision: "r1").wire.body,
                       .object(["steps": .array([]), "inputs": .array([]), "rules": .string(""), "revision": .string("r1")]))
        XCTAssertEqual(ShowRequest.discard(revision: "r1").query, [URLQueryItem(name: "revision", value: "r1")])
        XCTAssertEqual(ShowRequest.discard().query, [])
        XCTAssertEqual(ShowRequest.state.query, [])
    }

    /// The core sends a whole number back as one, so line numbers must not arrive as 1.0.
    func test_lineNumbersAreSentWhole() throws {
        let body = try XCTUnwrap(ShowRequest.steps(keep: [3]).wire.body)
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(body))
        XCTAssertEqual(String(decoding: try JSONSerialization.data(withJSONObject: plain), as: UTF8.self), #"{"keep":[3]}"#)
    }

    func test_theCoresAnswerDecodes() async throws {
        let client = PreviewCoreClient()
        client.interceptShow { request in
            if case .run = request { return Data(#"{"session_id":"s9","run_id":null}"#.utf8) }
            return Data(#"{"recording":{"id":"r","revision":"abc","name":"Bill","at":1795000000,"until":1795086400,"lines":[{"n":2,"app":"","window":"","text":"You typed something private. I didn't keep it.","private":true}],"plan":{"steps":[{"text":"Save [[file]]","how":"files","asks":false}],"inputs":[{"name":"file","value":"bill.pdf","changes":true}],"rules":""},"practice":"done","practice_session":"s1"},"learned":[{"skill":"bill","name":"Bill","at":1795000000,"steps":3,"changes":["month"]}],"max_minutes":10}"#.utf8)
        }
        let state = try await client.showing()
        let recording = try XCTUnwrap(state.recording)
        XCTAssertEqual(recording.practice, .done)
        XCTAssertEqual(recording.revision, "abc")
        XCTAssertEqual(recording.practiceSession, "s1")
        XCTAssertTrue(recording.lines[0].isPrivate)
        XCTAssertEqual(recording.plan, ShownPlan(steps: [ShownStep(text: "Save [[file]]", how: .files)], inputs: [ShownInput(name: "file", value: "bill.pdf", changes: true)]))
        XCTAssertEqual(state.learned.map(\.changes), [["month"]])
        let session = try await client.startShown(.run(skill: "bill", values: [:]))
        XCTAssertEqual(session, "s9")
    }
}
