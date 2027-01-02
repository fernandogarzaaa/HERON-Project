import XCTest
import HeronCore
@testable import HeronUI

/// The Agents page: who gets the words, the two AI pickers, and that nothing is saved or added before its button.
@MainActor
final class AgentDeskStoreTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    private nonisolated static let teamPick = Data(#"{"kind":"team","members":[{"agent":"mango"},{"account":"a"}],"names":["Mango","A"],"roles":{"lead":0,"builder":1,"reviewer":0,"researcher":0},"line":"Mango leads and A builds."}"#.utf8)
    private nonisolated static let started = Data(#"{"session_id":"team-1","run_id":"r"}"#.utf8)
    private nonisolated static let accounts = Data(#"{"accounts":[],"presets":[],"clis":[],"main":{"account":"a","name":"Claude","model":"m1"}}"#.utf8)

    /// An app with Heron and Mango.
    private func makeModel() async throws -> (AppModel, PreviewCoreClient) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        try await client.acceptRiskNotice(version: 3)
        _ = try await client.addAgent(name: "Mango")
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.agents.load()
        return (model, client)
    }

    private func mango(_ model: AppModel) throws -> NamedAgent {
        try XCTUnwrap(model.agents.agents.first { $0.id == "mango" })
    }

    // MARK: Who does it

    func test_thePickLineShowsAndChangeCarriesItOver() async throws {
        let (model, client) = try await makeModel()
        client.interceptAgentDesk { request in
            if case .pick = request { return Self.teamPick }
            return nil
        }
        model.desk.goal = "Add tests"
        await model.desk.refreshPick()
        XCTAssertEqual(model.desk.pick?.line, "Mango leads and A builds.")
        await model.desk.changePick()
        XCTAssertEqual(model.desk.who, .team)
        XCTAssertEqual(model.teams.picks, [.agent("mango"), .account("a")])
        model.desk.goal = "Something else"
        XCTAssertNil(model.desk.pick, "a pick is for the words it was asked about")
    }

    func test_anAnswerForOlderWordsIsIgnored() async throws {
        let (model, client) = try await makeModel()
        let desk = model.desk
        client.interceptAgentDesk { request in
            guard case .pick = request else { return nil }
            await MainActor.run { desk.goal = "Newer words" }
            return Self.teamPick
        }
        desk.goal = "Older words"
        await desk.refreshPick()
        XCTAssertNil(desk.pick)
    }

    // MARK: Start

    func test_startSendsTheWordsOnceToTheMainAgent() async throws {
        let (model, client) = try await makeModel()
        model.desk.goal = "Tidy the notes"
        async let first: Void = model.desk.start(on: model)
        async let second: Void = model.desk.start(on: model)
        _ = await (first, second)
        XCTAssertEqual(client.sentMessages, ["Tidy the notes"])
        XCTAssertEqual(client.lastSentAgent(), NamedAgent.defaultID)
        XCTAssertEqual(model.desk.goal, "")
    }

    func test_startSendsTheWordsOnceToOneAgent() async throws {
        let (model, client) = try await makeModel()
        model.desk.who = .agent("mango")
        model.desk.goal = "Tidy the notes"
        await model.desk.start(on: model)
        await model.desk.start(on: model)
        XCTAssertEqual(client.sentMessages, ["Tidy the notes"])
        XCTAssertEqual(client.lastSentAgent(), "mango")
    }

    func test_startStartsOnePickedTeamOnce() async throws {
        let (model, client) = try await makeModel()
        let log = Log()
        client.interceptAgentDesk { request in
            if case .pick = request { return Self.teamPick }
            return nil
        }
        client.interceptTeams { request in
            guard case let .start(goal, _, _, _) = request else { return nil }
            log.add(goal)
            return Self.started
        }
        model.desk.goal = "Add tests"
        await model.desk.start(on: model)
        await model.desk.start(on: model)
        XCTAssertEqual(log.all, ["Add tests"])
        XCTAssertTrue(client.sentMessages.isEmpty)
    }

    func test_startStartsTheChosenTeamOnceAndAFailureKeepsTheWords() async throws {
        let (model, client) = try await makeModel()
        model.desk.who = .team
        await model.teams.use([.agent("mango"), .heron], roles: nil)
        model.desk.goal = "Add tests"
        await model.desk.start(on: model)
        XCTAssertEqual(model.desk.goal, "Add tests")
        XCTAssertTrue(model.desk.error?.hasPrefix("Nothing was started.") ?? false)
        let log = Log()
        client.interceptTeams { request in
            guard case let .start(goal, _, _, _) = request else { return nil }
            log.add(goal)
            return Self.started
        }
        await model.desk.start(on: model)
        XCTAssertEqual(log.all, ["Add tests"])
        XCTAssertEqual(model.desk.goal, "")
    }

    func test_askingSeveralAIsOpensTheFormWithTheQuestion() async throws {
        let (model, client) = try await makeModel()
        model.desk.who = .ask
        model.desk.goal = "Is it safe?"
        await model.desk.start(on: model)
        XCTAssertEqual(model.opinions.question, "Is it safe?")
        XCTAssertNotNil(model.opinions.step)
        XCTAssertTrue(client.sentMessages.isEmpty)
    }

    // MARK: Provider and model

    func test_aNamedAgentsProviderAndModelSaveAndRollBack() async throws {
        let (model, client) = try await makeModel()
        let instructions = try mango(model).instructions
        await model.desk.chooseAI(account: "a", model: "gpt", for: "mango")
        XCTAssertEqual(try mango(model).account, "a")
        XCTAssertEqual(try mango(model).model, "gpt")
        XCTAssertEqual(try mango(model).instructions, instructions)
        XCTAssertEqual(model.desk.saving, .saved)
        await model.desk.chooseAI(account: "b", model: "", for: "mango")
        XCTAssertNil(try mango(model).model)
        client.interceptAgentDesk { request in
            if case .change = request { throw CoreError.failed("No.") }
            return nil
        }
        await model.desk.chooseAI(account: "a", model: "gpt", for: "mango")
        XCTAssertEqual(try mango(model).account, "b")
        XCTAssertNil(try mango(model).model)
        guard case .failed = model.desk.saving else { return XCTFail("the failure is said") }
    }

    func test_theMainAgentsProviderAndModelSaveAndRollBack() async throws {
        let (model, client) = try await makeModel()
        let log = Log()
        client.interceptTeams { request in
            switch request {
            case .accounts: return Self.accounts
            case let .chooseMain(account, name):
                log.add("\(account)|\(name)")
                if name == "refused" { throw CoreError.failed("No.") }
                return Data(#"{"account":"a","name":"Claude","model":"m2"}"#.utf8)
            default: return nil
            }
        }
        await model.teams.load()
        var told = 0
        await model.desk.chooseAI(account: "a", model: "m2", for: NamedAgent.defaultID) { told += 1 }
        XCTAssertEqual(log.all, ["|m2"], "only the model changes, so no account is named")
        XCTAssertEqual(model.teams.accounts.main?.model, "m2")
        XCTAssertEqual(told, 1)
        await model.desk.chooseAI(account: "a", model: "refused", for: NamedAgent.defaultID) { told += 1 }
        XCTAssertEqual(model.teams.accounts.main?.model, "m2")
        XCTAssertEqual(told, 1)
        guard case .failed = model.desk.saving else { return XCTFail("the failure is said") }
    }

    // MARK: Nothing before the button

    func test_aSuggestedChangeNeedsUseIt() async throws {
        let (model, client) = try await makeModel()
        client.interceptAgentDesk { request in
            if case .suggest = request { return Data(#"{"change":{"instructions":"Be stricter.","mode_ceiling":"yolo"},"note":""}"#.utf8) }
            return nil
        }
        let before = try mango(model)
        model.desk.openProfile("mango")
        model.desk.changeWords = "Be stricter"
        await model.desk.previewChange(for: before, desktop: .ask)
        XCTAssertEqual(model.desk.suggestion?.change.modeCeiling, .ask, "no higher than the desktop mode")
        XCTAssertEqual(try mango(model), before)
        model.desk.declineSuggestion()
        XCTAssertNil(model.desk.suggestion)
        await model.desk.previewChange(for: before, desktop: .ask)
        let used = await model.desk.useSuggestion(desktop: .ask)
        XCTAssertTrue(used)
        XCTAssertEqual(try mango(model).instructions, "Be stricter.")
    }

    func test_aDraftAddsNothingBeforeTheButton() async throws {
        let (model, client) = try await makeModel()
        client.interceptAgentDesk { request in
            if case .draft = request {
                return Data(#"{"name":"Penny","identity":{"title":"Bill watcher","personality":"Careful","expertise":[]},"look":{},"instructions":"Watch the bills.","mode_ceiling":"ask","starter":null,"note":null}"#.utf8)
            }
            return nil
        }
        let count = model.agents.agents.count
        await model.agents.fill("Someone who watches my bills")
        XCTAssertEqual(model.agents.newName, "Penny")
        XCTAssertEqual(model.agents.form?.instructions, "Watch the bills.")
        XCTAssertEqual(model.agents.agents.count, count)
        let added = await model.agents.add(desktop: .ask)
        XCTAssertTrue(added)
        XCTAssertEqual(model.agents.agents.first { $0.name == "Penny" }?.identity.title, "Bill watcher")
    }

    // MARK: Rename, archive, bring back

    func test_renameSavesTheNameAndATakenOneIsRefused() async throws {
        let (model, _) = try await makeModel()
        model.agents.beginEdit(try mango(model), desktop: .ask)
        model.agents.draftName = "Papaya"
        await model.agents.savePart(.character, desktop: .ask)
        XCTAssertEqual(try mango(model).name, "Papaya")
        XCTAssertEqual(model.agents.partNotes[.character], "Saved")
        model.agents.draftName = model.agentName
        await model.agents.savePart(.character, desktop: .ask)
        XCTAssertEqual(try mango(model).name, "Papaya")
        XCTAssertTrue(model.agents.partNotes[.character]?.hasPrefix("Not saved.") ?? false)
    }

    func test_anArchivedAgentComesBackOrGoesForGood() async throws {
        let (model, _) = try await makeModel()
        await model.agents.archive(try mango(model))
        await model.desk.loadArchived()
        XCTAssertEqual(model.desk.archived.map(\.name), ["Mango"])
        await model.desk.bringBack(try XCTUnwrap(model.desk.archived.first))
        XCTAssertTrue(model.desk.archived.isEmpty)
        await model.agents.archive(try mango(model))
        await model.desk.loadArchived()
        await model.desk.deleteForGood(try XCTUnwrap(model.desk.archived.first))
        XCTAssertTrue(model.desk.archived.isEmpty)
        XCTAssertNil(model.agents.agents.first { $0.id == "mango" })
    }
}
