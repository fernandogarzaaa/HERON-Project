import XCTest
import HeronCore
@testable import HeronUI

/// "Try again" sends the message it stands under, and nothing the owner has typed since goes with it or is lost.
@MainActor
final class ChatRetryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)
    private let failure = CoreEvent.Kind.error(message: "The model stopped.", code: nil, provider: nil, version: nil, login: nil, hint: nil)

    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private func make() async throws -> (PreviewCoreClient, ChatStore) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        try await client.acceptRiskNotice(version: 3)
        let chat = ChatStore(client: client, now: { self.now })
        chat.readAttachment = { SharedItem(kind: .document, name: $0.lastPathComponent, text: "words") }
        return (client, chat)
    }

    /// Sends what is in the box and ends the reply with `end`, once the core is free again.
    private func turn(_ chat: ChatStore, _ client: PreviewCoreClient, _ words: String, files: [String] = [], end: CoreEvent.Kind) async throws {
        chat.composer = words
        if !files.isEmpty { await chat.attach(files.map { URL(fileURLWithPath: "/tmp/\($0)") }) }
        let stream = client.events(since: nil)
        await chat.send()
        for await event in stream { if case .runEnd = event.kind { break } }
        chat.handle(CoreEvent(sessionID: chat.currentSessionID, runID: chat.currentRunID, kind: end))
        XCTAssertFalse(chat.isRunning)
    }

    private func failed(_ chat: ChatStore) throws -> ChatMessage.ID { try XCTUnwrap(chat.messages.first { $0.error != nil }?.id) }

    func test_tryAgainSendsItsOwnMessageWithItsFilesAndLeavesTheNewDraft() async throws {
        let (client, chat) = try await make()
        try await turn(chat, client, "Plan Monday", files: ["monday.txt"], end: failure)
        let session = chat.currentSessionID
        let other = try await client.addAgent(name: "Mango")
        chat.select(other)
        chat.composer = "New ideas"
        await chat.attach([URL(fileURLWithPath: "/tmp/ideas.txt")])
        await chat.retry(under: try failed(chat))
        XCTAssertEqual(client.sentMessages, ["Plan Monday", "Plan Monday"])
        XCTAssertEqual(client.lastAttachments.map(\.name), ["monday.txt"])
        XCTAssertEqual(client.lastSentAgent(), NamedAgent.defaultID, "it goes to the agent that failed, not the one picked since")
        XCTAssertEqual(chat.composer, "New ideas")
        XCTAssertEqual(chat.attachments.map(\.name), ["ideas.txt"])
        XCTAssertEqual(chat.currentSessionID, session)
    }

    func test_tryAgainOnAnOlderReplyDoesNotSendTheLatestMessage() async throws {
        let (client, chat) = try await make()
        try await turn(chat, client, "Plan Monday", end: failure)
        try await turn(chat, client, "What is on today?", end: .done(text: "Nothing.", title: nil))
        await chat.retry(under: try failed(chat))
        XCTAssertEqual(client.sentMessages, ["Plan Monday", "What is on today?", "Plan Monday"])
    }

    func test_tryAgainWaitsForTheReplyUnderWay() async throws {
        let (client, chat) = try await make()
        try await turn(chat, client, "Plan Monday", end: failure)
        let id = try failed(chat)
        chat.composer = "What is on today?"
        await chat.send()
        XCTAssertTrue(chat.isRunning)
        await chat.retry(under: id)
        XCTAssertEqual(client.sentMessages, ["Plan Monday", "What is on today?"])
        XCTAssertNil(chat.composerError)
    }

    /// The transcript keeps the names of the files, not the files. The message is not sent without them.
    func test_aMessageWhoseFilesAreGoneIsReviewedBeforeItIsSentAgain() async throws {
        let (client, chat) = try await make()
        let words = "Draft a reply to Maria"
        let stream = client.events(since: nil)
        _ = try await client.sendMessage(sessionID: "s", message: words + "\n\n[Shared: plan.md]\n[Shared: desk.png]", title: nil, agent: nil, attachments: [])
        for await event in stream { if case .approval = event.kind { break } }
        client.simulateCoreRestart()
        await chat.open(id: "s")
        chat.composer = "New ideas"
        await chat.retry(under: try failed(chat))
        XCTAssertEqual(client.sentMessages.count, 1)
        XCTAssertEqual(chat.composer, "New ideas")
        XCTAssertEqual(chat.composerError?.title, "The files that went with that message aren't here any more")
        chat.composer = ""
        await chat.retry(under: try failed(chat))
        XCTAssertEqual(client.sentMessages.count, 1)
        XCTAssertEqual(chat.composer, words, "an empty box takes the words, for the owner to add the files")
    }

    /// A prompt the app sent failed to go out. Its card sends that prompt, not what is typed in the box.
    func test_tryAgainAfterAPromptThatDidNotGoOutSendsThePrompt() async throws {
        let (client, chat) = try await make()
        client.failSends(with: .failed("The core is busy."))
        chat.composer = "New ideas"
        await chat.send("Prep my day.", title: "Prep")
        client.failSends(with: nil)
        await chat.retry()
        XCTAssertEqual(client.sentMessages, ["Prep my day.", "Prep my day."])
        XCTAssertEqual(chat.composer, "New ideas")
        XCTAssertNil(chat.composerError)
    }

    // MARK: The project

    private actor Projects {
        private(set) var binds: [String] = []
        private var bound: [String: Int] = [:]
        private var plan: [Bool]
        let keepsFailed: Bool
        init(failing plan: [Bool], keepsFailed: Bool = false) { self.plan = plan; self.keepsFailed = keepsFailed }
        func answer(_ request: IntelligenceRequest) throws -> Data? {
            switch request {
            case let .bindProject(session, project):
                binds.append("\(session)=\(project.map(String.init) ?? "none")")
                let fails = plan.isEmpty ? false : plan.removeFirst()
                if !fails || keepsFailed { bound[session] = project }
                if fails { throw CoreError.failed("The connection was lost.") }
                return Data(#"{"project_id":\#(project.map(String.init) ?? "null")}"#.utf8)
            case .sessionProject(let session): return Data(#"{"project_id":\#(bound[session].map(String.init) ?? "null")}"#.utf8)
            default: return nil
            }
        }
    }

    private func copyChat(_ projects: Projects) async throws -> (PreviewCoreClient, ChatStore, () -> Int) {
        let (client, chat) = try await make()
        client.interceptIntelligence { try await projects.answer($0) }
        var copies = 0
        chat.startInCopy = { _ in copies += 1; client.seedSession(id: "copy", title: "Copy", origin: "user", messages: 0); return "copy" }
        await chat.selectProject(7)
        chat.composer = "Use our project constraints."
        return (client, chat, { copies })
    }

    func test_aCopyIsNeverUsedBeforeItHasTheChosenProject() async throws {
        let projects = Projects(failing: [true, true])
        let (client, chat, copies) = try await copyChat(projects)
        for _ in 0..<2 {
            await (chat.composerError == nil ? chat.send() : chat.retry())
            XCTAssertEqual(client.sentMessages, [])
            XCTAssertEqual(chat.composerError?.title, "The connection was lost.")
            XCTAssertEqual(chat.composer, "Use our project constraints.")
            XCTAssertEqual(chat.projectID, 7)
        }
        await chat.retry()
        XCTAssertEqual(client.sentMessages, ["Use our project constraints."])
        XCTAssertEqual(copies(), 1)
        XCTAssertEqual(chat.currentSessionID, "copy")
        let binds = await projects.binds
        XCTAssertEqual(binds, ["copy=7", "copy=7", "copy=7"])
    }

    func test_aProjectWhoseAnswerWasLostIsNotSetTwice() async throws {
        let projects = Projects(failing: [true], keepsFailed: true)
        let (client, chat, copies) = try await copyChat(projects)
        await chat.send()
        XCTAssertEqual(client.sentMessages, [])
        await chat.retry()
        XCTAssertEqual(client.sentMessages, ["Use our project constraints."])
        XCTAssertEqual(copies(), 1)
        let binds = await projects.binds
        XCTAssertEqual(binds, ["copy=7"])
    }

    /// The owner looked at another conversation in between. The copy still gets its project first.
    func test_aCopyWithoutItsProjectStillGetsItAfterReopening() async throws {
        let projects = Projects(failing: [true])
        let (client, chat, _) = try await copyChat(projects)
        await chat.send()
        client.seedSession(id: "other", title: "Other", origin: "user")
        await chat.open(id: "other")
        XCTAssertNil(chat.projectID)
        await chat.open(id: "copy")
        XCTAssertEqual(chat.projectID, 7)
        await chat.send()
        XCTAssertEqual(client.sentMessages, ["Use our project constraints."])
        let binds = await projects.binds
        XCTAssertEqual(binds, ["copy=7", "copy=7"])
    }

    func test_aSlowProjectChangeDoesNotRelabelAnotherConversation() async throws {
        let (client, chat) = try await make()
        for id in ["a", "b"] { client.seedSession(id: id, title: id, origin: "user", messages: 0) }
        await chat.open(id: "a")
        let gate = Gate()
        client.interceptIntelligence { request in
            switch request {
            case .bindProject: await gate.wait(); return Data(#"{"project_id":7}"#.utf8)
            case .sessionProject: return Data(#"{"project_id":9}"#.utf8)
            default: return nil
            }
        }
        chat.composer = "Hello"
        let change = Task { await chat.selectProject(7) }
        await gate.reached()
        XCTAssertFalse(chat.canSend, "nothing goes out while the project is being set")
        await chat.open(id: "b")
        XCTAssertEqual(chat.projectID, 9)
        await gate.open()
        await change.value
        XCTAssertEqual(chat.projectID, 9)
        XCTAssertNil(chat.projectError)
        XCTAssertTrue(chat.canSend)
    }

    // MARK: Waiting messages

    func test_aWaitingMessageTakenBackWhileAnotherChatOpensIsThereOnReturn() async throws {
        let (client, chat) = try await make()
        client.seedBusySession(id: "a")
        client.seedSession(id: "b", title: "b", origin: "user")
        await chat.open(id: "a")
        chat.composer = "Use blue"
        await chat.send()
        let kept = try XCTUnwrap(chat.waiting.first)
        client.runBeforeWaitingReturns { await chat.open(id: "b") }
        await chat.editWaiting(kept)
        XCTAssertEqual(chat.currentSessionID, "b")
        XCTAssertEqual(chat.composer, "")
        await chat.open(id: "a")
        XCTAssertEqual(chat.composer, "Use blue")
        await chat.open(id: "b")
        chat.composer = ""
        await chat.open(id: "a")
        XCTAssertEqual(chat.composer, "", "it comes back once")
    }
}

/// Holds an answer until the test lets it go.
actor Gate {
    private var isOpen = false
    private var arrived = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var watching: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        arrived = true
        watching.forEach { $0.resume() }
        watching = []
        if isOpen { return }
        await withCheckedContinuation { held.append($0) }
    }

    /// Returns once something waits here.
    func reached() async {
        if arrived { return }
        await withCheckedContinuation { watching.append($0) }
    }

    func open() {
        isOpen = true
        held.forEach { $0.resume() }
        held = []
    }
}
