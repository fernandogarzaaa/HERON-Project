import XCTest
import HeronCore
@testable import HeronUI

/// Heron stopped to ask something while the owner looks elsewhere.
@MainActor
final class QuestionNoticesTests: XCTestCase {
    private final class Recorder: NotificationPosting {
        var posts: [OwnerNote] = []
        var shown: [String] = []
        func post(_ note: OwnerNote) { posts.append(note); shown.append(note.identifier) }
        func withdraw(_ identifier: String) { shown.removeAll { $0 == identifier } }
    }

    private let recorder = Recorder()
    private var seesHeron = false

    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private func makeModel(_ client: PreviewCoreClient = PreviewCoreClient()) -> AppModel {
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam",
                             notifier: recorder, questionGrace: .zero)
        model.ownerSeesHeron = { [unowned self] in self.seesHeron }
        model.selection = .today
        return model
    }

    /// Past the setup, which shows a question by itself.
    private func makeReadyModel() async throws -> AppModel {
        let client = PreviewCoreClient()
        try await client.setOnboarded()
        let model = makeModel(client)
        await model.bootstrap()
        model.stopEvents()
        model.selection = .today
        recorder.posts = []
        return model
    }

    private func question(_ id: String = "q1", asker: String? = "Willow", quiet: Bool = false) -> ApprovalRequest {
        ApprovalRequest(id: id, tool: "shell", summary: "rm secret-plan.txt", risk: "exec", detail: "rm secret-plan.txt", alwaysRule: nil, canAlways: false,
                        canSession: false, tainted: false, outsideSource: nil, reason: nil, sessionID: "s", asker: asker, quiet: quiet)
    }

    private func ask(_ model: AppModel, _ request: ApprovalRequest) { send(model, .approval(request)) }
    private func send(_ model: AppModel, _ kind: CoreEvent.Kind) { model.route(CoreEvent(seq: 0, sessionID: "s", runID: "r", kind: kind)) }

    /// Lets the notices that wait out their moment go out.
    private func settle(until done: () -> Bool = { false }) async {
        for _ in 0..<30 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func test_aQuestionIsToldOnceWithoutWhatItIsAbout() async throws {
        let model = makeModel()
        ask(model, question())
        ask(model, question())
        await settle()
        XCTAssertEqual(recorder.posts.count, 1)
        let note = try XCTUnwrap(recorder.posts.first)
        XCTAssertEqual(note.title, "Willow needs your answer")
        XCTAssertEqual(note.question, "q1")
        XCTAssertFalse(note.quiet)
        XCTAssertFalse((note.title + note.body).contains("secret"), "others may see the screen")
    }

    func test_quietHoursTakeTheSoundAway() async {
        let model = makeModel()
        ask(model, question(quiet: true))
        await settle { !recorder.posts.isEmpty }
        XCTAssertEqual(recorder.posts.map(\.quiet), [true])
    }

    func test_nothingIsToldWhileHeronIsInFrontOrAfterAQuickAnswer() async {
        let model = makeModel()
        seesHeron = true
        ask(model, question())
        await settle()
        seesHeron = false
        ask(model, question("q2"))
        send(model, .approvalResolved(id: "q2", decision: "once"))
        await settle()
        XCTAssertEqual(recorder.posts, [])
    }

    func test_anAnswerTakesTheNotificationBack() async {
        let model = makeModel()
        ask(model, question())
        await settle { !recorder.posts.isEmpty }
        XCTAssertEqual(recorder.shown.count, 1)
        send(model, .approvalResolved(id: "q1", decision: "once"))
        XCTAssertEqual(recorder.shown, [])
    }

    func test_aQuestionNobodyAnsweredIsNotToldAgainAndLeadsToTheInbox() async throws {
        let model = try await makeReadyModel()
        ask(model, question())
        await settle { !recorder.posts.isEmpty }
        send(model, .approvalParked(id: "q1", parkedID: 1))
        XCTAssertEqual(recorder.posts.count, 1)
        XCTAssertEqual(recorder.shown.count, 1, "it still waits")
        await model.openQuestion("q1")
        XCTAssertEqual(model.selection, .inbox)
        XCTAssertEqual(model.inbox.selection, .parked(1))
    }

    func test_oneThatWasOnScreenIsToldWhenItIsPutAsideAfterTheOwnerLeft() async {
        let model = makeModel()
        seesHeron = true
        ask(model, question())
        await settle()
        seesHeron = false
        send(model, .approvalParked(id: "q1", parkedID: 1))
        XCTAssertEqual(recorder.posts.count, 1)
        XCTAssertTrue(recorder.posts.first?.body.contains("Inbox") == true)
    }

    func test_aClickOpensThatQuestion() async throws {
        let model = try await makeReadyModel()
        ask(model, question())
        ask(model, question("q2"))
        await model.openQuestion("q2")
        XCTAssertEqual(model.selection, .inbox)
        XCTAssertEqual(model.inbox.selection, .live("q2"))
        await model.openQuestion("answered-long-ago")
        XCTAssertEqual(model.selection, .inbox)
    }

    func test_aJobThatWaitsKeepsOneNotificationThatOpensItsStep() async throws {
        let model = try await makeReadyModel()
        for _ in 0..<2 { send(model, .notification(title: "Weekly is waiting for your yes", body: "", parked: 1)) }
        XCTAssertEqual(Set(recorder.shown), ["heron.question.parked-1"], "the later one replaces the earlier")
        await model.openQuestion("parked-1")
        XCTAssertEqual(model.inbox.selection, .parked(1))
        model.questions?.parkedEnded(1)
        XCTAssertEqual(recorder.shown, [])
    }

    func test_afterMissedEventsAnAnsweredQuestionIsTakenBack() async {
        let model = makeModel()
        ask(model, question())
        await settle { !recorder.posts.isEmpty }
        // The core waits on nothing any more.
        await model.resynchronize()
        XCTAssertEqual(recorder.shown, [])
    }

    func test_aStepFromAChatSpeaksOfTheChatAndOneFromAJobOfTheJob() {
        var step = ParkedApproval(id: 1, timestamp: Date(timeIntervalSince1970: 0), sessionID: "s", tool: "shell", summary: "x", detail: "", risk: "exec",
                                  tainted: false, origin: "user", status: "new", chat: "Plan the trip")
        XCTAssertEqual(ParkedCopy.from(step), "From the chat “Plan the trip”")
        XCTAssertTrue(ParkedCopy.why(step).contains("in the chat “Plan the trip”"))
        XCTAssertEqual(ParkedCopy.openTitle(step), "Open “Plan the trip”")
        XCTAssertFalse(ParkedCopy.footer(step).contains("job"))
        step.chat = ""
        XCTAssertEqual(ParkedCopy.openTitle(step), "Open the chat")
        (step.chat, step.origin) = (nil, "Weekly report")
        XCTAssertEqual(ParkedCopy.from(step), "From “Weekly report”")
        XCTAssertTrue(ParkedCopy.footer(step).contains("job"))
    }
}
