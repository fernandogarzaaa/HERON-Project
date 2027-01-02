import XCTest
@testable import HeronCore

/// What the Agents page sends and reads.
final class AgentDeskWireTests: XCTestCase {
    private func read<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try CoreWire.decoder().decode(type, from: Data(json.utf8))
    }

    func test_aPickNamesWhoDoesItAndTheirRoles() throws {
        let pick = try read(AgentPick.self, #"{"kind":"team","members":[{"agent":"mango"},{"account":"a"},{"account":"settings"}],"names":["Mango","A","Heron"],"roles":{"lead":0,"builder":1,"reviewer":2,"researcher":0},"line":"Mango leads."}"#)
        XCTAssertEqual(pick.kind, .team)
        XCTAssertEqual(pick.members.map(\.pick), [.agent("mango"), .account("a"), .heron])
        XCTAssertEqual(pick.roles?[.builder], 1)
        XCTAssertEqual(pick.line, "Mango leads.")
        let main = try read(AgentPick.self, #"{"kind":"main","members":[],"names":[],"roles":null,"line":"Heron does it."}"#)
        XCTAssertEqual(main.kind, .main)
        XCTAssertNil(main.roles)
    }

    func test_aDraftAndASuggestionAreRead() throws {
        let draft = try read(AgentDraft.self, #"{"name":"Penny","identity":{"title":"Bill watcher","personality":"Careful","expertise":["bills"]},"look":{},"instructions":"Watch the bills.","mode_ceiling":"ask","starter":null,"note":"Check it."}"#)
        XCTAssertEqual(draft.name, "Penny")
        XCTAssertEqual(draft.modeCeiling, "ask")
        XCTAssertEqual(draft.identity.expertise, ["bills"])
        let suggestion = try read(AgentSuggestion.self, #"{"change":{"instructions":"Be stricter.","mode_ceiling":"readonly"},"note":"Two changes."}"#)
        XCTAssertEqual(suggestion.change, AgentChange(instructions: "Be stricter.", modeCeiling: .readonly))
        XCTAssertEqual(suggestion.note, "Two changes.")
    }

    func test_recentWorkArchivedAgentsTheMainAIAndWhenAnOpinionWasAsked() throws {
        let recent = try read(AgentRecent.self, #"{"id":"s1","title":"Bills","at":1795003200,"busy":true}"#)
        XCTAssertEqual(recent.at, 1_795_003_200)
        XCTAssertTrue(recent.busy)
        let gone = try read(ArchivedAgent.self, #"{"id":"mango","name":"Mango","title":"","look":{},"at":1795000000}"#)
        XCTAssertEqual(gone.name, "Mango")
        let accounts = try read(ModelAccounts.self, #"{"accounts":[],"presets":[],"clis":[],"main":{"account":null,"name":"Claude","model":"m"}}"#)
        XCTAssertEqual(accounts.main, MainAI(name: "Claude", model: "m"))
        let older = try read(ModelAccounts.self, #"{"accounts":[],"presets":[],"clis":[]}"#)
        XCTAssertNil(older.main)
        let opinion = try read(OpinionSummary.self, #"{"id":"o1","question":"Q","stage":"done","voices":["A"],"differ":0,"at":1795003200}"#)
        XCTAssertEqual(opinion.at, 1_795_003_200)
    }

    func test_aChangeSendsOnlyWhatIsSet() {
        let rename = AgentDeskRequest.change(agent: "mango", AgentChange(name: "Papaya")).wire
        XCTAssertEqual(rename.method, "POST")
        XCTAssertEqual(rename.path, "/agents/mango")
        XCTAssertEqual(rename.body, .object(["name": .string("Papaya")]))
        let clear = AgentDeskRequest.change(agent: "mango", AgentChange(model: "", account: "")).wire
        XCTAssertEqual(clear.body, .object(["model": .string(""), "account": .string("")]))
        XCTAssertEqual(AgentDeskRequest.deleteArchived("mango").wire.method, "DELETE")
        XCTAssertEqual(AgentDeskRequest.restore("mango").wire.path, "/archived-agents/mango/restore")
        XCTAssertEqual(AgentDeskRequest.pick(goal: "x").wire.path, "/agent-picks")
    }
}
