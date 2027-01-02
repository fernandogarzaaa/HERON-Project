import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// The guide from an app just opened to a first finished job.
@MainActor
final class FirstRunGuideTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private let now = Date(timeIntervalSince1970: 1_763_460_000)

    private func makeModel(accepted: Bool = true) async throws -> (AppModel, PreviewCoreClient, UserDefaults) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        if accepted { try await client.acceptRiskNotice(version: 3) }
        let defaults = TestDefaults.make()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: defaults), userFirstName: "Sam", now: { self.now })
        return (model, client, defaults)
    }

    /// Starts the job, answers its question with `decision`, and reads the result, as the guide's view does.
    private func play(_ job: FirstJobStore, _ client: PreviewCoreClient, _ decision: ApprovalDecision, start: () async -> Void) async {
        let stream = client.events(since: nil)
        await start()
        for await event in stream {
            job.chat.handle(event)
            if case .approval = event.kind { await job.answer(decision) }
            if case .runEnd = event.kind { break }
        }
        await job.settle()
    }

    // MARK: Steps

    func testSettingsRestoresTheMainSceneAtTheRequestedDestination() async throws {
        let (model, client, _) = try await makeModel()
        await model.finishFirstRun(opening: .chat)
        XCTAssertFalse(model.showsSetup)
        let other = try await client.addAgent(name: "Mango")
        model.chat.select(other)
        model.selection = .inbox
        var opened: [String] = []
        var destinations: [Destination] = []
        func open(_ id: String) {
            opened.append(id)
            destinations.append(model.selection)
        }
        SettingsMainAction.sessions.perform(on: model, existing: { nil }, open: open)
        XCTAssertEqual(opened, ["main"])
        XCTAssertEqual(destinations, [.sessions])
        SettingsMainAction.questions.perform(on: model, existing: { nil }, open: open)
        XCTAssertEqual(opened, ["main", "main"])
        XCTAssertEqual(destinations, [.sessions, .chat])
        XCTAssertEqual(model.chat.selectedAgentID, NamedAgent.defaultID)
        XCTAssertTrue(model.chat.composer.contains("Ask me a few questions"))
    }

    func testTheGuideEndsWithAJobAndLeavesTheRestForLater() {
        XCTAssertEqual(FirstRunStore.Step.allCases.map(\.title),
                       ["Say hello", "Read the risks", "Connect an AI", "Your first job", "What's next"])
        XCTAssertEqual(NextStep.allCases, [.sources, .phone, .look, .team])
    }

    func testTheNameIsUsedOnTodayAndRememberedOnce() async throws {
        let (model, client, defaults) = try await makeModel(accepted: false)
        await model.bootstrap()
        model.stopEvents()
        XCTAssertEqual(model.firstRun.ownerName, "Sam", "the Mac's own first name is filled in")
        model.firstRun.ownerName = " Robin "
        model.keepOwnerName()
        model.firstRun.continueFromHello()
        XCTAssertEqual(model.today.userFirstName, "Robin")
        XCTAssertEqual(DisplayPreferences(defaults: defaults).ownerName, "Robin")
        let before = try await client.memories(query: nil).count
        model.firstRun.accepted = true
        await model.firstRun.accept()
        let memories = try await client.memories(query: nil)
        XCTAssertEqual(memories.count, before + 1)
        XCTAssertTrue(memories.contains { $0.content == "The user's name is Robin." && $0.kind == "profile" })

        await model.runSetupAgain()
        await model.firstRun.accept()
        let after = try await client.memories(query: nil).count
        XCTAssertEqual(after, before + 1, "a name Heron knows is not saved again")
    }

    // MARK: The main bot's name

    func testTheMainBotStartsAsHeronAndAPickedNameIsSaved() async throws {
        let (model, client, _) = try await makeModel(accepted: false)
        await model.bootstrap()
        model.stopEvents()
        XCTAssertEqual(model.firstRun.botName, "Heron", "the field starts with the name the bot has, so Continue alone keeps it")
        XCTAssertNil(model.firstRun.botNameToSave)

        model.firstRun.botName = "Pip"
        XCTAssertEqual(model.firstRun.botNameShown, "Pip")
        let kept = await model.keepBotName()
        XCTAssertTrue(kept)
        model.firstRun.continueFromHello()
        XCTAssertEqual(model.firstRun.step, .risks)
        let persona = try await client.persona()
        XCTAssertEqual(persona.name, "Pip")
        XCTAssertEqual(persona.text, "Warm, brief and practical.", "only the name changes")
        XCTAssertEqual(model.agentName, "Pip", "the name shows wherever the app says the bot's name")
    }

    func testMenuBarAndSessionPickerUseTheMainNameAfterSelectingAnotherBot() async throws {
        let (model, client, _) = try await makeModel()
        let other = try await client.addAgent(name: "Mango")
        model.firstRun.botName = "Pip"
        let kept = await model.keepBotName()
        XCTAssertTrue(kept)
        model.chat.select(other)
        let icon = MenuBarIcon.image(waiting: true, link: .listening, agentName: model.agentName)
        XCTAssertEqual(icon.accessibilityDescription, "Pip, waiting for you, Agent Link listening")
        XCTAssertEqual(InheritView(model: model).mainModelTitle, "Pip's model")
    }

    func testTeamNoticesKeepTheMainNameWhenTheRosterIsUnavailable() async throws {
        let (model, client, _) = try await makeModel()
        model.firstRun.botName = "Pip *[QA]*"
        let kept = await model.keepBotName()
        XCTAssertTrue(kept)
        client.seedTeamChat(id: "t")
        let chat = model.chat
        await chat.open(id: "t")
        XCTAssertNil(chat.team)
        XCTAssertEqual(chat.composerPlaceholder, "Message the team, or @name")
        XCTAssertEqual(chat.replyAgentName, "the team")
        XCTAssertFalse(chat.acceptsTextRequest)
        let body = "Heron restarted. **Heron** stays here."
        let text = "**Heron**\n\n" + body
        let saved = ChatMessage(id: "history", role: .assistant, text: text, steps: [], finished: true, error: nil)
        XCTAssertEqual(chat.teamNotice(for: saved)?.name, "Pip *[QA]*")
        XCTAssertEqual(chat.teamNotice(for: saved)?.body, body)
        let member = "**Heron** · builder\n\nUpdate\n\n"
        chat.handle(CoreEvent(seq: 1, sessionID: "t", runID: "r", kind: .text(member)))
        chat.handle(CoreEvent(seq: 2, sessionID: "t", runID: "r", kind: .teamTasks))
        chat.handle(CoreEvent(seq: 3, sessionID: "t", runID: "r", kind: .text(text)))
        let last = try XCTUnwrap(chat.messages.last)
        XCTAssertEqual(chat.teamNotice(for: last)?.memberPost, member)
        XCTAssertEqual(chat.teamNotice(for: last)?.name, "Pip *[QA]*")
        XCTAssertEqual(last.text, member + text)
        client.seedSession(id: "personal", title: "Notes", origin: "user")
        await chat.open(id: "personal")
        XCTAssertNil(chat.teamNotice(for: saved))
        XCTAssertEqual(chat.replyAgentName, "Pip *[QA]*")
    }

    func testOnlyTeamNoticeHeadingsUseTheLiteralMainName() async throws {
        let (model, client, _) = try await makeModel()
        model.firstRun.botName = "Pip *[QA]*"
        let kept = await model.keepBotName()
        XCTAssertTrue(kept)
        client.interceptTeams { _ in
            Data(#"{"session_id":"t","title":"Team","status":"working","busy":true,"turn":0,"turn_text":"**Heron** · builder\n\nQuoted:\n\n","seq":7,"members":[],"tasks":[]}"#.utf8)
        }
        client.seedTeamChat(id: "t")
        let chat = model.chat
        await chat.open(id: "t")
        let body = "Heron is the app. **Heron** stays in this line.\n\n"
        let notice = "**Heron**\n\n" + body
        let saved = ChatMessage(id: "history", role: .assistant, text: notice, steps: [], finished: true, error: nil)
        XCTAssertEqual(chat.teamNotice(for: saved)?.name, "Pip *[QA]*")
        XCTAssertEqual(chat.teamNotice(for: saved)?.body, body)
        chat.handle(CoreEvent(seq: 8, sessionID: "t", runID: "r", kind: .text(notice)))
        let quoted = try XCTUnwrap(chat.messages.last)
        XCTAssertNil(chat.teamNotice(for: quoted))
        chat.handle(CoreEvent(seq: 9, sessionID: "t", runID: "r", kind: .teamTasks))
        chat.handle(CoreEvent(seq: 10, sessionID: "t", runID: "r", kind: .text(notice)))
        let message = try XCTUnwrap(chat.messages.last)
        let post = try XCTUnwrap(chat.teamNotice(for: message))
        XCTAssertEqual(post.name, "Pip *[QA]*")
        XCTAssertEqual(post.body, body)
        XCTAssertEqual(post.memberPost, "**Heron** · builder\n\nQuoted:\n\n" + notice)
        XCTAssertEqual(message.text, quoted.text + notice)
        chat.handle(CoreEvent(seq: 11, sessionID: "t", runID: "r", kind: .teamMessage(notice)))
        let user = try XCTUnwrap(chat.messages.last(where: { $0.role == .user }))
        XCTAssertEqual(user.text, notice)
        XCTAssertNil(chat.teamNotice(for: user))
        chat.startNewConversation()
        XCTAssertNil(chat.teamNotice(for: message))
    }

    func testAnEmptyBotNameKeepsTheSavedOneAndALongOneIsRefused() async throws {
        let (model, client, _) = try await makeModel(accepted: false)
        await model.bootstrap()
        model.stopEvents()
        _ = try await client.setPersona(name: "Mochi", text: nil)
        await model.persona.load()
        await model.runSetupAgain()
        XCTAssertEqual(model.firstRun.botName, "Mochi", "running setup again starts from the saved name")

        model.firstRun.botName = "   "
        let keptEmpty = await model.keepBotName()
        XCTAssertTrue(keptEmpty)
        XCTAssertEqual(model.firstRun.botName, "Mochi")
        var persona = try await client.persona()
        XCTAssertEqual(persona.name, "Mochi")

        model.firstRun.botName = String(repeating: "a", count: 41)
        let keptLong = await model.keepBotName()
        XCTAssertFalse(keptLong)
        XCTAssertNotNil(model.firstRun.botNameProblem)
        persona = try await client.persona()
        XCTAssertEqual(persona.name, "Mochi")
    }

    func testSetupAndSettingsCountUnicodeScalarsAndRecoverFromARejectedName() async throws {
        let (model, client, _) = try await makeModel()
        await model.persona.load()
        let accent = "e\u{301}"
        for invalid in [String(repeating: accent, count: 21), "Pi\u{200B}p", "A\u{202E}B", "A\nB"] {
            model.firstRun.botName = invalid
            let kept = await model.keepBotName()
            XCTAssertFalse(kept)
            XCTAssertNotNil(model.firstRun.botNameProblem)
            model.persona.draftName = invalid
            XCTAssertFalse(model.persona.canSave)
        }
        let limit = String(repeating: accent, count: 20)
        model.firstRun.botName = " \(limit) "
        let kept = await model.keepBotName()
        XCTAssertTrue(kept)
        XCTAssertNil(model.firstRun.botNameProblem)
        XCTAssertEqual(model.agentName, limit)
        _ = try await client.addAgent(name: "Mango")
        model.persona.draftName = "mAnGo"
        model.persona.draftText = "Use short sentences."
        let rejected = await model.persona.save()
        XCTAssertFalse(rejected)
        XCTAssertNotNil(model.persona.loadState.failureText)
        XCTAssertFalse(model.persona.saved)
        let previous = try await client.persona()
        XCTAssertEqual(previous.name, limit)
        XCTAssertEqual(previous.text, "Warm, brief and practical.")
        model.persona.draftName = "  Pip  "
        let saved = await model.persona.save()
        XCTAssertTrue(saved)
        XCTAssertTrue(model.persona.saved)
        XCTAssertEqual(model.persona.loadState, .loaded)
        XCTAssertEqual(model.persona.persona?.text, "Use short sentences.")
        XCTAssertEqual(model.chat.composerPlaceholder, "Ask Pip anything")
        XCTAssertEqual(model.agents.agents.first?.name, "Pip")
    }

    func testTheFirstJobAndTodayUseTheMainBotAfterSelectingAnotherAgent() async throws {
        let (model, client, _) = try await makeModel()
        let other = try await client.addAgent(name: "Mango")
        model.firstRun.botName = "Pip"
        let kept = await model.keepBotName()
        XCTAssertTrue(kept)
        XCTAssertEqual(model.chat.selectedAgentName, "Pip")
        XCTAssertEqual(model.agents.agents.first?.name, "Pip")
        model.chat.select(other)
        model.firstJob.words = "Hello"
        await play(model.firstJob, client, .deny) {
            await model.firstJob.startOwn()
            XCTAssertEqual(client.lastSentAgent(), "heron")
            XCTAssertEqual(model.chat.selectedAgentName, "Pip")
            XCTAssertEqual(model.chat.composerPlaceholder, "Add something while Pip works")
            XCTAssertEqual(model.chat.runStatusLine, "Thinking. Esc stops Pip.")
            XCTAssertFalse(model.firstJob.canStart)
            model.chat.select(other)
            XCTAssertEqual(model.chat.composerPlaceholder, "Add something while Pip works", "the first reply is still from the main bot")
        }
        await model.ask("Plan today")
        XCTAssertEqual(client.lastSentAgent(), "heron")
        XCTAssertEqual(model.chat.selectedAgentName, "Pip")
    }

    func testOfficeChangesRefreshNamesAndKeepUnsavedSettingsAndAgentDrafts() async throws {
        let (model, client, _) = try await makeModel()
        let other = try await client.addAgent(name: "Mango")
        await model.persona.load()
        await model.agents.load()
        model.chat.select(other)
        model.persona.draftName = "My draft"
        model.persona.draftText = "Keep this."
        model.firstRun.botName = "Unsaved"
        model.agents.noteNameTyped("Custom")
        model.agents.beginEdit(other, desktop: .ask)
        model.agents.draftInstructions = "Finish this later."
        _ = try await client.setPersona(name: "Sunny", text: nil)
        _ = try await client.addAgent(name: "Fern")
        model.route(CoreEvent(kind: .officeChanged))
        for _ in 0..<500 {
            if model.agentName == "Sunny", model.agents.agents.count == 3 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(model.agentName, "Sunny")
        XCTAssertEqual(model.agents.agents.map(\.name), ["Sunny", "Mango", "Fern"])
        XCTAssertEqual(model.chat.selectedAgentName, "Mango")
        XCTAssertEqual(model.persona.draftName, "My draft")
        XCTAssertEqual(model.persona.draftText, "Keep this.")
        XCTAssertEqual(model.firstRun.botName, "Unsaved")
        XCTAssertEqual(model.firstRun.savedBotName, "Sunny")
        XCTAssertEqual(model.agents.newName, "Custom")
        XCTAssertEqual(model.agents.draftInstructions, "Finish this later.")
        try await client.archiveAgent(id: other.id)
        model.route(CoreEvent(kind: .officeChanged))
        for _ in 0..<500 {
            if model.chat.selectedAgentID == "heron" { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(model.chat.selectedAgentName, "Sunny")
        XCTAssertEqual(model.chat.composerPlaceholder, "Ask Sunny anything")
    }

    func testSomeoneAlreadySetUpKeepsTheirBotName() async throws {
        let (model, client, _) = try await makeModel()
        _ = try await client.setPersona(name: "Sunny", text: nil)
        try await client.setOnboarded()
        await model.bootstrap()
        model.stopEvents()
        XCTAssertFalse(model.needsFirstRun)
        let persona = try await client.persona()
        XCTAssertEqual(persona.name, "Sunny", "the guide does not come back, and the name stays")
        XCTAssertEqual(model.agentName, "Sunny")
        XCTAssertEqual(model.chat.composerPlaceholder, "Ask Sunny anything")
    }

    func testOnceTheJobIsDoneOrSkippedTheGuideDoesNotStartAgain() async throws {
        let (model, client, _) = try await makeModel()
        await model.firstRun.continueToNext()
        XCTAssertEqual(model.firstRun.step, .next)
        let onboarded = try await client.state().onboarded
        XCTAssertTrue(onboarded, "closing the window now is fine")
    }

    // MARK: An API key

    private static func answerKeys(_ client: PreviewCoreClient, main: Bool = true) {
        client.interceptTeams { request in
            switch request {
            case .accounts:
                Data(#"{"accounts":[],"presets":[{"id":"openai","name":"OpenAI","provider":"http","base_url":"https://api.openai.com/v1","key_page":"https://platform.openai.com/api-keys","key_starts":["sk-proj-"]}],"clis":[]}"#.utf8)
            case .connectKey("sk-proj-1", provider: "openai", model: ""):
                Data(#"{"account":{"id":"n","name":"ChatGPT","provider":"http","provider_name":"OpenAI","model":"two","has_key":true,"cli":false},"models":["two"],"main":\#(main)}"#.utf8)
            case .connectKey: throw CoreError.failed("That does not look like an API key.")
            default: nil
            }
        }
    }

    func testAKeyThatWorksOpensTheWayToTheFirstJob() async throws {
        for main in [true, false] {
            let (model, client, _) = try await makeModel()
            Self.answerKeys(client, main: main)
            await model.teams.load()
            XCTAssertFalse(model.hasWorkingKey)
            model.teams.key = "wrong"
            await model.teams.connectKey()
            XCTAssertFalse(model.hasWorkingKey)
            XCTAssertNotNil(model.teams.keyError)
            model.teams.key = "sk-proj-1"
            await model.teams.connectKey()
            XCTAssertTrue(model.hasWorkingKey, "also when Heron goes on with an app it already uses")
            model.firstRun.continueWithKey()
            XCTAssertEqual(model.firstRun.step, .job)
        }
    }

    // MARK: The first job

    func testAJobThatSavesAFileIsTheFirstCatch() async throws {
        let (model, client, _) = try await makeModel()
        let job = model.firstJob
        XCTAssertEqual(job.phase, .choosing)
        XCTAssertFalse(job.canStart)
        job.pick(.week)
        XCTAssertEqual(job.phase, .telling)
        XCTAssertFalse(job.canStart, "Heron has to know what is on")
        job.words = "Dentist on Tuesday"
        XCTAssertTrue(job.canStart)
        await play(job, client, .once) { await job.start() }
        XCTAssertEqual(job.phase, .caught)
        XCTAssertEqual(job.files.map(\.path), ["northwind-reply.md"])
        XCTAssertEqual(CaughtFile.text(of: try XCTUnwrap(job.files.first)),
                       "# Reply to Northwind\nThank you, Maria.\nWould Thursday at 14:00 suit you?")
        let sent = try XCTUnwrap(job.chat.messages.first?.text)
        XCTAssertTrue(sent.contains("Dentist on Tuesday"))
        XCTAssertTrue(sent.contains("my-week.md"))
    }

    func testSayingNoSavesNothingAndIsNoCatch() async throws {
        let (model, client, _) = try await makeModel()
        let job = model.firstJob
        job.pick(.draft)
        job.words = "Ask my landlord to fix the heating"
        await play(job, client, .deny) { await job.start() }
        XCTAssertEqual(job.phase, .refused)
        XCTAssertTrue(job.files.isEmpty)
        job.changeWords()
        XCTAssertEqual(job.phase, .telling)
        XCTAssertEqual(job.words, "Ask my landlord to fix the heating", "nothing is typed twice")
    }

    func testAJobThatFailsSaysWhyAndCanBeTriedAgain() async throws {
        let (model, client, _) = try await makeModel()
        let job = model.firstJob
        job.words = "Please fail"
        await play(job, client, .once) { await job.startOwn() }
        guard case .failed(let card) = job.phase else { return XCTFail("\(job.phase)") }
        XCTAssertFalse(card.title.isEmpty)
        job.changeWords()
        XCTAssertTrue(job.canStart)
    }

    func testAMessageThatCannotBeSentIsAFailureToo() async throws {
        let (model, client, _) = try await makeModel()
        client.failSends(with: .failed("No network"))
        model.firstJob.pick(.week)
        model.firstJob.words = "Gym"
        await model.firstJob.start()
        guard case .failed = model.firstJob.phase else { return XCTFail("\(model.firstJob.phase)") }
    }

    func testStoppingGoesBackToTheQuestion() async throws {
        let (model, client, _) = try await makeModel()
        let job = model.firstJob
        job.pick(.week)
        job.words = "Gym"
        let stream = client.events(since: nil)
        await job.start()
        XCTAssertEqual(job.phase, .working)
        for await event in stream {
            job.chat.handle(event)
            if case .approval = event.kind { await job.stop() }
            if case .runEnd = event.kind { break }
        }
        await job.settle()
        XCTAssertEqual(job.phase, .telling)
        XCTAssertEqual(job.words, "Gym")
    }

    func testTheFolderJobAsksToTouchNothing() {
        let prompt = FirstJobIdea.folder.prompt("/Users/sam/Downloads")
        XCTAssertTrue(prompt.contains("/Users/sam/Downloads"))
        XCTAssertTrue(prompt.contains("Don't open, move, rename or delete anything"))
    }

    /// The app routes events by the page that is open, and the guide is not a page: its question must not land in the Inbox.
    func testTheQuestionOfTheFirstJobShowsInTheGuide() async throws {
        let (model, client, _) = try await makeModel()
        XCTAssertTrue(model.showsSetup)
        XCTAssertEqual(model.selection, .today)
        model.firstJob.pick(.week)
        model.firstJob.words = "Gym"
        let stream = client.events(since: nil)
        await model.firstJob.start()
        var asked = false
        for await event in stream {
            model.route(event)
            if case .approval = event.kind {
                asked = model.chat.liveApproval != nil
                XCTAssertTrue(model.approvals.live.isEmpty)
                await model.firstJob.answer(.once)
            }
            if case .runEnd = event.kind { break }
        }
        await model.firstJob.settle()
        XCTAssertTrue(asked)
        XCTAssertEqual(model.firstJob.phase, .caught)
    }

    // MARK: Finding the way

    func testTheWayAroundShowsOnceAfterTheGuide() async throws {
        let (model, _, defaults) = try await makeModel()
        await model.finishFirstRun()
        XCTAssertTrue(model.showsWayAround)
        XCTAssertTrue(DisplayPreferences(defaults: defaults).sawWayAround)
        model.showsWayAround = false
        await model.finishFirstRun()
        XCTAssertFalse(model.showsWayAround, "once is enough; the Help menu has it")
        XCTAssertTrue(Place.allCases.allSatisfy { place in place.pages.dropFirst().allSatisfy { WayAroundView.about(place).contains($0.title) } }, "every page is named with its place")
    }

    func testAskingOnTodayOpensANewConversationWithTheWords() async throws {
        let (model, _, _) = try await makeModel()
        await model.ask("What is on today?")
        XCTAssertEqual(model.selection, .chat)
        XCTAssertEqual(model.chat.messages.first?.text, "What is on today?")
        XCTAssertEqual(model.chat.composer, "")
    }

    func testADraftInChatOutlivesWhatOtherPagesStart() async throws {
        let (model, client, _) = try await makeModel()
        model.chat.composer = "Dear Maria,"
        await model.ask("What is on today?")
        XCTAssertEqual(client.sentMessages, ["What is on today?"])
        XCTAssertEqual(model.chat.composer, "Dear Maria,")
        await model.prepMyDay()
        XCTAssertEqual(client.sentMessages, ["What is on today?", TodayStore.prepPrompt])
        XCTAssertEqual(model.chat.composer, "Dear Maria,")
        model.newConversation()
        XCTAssertEqual(model.chat.composer, "Dear Maria,")
        model.newSchedule()
        XCTAssertEqual(model.chat.composer, "Dear Maria,")
    }

    func testFilesInChatOutliveWhatOtherPagesStart() async throws {
        let (model, client, _) = try await makeModel()
        let file = SharedItem(kind: .document, name: "lease.txt", text: "Lease")
        model.chat.composer = "Dear Maria,"
        model.chat.share([file])
        model.newConversation()
        XCTAssertEqual(model.chat.attachments, [file])
        await model.ask("What is on today?")
        XCTAssertEqual(client.sentMessages, ["What is on today?"])
        XCTAssertEqual(client.lastAttachments, [], "the files belong to the draft")
        XCTAssertEqual(model.chat.attachments, [file])
        XCTAssertEqual(model.chat.composer, "Dear Maria,")
        await model.prepMyDay()
        XCTAssertEqual(client.lastAttachments, [])
        XCTAssertEqual(model.chat.attachments, [file])
        client.failSends(with: .failed("The core is busy."))
        await model.ask("And tomorrow?")
        XCTAssertEqual(model.chat.attachments, [], "they wait with the draft")
        client.failSends(with: nil)
        await model.chat.retry()
        XCTAssertEqual(client.lastAttachments, [])
        XCTAssertEqual(model.chat.attachments, [file])
    }

    func testFilesThatWereSentDoNotFollowIntoANewConversation() async throws {
        let (model, client, _) = try await makeModel()
        client.runBeforeSendReturns { _ in await model.newConversation() }
        model.chat.composer = "Read this lease"
        model.chat.share([SharedItem(kind: .document, name: "lease.txt", text: "Lease")])
        await model.chat.send()
        XCTAssertEqual(client.lastAttachments.map(\.name), ["lease.txt"])
        XCTAssertEqual(model.chat.attachments, [])
    }

    func testWordsFromTodayThatCannotBeSentWaitInTheBoxAndTheDraftReturnsAfterThem() async throws {
        let (model, client, _) = try await makeModel()
        model.chat.composer = "Dear Maria,"
        client.failSends(with: .failed("The core is busy."))
        await model.ask("What is on today?")
        XCTAssertEqual(model.chat.composer, "What is on today?")
        client.failSends(with: nil)
        await model.chat.retry()
        XCTAssertEqual(client.sentMessages.last, "What is on today?")
        XCTAssertEqual(model.chat.composer, "Dear Maria,")
    }

    func testWordsThatWereSentDoNotFollowIntoANewConversation() async throws {
        let (model, client, _) = try await makeModel()
        client.runBeforeSendReturns { _ in await model.newConversation() }
        model.chat.composer = "Plan Monday"
        await model.chat.send()
        XCTAssertEqual(client.sentMessages, ["Plan Monday"])
        XCTAssertEqual(model.chat.composer, "")
    }

    func testWordsThatWereSentDoNotFollowIntoAConversationThatIsOpened() async throws {
        let (model, client, _) = try await makeModel()
        client.seedSession(id: "s-old", title: "Old", origin: "user", messages: 0)
        client.runBeforeSendReturns { _ in await model.openConversation("s-old") }
        model.chat.composer = "Plan Monday"
        await model.chat.send()
        XCTAssertEqual(model.chat.currentSessionID, "s-old")
        XCTAssertEqual(client.sentMessages, ["Plan Monday"])
        XCTAssertEqual(model.chat.composer, "")
    }

    // MARK: Later

    func testConnectedGoogleOrMicrosoftCompletesSourcesAndLeavesNoReminderOnToday() async throws {
        for provider in [OAuthProviderID.google, .microsoft] {
            let (model, client, defaults) = try await makeModel()
            try await client.disconnectSource(id: "email")
            try await client.disconnectSource(id: "calendar")
            client.seedOAuthAccounts(provider, [OAuthAccount(id: "active")])
            await model.settings.reloadConnections()

            XCTAssertTrue(model.isDone(.sources), provider.displayName)
            await model.finishFirstRun()
            XCTAssertFalse(model.preferences.setupLeftovers.contains(.sources), provider.displayName)
            let saved = DisplayPreferences(defaults: defaults).setupLeftovers
            XCTAssertFalse(saved.contains(.sources), provider.displayName)
            XCTAssertTrue(saved.contains(.phone), provider.displayName)
        }
    }

    func testSetupAndTourWithdrawAnAccountWhenTheAccountCheckFailsAndRecoverOnRetry() async {
        let client = OAuthStatusReplies.makeClient(in: self)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        let tour = FeatureTour(model: model)
        for available in [true, false, true] {
            OAuthStatusReplies.providers.withLock { $0 = available ? OAuthStatusReplies.connected : nil }
            await model.settings.reloadConnections()
            XCTAssertEqual(model.openNextSteps.contains(.sources), !available)
            let accounts = tour.page(.accounts).readings
            XCTAssertTrue(accounts.contains(TourReading("Google", available ? "Connected" : nil)))
            XCTAssertTrue(accounts.contains(TourReading("Microsoft", available ? "Not connected" : nil)))
            XCTAssertTrue(accounts.contains(TourReading("Mac Mail", "Not connected")))
        }
        XCTAssertTrue(OAuthStatusReplies.writes.withLock { $0.isEmpty })
    }

    func testSignedOutAndUnavailableProvidersLeaveSourcesOnToday() async throws {
        let (model, client, defaults) = try await makeModel()
        try await client.disconnectSource(id: "email")
        try await client.disconnectSource(id: "calendar")
        client.seedOAuthAccounts(.google, [OAuthAccount(id: "expired", connected: false, needsSignIn: true)])
        client.setOAuthConfigured(.microsoft, false)
        await model.settings.reloadConnections()

        XCTAssertFalse(model.isDone(.sources))
        await model.finishFirstRun()
        XCTAssertTrue(model.preferences.setupLeftovers.contains(.sources))
        XCTAssertTrue(DisplayPreferences(defaults: defaults).setupLeftovers.contains(.sources))
    }

    func testStepsLeftOpenStayOnToday() async throws {
        let (model, _, defaults) = try await makeModel()
        await model.bootstrap()
        model.stopEvents()
        await model.finishFirstRun(opening: .agents)
        XCTAssertEqual(model.selection, .agents)
        XCTAssertTrue(model.preferences.setupLeftovers.contains(.phone), "no phone is paired")
        XCTAssertEqual(DisplayPreferences(defaults: defaults).setupLeftovers, model.preferences.setupLeftovers)
    }

    // MARK: Pictures

    /// Every page at the smallest window, light and dark. Pictures go to `HERON_PROOF_DIR` when it names a folder;
    /// otherwise this checks that each page draws something of its own.
    func testEveryPageDraws() async throws {
        var dir: URL?
        if let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty { dir = URL(fileURLWithPath: path, isDirectory: true) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let (model, client, _) = try await makeModel()
        await model.firstRun.load()
        await model.firstRun.loadProviders()
        await model.settings.load()
        await model.refreshState()
        model.firstRun.greet("Sam", known: true)
        var pictures: [Data] = []
        func draw(_ name: String, opened: NextStep? = nil) throws {
            for dark in [false, true] {
                let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
                let view = FirstRunView(model: model, opened: opened)
                    .environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme)
                    .environment(\.heronSnapshotMode, true).environment(\.heronFlatScroll, true)
                    .frame(width: 900, height: 700)
                let png = try Snapshot.pngData(try Snapshot.render(view, width: 900, height: 700))
                XCTAssertGreaterThan(png.count, 10_000, name)
                pictures.append(png)
                if let dir { try png.write(to: dir.appendingPathComponent("guide-\(name)-\(dark ? "dark" : "light").png")) }
            }
        }
        try draw("1-hello")
        model.firstRun.step = .risks
        try draw("2-risks")
        model.firstRun.step = .model
        try draw("3-ai")
        model.firstRun.useAPIKeyInstead()
        Self.answerKeys(client)
        await model.teams.load()
        try draw("3-key")
        model.teams.key = "sk-proj-1"
        await model.teams.connectKey()
        try draw("3-key-works")
        model.firstRun.step = .job
        try draw("4-jobs")
        model.firstJob.pick(.week)
        model.firstJob.words = "Dentist on Tuesday"
        try draw("5-tell")
        let stream = client.events(since: nil)
        await model.firstJob.start()
        for await event in stream {
            model.chat.handle(event)
            if case .approval = event.kind { try draw("6-asks"); await model.firstJob.answer(.once) }
            if case .runEnd = event.kind { break }
        }
        await model.firstJob.settle()
        try draw("7-catch")
        model.firstRun.step = .next
        try draw("8-next")
        try draw("9-phone", opened: .phone)
        for dark in [false, true] {
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let view = WayAroundView(agentName: "Heron", onStart: {}, onClose: {})
                .environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme).environment(\.heronSnapshotMode, true)
            let png = try Snapshot.pngData(try Snapshot.render(view, width: 640, height: 0))
            pictures.append(png)
            if let dir { try png.write(to: dir.appendingPathComponent("way-around-\(dark ? "dark" : "light").png")) }
        }
        XCTAssertEqual(Set(pictures).count, pictures.count, "each page looks different")
    }
}
