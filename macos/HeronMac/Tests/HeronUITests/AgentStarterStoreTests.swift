import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class AgentStarterStoreTests: XCTestCase {
    private func makeClient() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
    }

    private func decode(_ json: String) throws -> AgentStarter {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(AgentStarter.self, from: Data(json.utf8))
    }

    func testChoosingAStarterPrefillsTheDefaultNameUntilTheOwnerTypes() throws {
        let store = AgentsStore(client: makeClient())
        let vex = try decode(#"{"id":"trader","title":"Trader Bot","personality":"Careful.","expertise":["markets"],"instructions":"Paper first.","default_name":"Vex","suggested_ceiling":"ask"}"#)
        let atlas = try decode(#"{"id":"orchestrator","title":"Orchestrator","personality":"Clear.","expertise":["planning"],"instructions":"Route work.","default_name":"Atlas","suggested_ceiling":"ask"}"#)
        store.choose(vex)
        XCTAssertEqual(store.newName, "Vex")
        store.choose(atlas)
        XCTAssertEqual(store.newName, "Atlas", "another starter can replace a name the owner has not edited")
        store.noteNameTyped("Mango")
        store.choose(vex)
        XCTAssertEqual(store.newName, "Mango", "a name the owner typed stays")
    }

    func testAStarterCeilingIsClampedAndNeverRaisesToAutoOrYolo() async throws {
        let client = makeClient()
        _ = try await client.addAgent(name: "Mango")
        let store = AgentsStore(client: client)
        await store.load()
        store.beginEdit(try XCTUnwrap(store.agents.first { $0.id == "mango" }), desktop: .yolo)
        let sage = try decode(#"{"id":"reviewer","title":"QA & Security Auditor","personality":"Sceptical.","expertise":["security"],"instructions":"Stay read-only.","default_name":"Sage","suggested_ceiling":"readonly"}"#)
        store.start(from: sage)
        XCTAssertEqual(store.draftCeiling, .readonly)
        let loose = try decode(#"{"id":"builder","title":"Dev Bot","personality":"Direct.","expertise":["code"],"instructions":"Ship small.","suggested_ceiling":"yolo"}"#)
        store.start(from: loose)
        XCTAssertEqual(store.draftCeiling, .readonly, "an unsaved read-only draft is not raised back to ask")
        store.draftCeiling = store.draftCeiling.clamped(to: .readonly)
        XCTAssertEqual(store.draftCeiling, .readonly)
    }

    func testApplyingAnAskStarterKeepsAnUnsavedReadonlyDraft() async throws {
        let client = makeClient()
        _ = try await client.addAgent(name: "Mango")
        let store = AgentsStore(client: client)
        await store.load()
        store.beginEdit(try XCTUnwrap(store.agents.first { $0.id == "mango" }), desktop: .ask)
        XCTAssertEqual(store.draftCeiling, .ask)
        let sage = try decode(#"{"id":"reviewer","title":"QA & Security Auditor","personality":"Sceptical.","expertise":["security"],"instructions":"Stay read-only.","suggested_ceiling":"readonly"}"#)
        store.start(from: sage)
        XCTAssertEqual(store.draftCeiling, .readonly)
        let planner = try decode(#"{"id":"planner","title":"VA & Planner","personality":"Calm.","expertise":["planning"],"instructions":"Plan the day.","suggested_ceiling":"ask"}"#)
        store.start(from: planner)
        XCTAssertEqual(store.draftCeiling, .readonly, "applying an ask starter onto an unsaved readonly draft keeps readonly")
    }

    func testApplyingAnAskStarterDoesNotRaiseAReadonlyAgent() async throws {
        let client = makeClient()
        let mango = try await client.addAgent(name: "Mango")
        _ = try await client.editAgent(id: mango.id, instructions: "", ceiling: .readonly)
        let store = AgentsStore(client: client)
        await store.load()
        store.beginEdit(try XCTUnwrap(store.agents.first { $0.id == "mango" }), desktop: .ask)
        XCTAssertEqual(store.draftCeiling, .readonly)
        let planner = try decode(#"{"id":"planner","title":"VA & Planner","personality":"Calm.","expertise":["planning"],"instructions":"Plan the day.","default_name":"Juniper","suggested_ceiling":"ask"}"#)
        store.start(from: planner)
        XCTAssertEqual(store.draftCeiling, .readonly, "a read-only agent stays read-only")
        XCTAssertEqual(store.draftTitle, "VA & Planner")
    }

    func testClearingAStarterReturnsToABlankCustomBot() throws {
        let store = AgentsStore(client: makeClient())
        let vex = try decode(#"{"id":"trader","title":"Trader Bot","personality":"Careful.","expertise":["markets"],"instructions":"Paper first.","default_name":"Vex","suggested_ceiling":"ask"}"#)
        store.choose(vex)
        XCTAssertEqual(store.selectedStarter?.id, "trader")
        store.clearStarter()
        XCTAssertNil(store.selectedStarter)
        XCTAssertEqual(store.newName, "")
        store.noteNameTyped("Mango")
        store.choose(vex)
        store.clearStarter()
        XCTAssertEqual(store.newName, "Mango", "a name the owner typed stays after clearing the template")
    }

    func testAddingFromAStarterSavesIdentityAndASafeCeiling() async throws {
        let client = makeClient()
        let store = AgentsStore(client: client)
        await store.load()
        let sage = try decode(#"{"id":"reviewer","title":"QA & Security Auditor","personality":"Sceptical but kind.","expertise":["security"],"instructions":"Stay read-only.","default_name":"Sage","look":{"body":"rabbit","color":"cream"},"suggested_ceiling":"readonly","suggested_apps":["github"]}"#)
        store.choose(sage)
        await store.add(desktop: .ask)
        XCTAssertNil(store.saveError)
        let saved = try XCTUnwrap(store.agents.first { $0.id == "sage" })
        XCTAssertEqual(saved.identity.title, "QA & Security Auditor")
        XCTAssertEqual(saved.instructions, "Stay read-only.")
        XCTAssertEqual(saved.modeCeiling, .readonly)
        XCTAssertEqual(store.newName, "")
        XCTAssertNil(store.selectedStarter)
    }

    func testAtomicCreateFromAReadonlyStarterPersistsCeilingAndSkills() async throws {
        let client = makeClient()
        let store = AgentsStore(client: client)
        await store.load()
        let scout = try decode(#"{"id":"researcher","title":"Research & Analyst","personality":"Curious.","expertise":["sources"],"instructions":"Look things up.","default_name":"Scout","look":{"body":"dog","color":"cream"},"skills":["research/brief","research/compare"],"suggested_ceiling":"readonly"}"#)
        store.choose(scout)
        await store.add(desktop: .ask)
        XCTAssertNil(store.saveError)
        let saved = try XCTUnwrap(store.agents.first { $0.id == "scout" })
        XCTAssertEqual(saved.modeCeiling, .readonly)
        XCTAssertEqual(saved.instructions, "Look things up.\n\nRecommended skills: research/brief, research/compare")
        XCTAssertEqual(saved.identity.title, "Research & Analyst")
    }

    func testAFailedCreateLeavesTheListUnchanged() async throws {
        let client = makeClient()
        let store = AgentsStore(client: client)
        await store.load()
        let before = store.agents.map(\.id)
        store.noteNameTyped("Heron")
        await store.add(desktop: .ask)
        XCTAssertNotNil(store.saveError)
        XCTAssertEqual(store.agents.map(\.id), before)
    }
}
