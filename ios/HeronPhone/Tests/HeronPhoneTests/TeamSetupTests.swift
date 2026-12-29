import XCTest
@testable import HeronPhone

@MainActor
class TeamPhoneTestCase: XCTestCase {
    let mac = Computer(id: "mac", name: "Mac", hosts: [], port: 7879, fingerprint: "A", key: "test")
    let pick = ModelPick(account: "work", model: "small")
    var settings: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        suite = UUID().uuidString
        settings = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        settings.removePersistentDomain(forName: suite)
    }

    func phone(_ link: TeamLink) -> PhoneModel {
        PhoneModel(vault: MemoryVault([mac]), settings: settings, connect: { _ in link })
    }
}

final class TeamSetupTests: TeamPhoneTestCase {
    func testOnlyExactTeamNoticesNameTheMainBotWithoutARoster() async throws {
        let team = TeamChat(sessionId: "t", title: nil, status: .done, busy: false, members: [])
        let body = "Heron restarted.\n\n**Heron** stays here."
        let post = try XCTUnwrap(team.post("**Heron**\n\n" + body))
        XCTAssertEqual(post.speaker(in: team.members, mainName: "Pip *[QA]*").name, "Pip *[QA]*")
        XCTAssertEqual(post.text, body)
        XCTAssertNil(team.post("**Heron**\nQuoted heading"))
        XCTAssertNil(team.post("**Heron** · reviewer · m\n\nLooks good."))
        XCTAssertNil(team.post("**Heron**"))
    }

    func testTeamNoticeUsesCurrentNameWithoutChangingMemberOrMessageText() async throws {
        let model = phone(TeamLink())
        await model.take(HeronEvent("office_changed"))
        let team = TeamChat(sessionId: "s", title: nil, status: .done, busy: false, members: [
            .init(name: "Heron", character: "account:other", look: .init(), roles: ["reviewer"]),
            .init(name: "Heron's model", character: "heron", look: .init(), roles: ["builder"]),
        ])
        let body = "Heron restarted.\n\n**Heron** is in the message."
        let notice = try XCTUnwrap(team.post("**Heron**\n\n" + body))
        let speaker = notice.speaker(in: team.members, mainName: model.mainName)
        XCTAssertEqual(speaker.name, "Pip")
        XCTAssertNil(speaker.look)
        XCTAssertEqual(notice.text, body)
        let account = try XCTUnwrap(team.post("**Heron** · reviewer · m\n\nLooks good."))
        let reviewer = account.speaker(in: team.members, mainName: model.mainName)
        XCTAssertEqual(reviewer.name, "Heron")
        XCTAssertNotNil(reviewer.look)
        let member = try XCTUnwrap(team.post("**Heron's model** · builder · m\n\nAsk Heron."))
        XCTAssertEqual(member.speaker(in: team.members, mainName: model.mainName).name, "Heron's model")
        XCTAssertEqual(member.about, "builder · m")
        XCTAssertEqual(member.text, "Ask Heron.")
        XCTAssertNil(team.post("**Heron** is in the message."))
    }

    func testAWaitingTeamNoticeBelongsOnlyToTheOpenTranscript() {
        var transcript = Transcript(id: "t", title: "Team", messages: [], busy: true, team: true)
        let text = "**Heron**\n\nTurn paused."
        XCTAssertEqual(transcript.teamNotice(text, openID: "t")?.text, "Turn paused.")
        XCTAssertNil(transcript.teamNotice(text, openID: "other"))
        XCTAssertNil(transcript.teamNotice(text, openID: nil))
        XCTAssertNil(transcript.teamNotice("**Heron** · member\n\nUpdate", openID: "t"))
        transcript.team = false
        XCTAssertNil(transcript.teamNotice(text, openID: "t"))
    }

    func testTeamAndCallNamesFollowSettingsCacheAndReconnection() async throws {
        let link = TeamLink()
        let first = phone(link)
        await first.loadComputerSettings()
        let model = phone(link)
        let team = TeamChat(sessionId: "s", title: nil, status: .working, busy: true, members: [])
        let notice = try XCTUnwrap(team.post("**Heron**\n\nWaiting."))
        XCTAssertEqual(notice.speaker(in: team.members, mainName: model.mainName).name, "Pip")
        #if os(iOS)
        let call = PhoneCall(model)
        XCTAssertEqual(call.name, "Pip")
        #endif
        await link.rename("Robin")
        await model.refresh()
        XCTAssertEqual(notice.speaker(in: team.members, mainName: model.mainName).name, "Robin")
        XCTAssertEqual(phone(link).name(of: "heron"), "Robin")
        #if os(iOS)
        XCTAssertEqual(call.name, "Robin")
        #endif
    }

    func testRenameUpdatesLakeNamesAndQuestionsEvenBeforeTheNextRefresh() async {
        let model = PhoneModel(vault: MemoryVault(), settings: settings)
        model.choose(PhoneModel.demoID)
        await model.refresh()
        let saved = await model.saveComputerSettings(.init(name: "  Pip  "))
        XCTAssertTrue(saved)
        XCTAssertEqual(model.name(of: "heron"), "Pip")
        XCTAssertEqual(model.workers.first { $0.id == "heron" }?.name, "Pip")
        XCTAssertEqual(model.callable.first { $0.id == "heron" }?.name, "Pip")
        var need = Need(kind: .live("id"), tool: "shell", summary: "List files", phoneMayAllow: false)
        XCTAssertEqual(model.who(need), "Pip")
        need.bot = "Willow"
        XCTAssertEqual(model.who(need), "Willow")
        await model.refresh()
        XCTAssertEqual(model.name(of: "heron"), "Pip")
        XCTAssertEqual(model.name(of: "willow"), "Willow")
    }

    func testMacRenameAndNewBotRefreshTheLakeAndNamesRememberedForThatComputer() async {
        let link = TeamLink()
        let model = phone(link)
        await model.take(HeronEvent("office_changed"))
        XCTAssertEqual(model.name(of: "heron"), "Pip")
        XCTAssertEqual(model.workers.map(\.name), ["Pip", "Pip 2"])
        XCTAssertEqual(model.look(of: "pip2").body, "owl")
        XCTAssertEqual(phone(link).name(of: "heron"), "Pip")
    }

    func testLateOfficeAnswerCannotUndoANewerRename() async {
        let link = TeamLink()
        let model = phone(link)
        await link.before(.workers) {
            await link.rename("Robin")
            await model.take(HeronEvent("office_changed"))
        }
        await model.take(HeronEvent("office_changed"))
        XCTAssertEqual(model.name(of: "heron"), "Robin")
        XCTAssertEqual(phone(link).name(of: "heron"), "Robin")
    }

    func testChangingComputerWhileAddingDoesNotReturnAnIDFromThePreviousOne() async {
        let link = TeamLink()
        let model = phone(link)
        await link.before(.workers) { await model.choose(PhoneModel.demoID) }
        let id = await model.add(BotDraft(name: "Quill"))
        XCTAssertNil(id)
        XCTAssertTrue(model.workers.isEmpty)
    }

    func testLateModelConfirmationDoesNotDismissTheNewComputersPicker() async {
        let link = TeamLink()
        let model = phone(link)
        _ = await model.switchModel(of: "quill", to: pick)
        await link.before(.model) { await model.choose(PhoneModel.demoID) }
        let confirmed = await model.switchModel(of: "quill", to: pick)
        XCTAssertFalse(confirmed)
        XCTAssertNil(model.problem)
    }

    func testSuccessfulRetryClearsTheTemplateFailureWithoutClearingUnrelatedFailures() async {
        let model = phone(TeamLink())
        _ = await model.starters()
        XCTAssertEqual(model.problem, "Templates unavailable")
        let found = await model.starters()
        XCTAssertEqual(found.map(\.id), ["writer"])
        XCTAssertNil(model.problem)
        model.problem = "A different task failed."
        _ = await model.starters()
        XCTAssertEqual(model.problem, "A different task failed.")
    }

    func testAnOldTemplateErrorDoesNotReplaceTheResultOfANewerRequest() async {
        let link = TeamLink()
        let model = phone(link)
        await link.before(.starters) { _ = await model.starters() }
        _ = await model.starters()
        XCTAssertNil(model.problem)
    }

    func testAStaleSettingsResponseCannotUndoAnOfficeRename() async {
        let link = TeamLink()
        let model = phone(link)
        await model.loadComputerSettings()
        await link.before(.settings) {
            await link.rename("Robin")
            await model.take(HeronEvent("office_changed"))
        }
        await model.loadComputerSettings()
        XCTAssertEqual(model.computerSettings?.persona.name, "Robin")
        XCTAssertEqual(model.name(of: "heron"), "Robin")
    }
}

actor TeamLink: HeronLink {
    private var name = "Pip"
    private var draftRequests: [BotDraft] = []
    private var modelBots: [String] = []
    private var picks: [ModelPick] = []
    private var starterCalls = 0
    private var settingsFailure = false
    enum Request: Hashable { case workers, starters, settings, model }
    private var actions: [Request: @Sendable () async -> Void] = [:]

    func before(_ request: Request, _ action: @escaping @Sendable () async -> Void) { actions[request] = action }
    private func respond(_ request: Request) async {
        if let action = actions.removeValue(forKey: request) { await action() }
    }
    func rename(_ new: String) { name = new }
    func requests() -> (drafts: [BotDraft], bots: [String], picks: [ModelPick]) { (draftRequests, modelBots, picks) }
    func workers() async throws -> [Worker] {
        let bot = try Wire.decode(Worker.self, Data(#"{"id":"pip2","name":"Pip 2","look":{"body":"owl"},"state":"idle","saved":true}"#.utf8))
        var roster = [Worker(id: "heron", name: name, state: .idle, saved: true), bot]
        if let bot = draftRequests.first { roster.append(Worker(id: "quill", name: bot.name, state: .idle, saved: true)) }
        await respond(.workers)
        return roster
    }

    func starters() async throws -> [Starter] {
        starterCalls += 1
        if starterCalls == 1 {
            await respond(.starters)
            throw LinkError.refused("Templates unavailable")
        }
        return starterCalls == 2 ? [Starter(id: "writer", title: "Writer", personality: "", expertise: [])] : []
    }

    func add(_ bot: BotDraft) async throws -> String {
        draftRequests.append(bot)
        return "quill"
    }

    func switchModel(of bot: String, to pick: ModelPick) async throws {
        modelBots.append(bot)
        picks.append(pick)
        if picks.count == 1 { throw LinkError.refused("Model unavailable") }
        await respond(.model)
    }

    func rejectNextSettingsRead() { settingsFailure = true }

    func computerSettings() async throws -> ComputerSettings {
        if settingsFailure {
            settingsFailure = false
            throw LinkError.refused("Settings unavailable")
        }
        var values = try await DemoLink().computerSettings()
        values.persona.name = name
        await respond(.settings)
        return values
    }

    func hello() -> Hello { Hello(computer: "Mac", hosts: [], ready: true) }
    func today() -> Today { Today() }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) throws { throw LinkError.unreachable }
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish() } }
}
