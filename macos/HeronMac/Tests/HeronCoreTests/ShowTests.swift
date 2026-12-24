import XCTest
@testable import HeronCore

final class ShowTests: XCTestCase {
    private func spot(_ name: String, app: String = "Numbers", title: String = "Costs", secret: Bool = false) -> ShownSpot {
        ShownSpot(window: FrontWindow(app: app, bundle: "com.test.\(app.lowercased())", title: title), name: name, isSecret: secret)
    }

    func test_typingInOneFieldIsOneLineAndBackspaceTakesItBack() {
        var tape = ShowTape()
        for letter in ["8", "4", ".", "3"] { tape.type(letter, in: spot("Amount")) }
        tape.backspace(in: spot("Amount"))
        tape.type("2", in: spot("Amount"))
        tape.type("x", in: spot("Note"))
        tape.backspace(in: spot("Note"))
        tape.backspace(in: spot("Note"))
        tape.key("⌘S", in: spot("Amount"))
        XCTAssertEqual(tape.actions.map(\.value), ["84.2", "⌘S"], "nothing is taken back from another field")
        XCTAssertEqual(tape.actions.map(\.did), [.type, .key])
    }

    func test_nothingTypedInAPasswordFieldIsHeld() {
        var tape = ShowTape()
        for letter in ["h", "u", "n", "t"] { tape.type(letter, in: spot("Password", secret: true)) }
        tape.key("⌘V", in: spot("Password", secret: true))
        XCTAssertEqual(tape.actions.map(\.did), [.secret], "said once")
        XCTAssertEqual(tape.actions[0].value + tape.actions[0].target, "")
        XCTAssertEqual(tape.status, .password)
        tape.type("a", in: spot("Name"))
        XCTAssertEqual(tape.status, .recording)
    }

    func test_aWindowThatIsLeftOutLeavesNoName() {
        var tape = ShowTape(exclude: ["com.test.diary"])
        tape.click(spot("Transfer", app: "Safari", title: "Example Bank"))
        tape.click(spot("A link", app: "Safari", title: ""))
        tape.type("dear diary", in: spot("Body", app: "Diary", title: "Monday"))
        XCTAssertEqual(tape.actions, [ShownAction(did: .hidden)])
        XCTAssertEqual(tape.status, .leftOut)
        tape.drag(spot("bill.pdf", app: "Finder", title: "Downloads"), to: spot("Vault", app: "Diary", title: "Monday"))
        XCTAssertEqual(tape.actions.last?.target, "bill.pdf")
        XCTAssertEqual(tape.actions.last?.value, "")
        tape.look(at: FrontWindow(app: "Finder", bundle: "com.apple.finder", title: ""))
        XCTAssertEqual(tape.status, .recording)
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
            return Data(#"{"recording":{"id":"r","name":"Bill","at":1795000000,"until":1795086400,"lines":[{"n":2,"app":"","window":"","text":"You typed something private. I didn't keep it.","private":true}],"plan":{"steps":[{"text":"Save [[file]]","how":"files","asks":false}],"inputs":[{"name":"file","value":"bill.pdf","changes":true}],"rules":""},"practice":"done","practice_session":"s1"},"learned":[{"skill":"bill","name":"Bill","at":1795000000,"steps":3,"changes":["month"]}],"max_minutes":10}"#.utf8)
        }
        let state = try await client.showing()
        let recording = try XCTUnwrap(state.recording)
        XCTAssertEqual(recording.practice, .done)
        XCTAssertEqual(recording.practiceSession, "s1")
        XCTAssertTrue(recording.lines[0].isPrivate)
        XCTAssertEqual(recording.plan, ShownPlan(steps: [ShownStep(text: "Save [[file]]", how: .files)], inputs: [ShownInput(name: "file", value: "bill.pdf", changes: true)]))
        XCTAssertEqual(state.learned.map(\.changes), [["month"]])
        let session = try await client.startShown(.run(skill: "bill", values: [:]))
        XCTAssertEqual(session, "s9")
    }
}
