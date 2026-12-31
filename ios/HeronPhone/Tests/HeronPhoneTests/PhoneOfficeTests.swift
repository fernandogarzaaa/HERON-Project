import HeronPlaces
import HeronPush
import Observation
import XCTest
@testable import HeronPhone

final class PhoneOfficeTests: VisitPhoneTestCase {
    private let timer = PhoneFocus()

    func testDeskAndQuickAskOpenANewConversationWithoutSendingOrMovingDrafts() async throws {
        let model = phone()
        model.choose(PhoneModel.demoID)
        let drafts = PhoneDrafts()
        drafts[.agent("willow")] = "For Willow"
        drafts[.conversation("demo-lisbon")] = "For the trip"
        for shortcut in [OfficePropAction.newChat, .quickAsk] {
            await model.open("demo-lisbon")
            XCTAssertNotNil(model.transcript)
            let result = await PhoneOffice.run(shortcut, model: model, focus: timer)
            XCTAssertEqual(result, .conversation)
            XCTAssertNil(model.openID)
            XCTAssertNil(model.transcript)
            XCTAssertNil(model.sending)
            XCTAssertEqual(drafts[.conversation(nil)], "")
            drafts[.conversation(nil)] = "A fresh question"
            await drafts.send(in: nil, model: model, selection: model.visitSelection)
            let id = try XCTUnwrap(model.openID)
            XCTAssertNotEqual(id, "demo-lisbon")
            XCTAssertEqual(model.transcript?.messages.first?.content, "A fresh question")
            XCTAssertEqual(drafts[.conversation(nil)], "")
            XCTAssertEqual(drafts[.agent("willow")], "For Willow")
            XCTAssertEqual(drafts[.conversation("demo-lisbon")], "For the trip")
        }
    }

    func testFailedSendStaysInItsComposerAndCannotFollowASwitch() async {
        let model = phone(), drafts = PhoneDrafts()
        let selection = model.visitSelection
        drafts[.conversation(nil)] = "Try again"
        await drafts.send(in: nil, model: model, selection: selection)
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(drafts[.conversation(nil)], "Try again")
        model.choose(PhoneModel.demoID)
        await drafts.send(in: nil, model: model, selection: selection)
        XCTAssertNil(model.openID)
        await model.open("demo-lisbon")
        await drafts.send(in: nil, model: model, selection: model.visitSelection)
        XCTAssertEqual(model.openID, "demo-lisbon")
        XCTAssertEqual(model.transcript?.messages.count, 2)
    }

    func testAirplaneFindsTheActualAskerAndNeverAnswers() async throws {
        let model = phone()
        model.choose(PhoneModel.demoID)
        model.resume()
        defer { model.pause() }
        let awake = await model.wakes(within: 5)
        XCTAssertTrue(awake)
        let request = try XCTUnwrap(model.needs.first)
        let inbox = await PhoneOffice.run(.inbox, model: model, focus: timer)
        XCTAssertEqual(inbox, .ask("willow"))
        XCTAssertEqual(model.needs, [request])
        let schedule = await PhoneOffice.run(.schedules, model: model, focus: timer)
        XCTAssertEqual(schedule, .jobs)
    }

    private func connected(_ office: OfficeLink) async -> PhoneModel {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let reach = PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: settings)
        let model = PhoneModel(vault: MemoryVault([mac]), pushKeys: OfficeKeys(), signer: OpenSigner(),
                               settings: settings, outbox: Outbox(folder: folder), reach: reach, connect: { _ in office })
        model.focus = timer
        model.resume()
        let awake = await model.wakes(within: 5)
        XCTAssertTrue(awake)
        return model
    }

    func testTeamDraftDoesNotFollowAnOpenToAnotherConversation() async {
        let office = OfficeLink()
        let model = await connected(office)
        defer { model.pause() }
        await office.duringOpen { await model.open("unrelated") }
        let sent = await model.write("Team note", in: "team")
        XCTAssertFalse(sent)
        XCTAssertEqual(model.openID, "unrelated")
        let attempts = await office.attempts
        XCTAssertEqual(attempts, 0, "Do not forward the team note to a different conversation.")
    }

    func testLateFailureDoesNotReportAnErrorOnTheNextConversation() async {
        let office = OfficeLink()
        let model = await connected(office)
        defer { model.pause() }
        await model.open("previous")
        model.problem = nil
        await office.duringSend { await model.open("next") }
        let sent = await model.send("Previous question")
        XCTAssertFalse(sent)
        XCTAssertEqual(model.openID, "next")
        let attempts = await office.attempts
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(model.problem)
    }

    func testPendingSendCannotBeClearedByAnotherDeskTap() async {
        let office = OfficeLink(), drafts = PhoneDrafts()
        let model = await connected(office)
        defer { model.pause() }
        await model.open("previous")
        drafts[.conversation("previous")] = "Hold this message"
        await office.duringSend { [timer] in
            let result = await PhoneOffice.run(.newChat, model: model, focus: timer)
            guard case .note = result else { return XCTFail("A new chat replaced a pending message") }
            XCTAssertEqual(model.sending, "Hold this message")
            XCTAssertEqual(model.openID, "previous")
            drafts[.conversation("previous")] = "A later edit"
        }
        await drafts.send(in: "previous", model: model, selection: model.visitSelection)
        XCTAssertNotNil(model.problem)
        let attempts = await office.attempts
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(drafts[.conversation("previous")], "A later edit")
        let kept = drafts.unsent
        XCTAssertEqual(kept.map(\.words), ["Hold this message"], "what did not go out is still there")
        // It goes out again from there, and stays when that fails too.
        await drafts.sendAgain(kept[0], model: model, selection: model.visitSelection)
        let again = await office.attempts
        XCTAssertEqual(again, 2)
        XCTAssertEqual(drafts.unsent.map(\.words), ["Hold this message"])
        XCTAssertEqual(drafts[.conversation("previous")], "A later edit")
        drafts.take(drafts.unsent[0])
        XCTAssertTrue(drafts.unsent.isEmpty)
    }

    func testWordsThatDidNotGoOutKeepWhomTheyWereForAndWhoseTheyAre() {
        let drafts = PhoneDrafts()
        XCTAssertTrue(drafts.giveBack("Draw it", to: .team("t"), name: "Reed"))
        XCTAssertEqual(drafts[.team("t")], "Draw it")
        XCTAssertFalse(drafts.giveBack("Check it", to: .team("t"), name: "Willow"))
        XCTAssertFalse(drafts.giveBack("Pay the bill", to: .agent("heron"), outside: true), "words from outside never stand as the owner's own")
        XCTAssertFalse(drafts.giveBack("Pay the bill", to: .agent("heron"), outside: true))
        XCTAssertEqual(drafts.unsent.map(\.words), ["Check it", "Pay the bill"])
        XCTAssertEqual(drafts.unsent.map(\.name), ["Willow", nil])
        XCTAssertEqual(drafts.unsent.map(\.outside), [false, true])
        XCTAssertEqual(drafts[.agent("heron")], "")
    }

    func testATeamIsNotOpenedOnAnotherComputer() async {
        let office = OfficeLink()
        let model = await connected(office)
        defer { model.pause() }
        await office.duringTeams { model.choose(PhoneModel.demoID) }
        let id = await model.startTeam("Write the news", bots: ["heron", "reed"])
        XCTAssertNil(id)
        XCTAssertEqual(model.chosen, PhoneModel.demoID)
    }

    func testAPlaceFromWordsNeverReplacesALaterChoiceOrComesAfterThePanel() async {
        let lake = HeronPlace(), beach = lake.moved(to: "beach"), snow = lake.moved(to: PlaceBook.sceneOrder.last { $0 != "beach" && $0 != lake.scene } ?? "")
        var shown: [HeronPlace] = []
        let open = PlaceTrial(lake)
        let made = await open.imagine({ _ in ImaginedPlace(place: beach) }, show: { shown.append($0) })
        XCTAssertEqual(made, "")
        XCTAssertEqual(shown, [beach])
        let late = await open.imagine({ _ in
            _ = open.go(snow)
            return ImaginedPlace(place: lake)
        }, show: { shown.append($0) })
        XCTAssertEqual(late, "You changed the place meanwhile, so it stays as you chose it.")
        XCTAssertEqual(open.place, snow)
        let closed = await open.imagine({ _ in
            open.life.end()
            return ImaginedPlace(place: lake)
        }, show: { shown.append($0) })
        XCTAssertNil(closed)
        XCTAssertEqual(shown, [beach])
    }

    func testInboxAndBriefingReadFreshDataAndReportUnavailable() async {
        let office = OfficeLink()
        let model = await connected(office)
        defer { model.pause() }
        let first = Need(kind: .parked(1), tool: "read", summary: "One", sessionId: "a", phoneMayAllow: false)
        let second = Need(kind: .live("second"), tool: "read", summary: "Two", sessionId: "b", phoneMayAllow: false)
        XCTAssertTrue(model.needs.isEmpty)
        let empty = await PhoneOffice.run(.inbox, model: model, focus: timer)
        XCTAssertEqual(empty, .note("Nothing needs your answer."))
        model.jobs = Jobs(paused: false, now: [], jobs: [])
        let list = await PhoneOffice.run(.inbox, model: model, focus: timer)
        XCTAssertEqual(list, .jobs)
        model.jobs = nil
        await office.update([first])
        let one = await PhoneOffice.run(.inbox, model: model, focus: timer)
        XCTAssertEqual(one, .ask("reed"))
        _ = await PhoneOffice.run(.focusTimer, model: model, focus: timer)
        XCTAssertEqual(timer.lastSnapshot.waiting, 1)
        await office.update([first, second])
        let several = await PhoneOffice.run(.inbox, model: model, focus: timer)
        XCTAssertEqual(several, .jobs)
        XCTAssertEqual(model.needs, [first, second])
        let reading = await PhoneOffice.run(.morningBriefing, model: model, focus: timer)
        guard case .briefing(let words) = reading else { return XCTFail("Expected the current briefing") }
        XCTAssertTrue(words.contains("Planning meeting"))
        XCTAssertTrue(words.contains("2 things need your answer"))
        XCTAssertEqual(timer.lastSnapshot.briefing, "Morning briefing")
        XCTAssertEqual(timer.lastSnapshot.waiting, 2)
        await office.update(nil)
        for action in [OfficePropAction.inbox, .morningBriefing] {
            let failure = await PhoneOffice.run(action, model: model, focus: timer)
            guard case .note(let problem) = failure else { return XCTFail("Opened stale data") }
            XCTAssertFalse(problem.isEmpty)
            XCTAssertFalse(problem.contains("Planning meeting"))
        }
        XCTAssertEqual(timer.lastSnapshot.waiting, 0)
    }

    func testJobsOpensTheSelectedQuestionFirstWithoutChangingTheQueueOrPermissions() async {
        let office = OfficeLink()
        let model = await connected(office)
        defer { model.pause() }
        let first = Need(kind: .live("8"), tool: "write_file", summary: "Change", sessionId: "a", phoneMayAllow: true)
        let other = Need(kind: .live("9"), tool: "read", summary: "Another bot", sessionId: "b", phoneMayAllow: false)
        let signed = Need(kind: .live("10"), tool: "shell", summary: "Change", tainted: true, sessionId: "a",
                          phoneMayAllow: false, phoneMaySign: true)
        var selected = Need(kind: .parked(8), tool: "propose_team_bot", summary: "Change", sessionId: "a", phoneMayAllow: false)
        selected.card = "exact-card"
        let all = [first, other, signed, selected]
        await office.update(all)
        await model.loadNeeds()
        let request = model.jobQuestion(selected)
        let opened = await model.checkJobQuestion(request)
        XCTAssertTrue(opened)
        XCTAssertEqual(request.agent, "reed")
        XCTAssertEqual(model.questions(of: request.agent, first: request.need), [selected, first, signed])
        XCTAssertEqual(model.questions(of: "reed", first: nil), [first, signed, selected])
        XCTAssertNil(model.questions(of: "heron", first: selected))
        XCTAssertEqual(model.needs, all)
        XCTAssertEqual(model.focusWaiting, 4)
        XCTAssertEqual(timer.lastSnapshot.waiting, 4)
        XCTAssertFalse(request.need.phoneMayAllow)
        XCTAssertFalse(request.need.phoneMaySign)
        XCTAssertTrue(model.answering.isEmpty)
        XCTAssertNil(model.askedFor)
    }

    func testJobsCannotSubstituteAnUpdatedOrExpiredQuestion() async {
        let office = OfficeLink()
        let model = await connected(office)
        defer { model.pause() }
        let first = Need(kind: .live("a"), tool: "read", summary: "Another question", sessionId: "a", phoneMayAllow: false)
        var selected = Need(kind: .parked(3), tool: "shell", summary: "Change", sessionId: "a", phoneMayAllow: false)
        selected.card = "shown"
        await office.update([first, selected])
        await model.loadNeeds()
        let request = model.jobQuestion(selected)
        var changed = selected
        changed.phoneMayAllow = true
        await office.update([first, changed])
        let newPermission = await model.checkJobQuestion(request)
        XCTAssertFalse(newPermission)
        XCTAssertNil(model.questions(of: "reed", first: selected))
        XCTAssertTrue(model.answering.isEmpty)
        model.problem = nil
        changed = selected
        changed.card = "replacement"
        await office.update([first, changed])
        let replaced = await model.checkJobQuestion(request)
        XCTAssertFalse(replaced)
        XCTAssertNotNil(model.problem)
        XCTAssertNil(model.questions(of: "reed", first: selected))
        XCTAssertEqual(model.needs, [first, changed])
        model.problem = nil
        let updated = model.jobQuestion(changed)
        await office.update([first])
        let expired = await model.checkJobQuestion(updated)
        XCTAssertFalse(expired)
        XCTAssertNotNil(model.problem)
        XCTAssertNil(model.questions(of: "reed", first: changed))
        XCTAssertEqual(model.needs, [first])
        XCTAssertEqual(timer.lastSnapshot.waiting, 1)
        XCTAssertTrue(model.answering.isEmpty)
    }

    func testJobsRequiresAFreshQuestionFromTheSameComputer() async {
        let office = OfficeLink()
        let model = await connected(office)
        defer { model.pause() }
        let waiting = Need(kind: .live("1"), tool: "read", summary: "Folder", sessionId: "a", phoneMayAllow: false)
        await office.update([waiting])
        await model.loadNeeds()
        let request = model.jobQuestion(waiting)
        await office.update(nil)
        let cached = await model.checkJobQuestion(request)
        XCTAssertFalse(cached)
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(model.needs, [waiting])
        model.problem = nil
        await office.update([waiting])
        await office.duringNeeds { model.choose(PhoneModel.demoID) }
        let switched = await model.checkJobQuestion(request)
        XCTAssertFalse(switched)
        XCTAssertEqual(model.chosen, PhoneModel.demoID)
        XCTAssertTrue(model.needs.isEmpty)
        XCTAssertTrue(model.answering.isEmpty)
        XCTAssertNil(model.problem)
    }

    func testAComputerSwitchDuringTheBriefingDropsTheOldWordsAndInbox() async {
        let office = OfficeLink()
        let model = await connected(office)
        defer { model.pause() }
        await office.update([Need(kind: .parked(1), tool: "read", summary: "One", sessionId: "a", phoneMayAllow: false)])
        let first = await PhoneOffice.run(.morningBriefing, model: model, focus: timer)
        guard case .briefing(let words) = first else { return XCTFail("Expected the first briefing") }
        XCTAssertTrue(words.contains("Planning meeting"))
        XCTAssertEqual(timer.lastSnapshot.waiting, 1)
        await office.duringToday { model.choose(PhoneModel.demoID) }
        let second = await PhoneOffice.run(.morningBriefing, model: model, focus: timer)
        guard case .note(let note) = second else { return XCTFail("Read the previous computer's briefing") }
        XCTAssertFalse(note.contains("Planning meeting"))
        XCTAssertTrue(timer.lastSnapshot.briefing.isEmpty)
        XCTAssertEqual(timer.lastSnapshot.waiting, 0)
        XCTAssertTrue(model.needs.isEmpty)
    }

    func testMugControlsPauseAndResumeWorkAndBreaks() async {
        let model = phone()
        func tap() async { _ = await PhoneOffice.run(.focusTimer, model: model, focus: timer) }

        XCTAssertEqual(timer.toggleLabel, "Start focus")
        let changed = expectation(description: "The timer button follows the session")
        withObservationTracking {
            _ = timer.toggleLabel
        } onChange: {
            changed.fulfill()
        }
        await tap()
        await fulfillment(of: [changed], timeout: 1)
        XCTAssertEqual(timer.toggleLabel, "Pause focus")
        await tap()
        XCTAssertEqual(timer.toggleLabel, "Resume focus")
        await tap()
        XCTAssertEqual(timer.session.phase, .focusing)
        _ = await PhoneOffice.run(.takeBreak, model: model, focus: timer)
        XCTAssertEqual(timer.toggleLabel, "Pause break")
        await tap()
        XCTAssertEqual(timer.toggleLabel, "Resume break")
        await tap()
        XCTAssertEqual(timer.session.phase, .breakTime)
        timer.reset()
        XCTAssertEqual(timer.toggleLabel, "Start focus")
        XCTAssertEqual(timer.session.phase, .idle)
    }
}

private actor OfficeLink: HeronLink {
    private var questions: [Need]? = []
    private(set) var attempts = 0
    private var onOpen: (@MainActor @Sendable () async -> Void)?
    func duringOpen(_ callback: @escaping @MainActor @Sendable () async -> Void) { onOpen = callback }
    private var onSend: (@MainActor @Sendable () async -> Void)?
    func update(_ items: [Need]?) { questions = items }
    func duringSend(_ observe: @escaping @MainActor @Sendable () async -> Void) { onSend = observe }

    func hello() -> Hello { Hello(computer: "Mac", hosts: [], ready: true, ai: []) }
    private var onToday: (@MainActor @Sendable () -> Void)?
    func duringToday(_ action: @escaping @MainActor @Sendable () -> Void) { onToday = action }
    func today() async throws -> Today {
        guard let questions else { throw LinkError.unreachable }
        let action = onToday
        onToday = nil
        await action?()
        return Today(events: questions.isEmpty ? [] : [.init(title: "Planning meeting")])
    }
    func workers() -> [Worker] { [Worker(id: "reed", name: "Reed", state: .idle, saved: true, sessionId: "a")] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) async -> Transcript {
        let callback = onOpen
        onOpen = nil
        await callback?()
        return Transcript(id: id, title: "", messages: [], busy: false, team: false)
    }
    private var onNeeds: (@MainActor @Sendable () -> Void)?
    func duringNeeds(_ action: @escaping @MainActor @Sendable () -> Void) { onNeeds = action }
    private var onTeams: (@MainActor @Sendable () -> Void)?
    func duringTeams(_ action: @escaping @MainActor @Sendable () -> Void) { onTeams = action }
    func startTeam(_ job: String, bots: [String]) -> String { "team" }
    func teams() async -> [TeamChat] {
        let action = onTeams
        onTeams = nil
        await action?()
        return []
    }
    func needs() async throws -> [Need] {
        guard let questions else { throw LinkError.unreachable }
        let action = onNeeds
        onNeeds = nil
        await action?()
        return questions
    }
    func answer(_ need: Need, allow: Bool) { XCTFail("Opening an inbox cannot answer a request") }
    func send(_ message: Outgoing) async throws -> String {
        attempts += 1
        let observe = onSend
        onSend = nil
        await observe?()
        throw LinkError.unreachable
    }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { _ in } }
}
