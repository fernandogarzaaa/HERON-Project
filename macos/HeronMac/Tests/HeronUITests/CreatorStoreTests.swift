import XCTest
import HeronAvatar
import HeronCore
@testable import HeronUI

@MainActor
final class CreatorStoreTests: XCTestCase {
    private func client() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "fixture", backgroundOwner: true, version: "test"),
                          now: Date(timeIntervalSince1970: 1_795_003_200))
    }

    private nonisolated static let list = Data(#"{"looks":[{"id":"juno","name":"June","look":{"body":"cat"}}]}"#.utf8)
    private nonisolated static let reply = Data(##"{"id":"juno","name":"June","look":{"body":"person","build":"round","skin":"s4","color":"#204060","outfit":"rose","wear":"backpack","hair":"bun","hat":"cap","glasses":"round","face":"blush","desk":"duck","mark":"star"}}"##.utf8)

    private nonisolated static func replacement(_ look: AgentLook?) throws -> OfficeRequest {
        let original = try JSONDecoder().decode(AgentLooks.self, from: list)
        return .replaceLook(agent: "juno", expected: try XCTUnwrap(original.looks.first?.look), next: look)
    }

    func testConfirmedRowPreservesNameAndEveryField() async throws {
        let core = client()
        let next = try JSONDecoder().decode(AgentLooks.Row.self, from: Self.reply).look
        core.interceptOffice { request in
            if request == .looks { return Self.list }
            guard try request == Self.replacement(next) else { throw CoreError.failed("Wrong character") }
            return Self.reply
        }
        let store = LooksStore(client: core)
        await store.load()
        let original = try XCTUnwrap(store.look(of: "juno"))
        let result = await store.saveCreator(agent: "juno", expected: original, next: next)
        XCTAssertEqual(result, .saved(next))
        XCTAssertEqual(store.look(of: "juno"), next)
        XCTAssertEqual(store.rows.first?.name, "June")
        XCTAssertThrowsError(try CreatorReceipt.read(Self.reply, agent: "heron", requested: next))
        XCTAssertThrowsError(try CreatorReceipt.read(Self.reply, agent: "juno", requested: original))
    }

    func testStaleDraftDoesNotOverwriteAndResetUsesServerDefault() async throws {
        let core = client()
        core.interceptOffice { request in
            if request == .looks { return Self.list }
            guard try request == Self.replacement(nil) else { throw CoreError.failed("Unexpected write") }
            return Self.reply
        }
        let store = LooksStore(client: core)
        let conflict = await store.saveCreator(agent: "juno", expected: AgentLook(), next: AgentLook())
        let cat = try XCTUnwrap(store.look(of: "juno"))
        XCTAssertEqual(conflict, .changed(cat))
        let reset = await store.saveCreator(agent: "juno", expected: cat, next: nil)
        let restored = try JSONDecoder().decode(AgentLooks.Row.self, from: Self.reply)
        XCTAssertEqual(reset, .saved(restored.look))
        XCTAssertEqual(store.look(of: "juno"), restored.look)
    }

    func testSaveCannotReplaceAnEditBetweenReadAndWrite() async throws {
        let core = client()
        let store = LooksStore(client: core)
        await store.load()
        let original = try XCTUnwrap(store.look(of: "heron"))
        var remote = original
        remote.hat = "chef"
        var mine = original
        mine.hat = "graduate"
        core.interceptOffice { [weak core, remote] request in
            guard let core, request != .looks else { return nil }
            core.interceptOffice(nil)
            _ = try await core.office(.wear(agent: "heron", remote))
            return nil
        }
        let result = await store.saveCreator(agent: "heron", expected: original, next: mine)
        XCTAssertEqual(result, .changed(remote))
        XCTAssertEqual(store.look(of: "heron"), remote)
        let reopened = LooksStore(client: core)
        await reopened.load()
        XCTAssertEqual(reopened.look(of: "heron"), remote)
        let retry = await reopened.saveCreator(agent: "heron", expected: remote, next: mine)
        XCTAssertEqual(retry, .saved(mine))
        await store.load()
        XCTAssertEqual(store.look(of: "heron"), mine)
    }

    func testWearCannotReplaceALookTheStoreHasNotSeen() async throws {
        let core = client()
        let store = LooksStore(client: core)
        await store.load()
        let original = try XCTUnwrap(store.look(of: "heron"))
        var remote = original
        remote.hat = "chef"
        var mine = original
        mine.hat = "graduate"
        _ = try await core.office(.wear(agent: "heron", remote))
        let saved = await store.wear(mine, agent: "heron")
        XCTAssertFalse(saved)
        XCTAssertNotNil(store.failure(for: "heron"))
        XCTAssertEqual(store.look(of: "heron"), remote)
        let reopened = LooksStore(client: core)
        await reopened.load()
        XCTAssertEqual(reopened.look(of: "heron"), remote)
    }

    func testRemoteLookDuringWearSurvivesTheReply() async throws {
        let core = client()
        let store = LooksStore(client: core)
        await store.load()
        let original = try XCTUnwrap(store.look(of: "heron"))
        var remote = original
        remote.hat = "chef"
        var mine = original
        mine.hat = "graduate"
        core.interceptOffice { [weak core, remote] request in
            guard let core, request != .looks else { return nil }
            core.interceptOffice(nil)
            _ = try await core.office(.wear(agent: "heron", remote))
            await store.load()
            return nil
        }
        let saved = await store.wear(mine, agent: "heron")
        XCTAssertFalse(saved)
        XCTAssertEqual(store.look(of: "heron"), remote)
        await store.load()
        XCTAssertEqual(store.look(of: "heron"), remote)
        let reopened = LooksStore(client: core)
        await reopened.load()
        XCTAssertEqual(reopened.look(of: "heron"), remote)
    }

    func testMissingReceiptLeavesConfirmedRowIntact() async throws {
        let core = client()
        core.interceptOffice { $0 == .looks ? Self.list : Data("{}".utf8) }
        let store = LooksStore(client: core)
        await store.load()
        let cat = try XCTUnwrap(store.look(of: "juno"))
        let result = await store.saveCreator(agent: "juno", expected: cat, next: AgentLook())
        guard case .failed(let message) = result else { return XCTFail("Missing receipt accepted") }
        XCTAssertFalse(message.isEmpty)
        XCTAssertEqual(store.look(of: "juno"), cat)
    }
}
