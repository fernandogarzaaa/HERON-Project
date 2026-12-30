import XCTest
import HeronAvatar
import HeronCore
@testable import HeronUI

@MainActor
final class CreatorEditorSaveTests: XCTestCase {
    private func client() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "fixture", backgroundOwner: true, version: "test"),
                          now: Date(timeIntervalSince1970: 1_795_003_200))
    }

    func testPairedEditDuringOfficeRefreshSupersedesBothReceiptAndConflict() async throws {
        for alreadyChanged in [false, true] {
            let core = client()
            let store = LooksStore(client: core)
            await store.load()
            let original = try XCTUnwrap(store.look(of: "heron"))
            var mine = original, first = original, latest = original
            mine.wear = "backpack"
            first.wear = "tie"
            latest.wear = "cape"
            if alreadyChanged { _ = try await core.office(.wear(agent: "heron", first)) }
            let editor = LookEditor(store: store, agent: "heron", name: "Heron", fallback: original) {
                XCTAssertEqual(store.look(of: "heron"), alreadyChanged ? first : mine)
                _ = try? await core.office(.wear(agent: "heron", latest))
                await store.load()
            }
            let result = await editor.save(expected: original, next: mine)
            XCTAssertEqual(store.look(of: "heron"), latest)
            XCTAssertEqual(result, .changed(latest))
        }
    }

    func testRefreshOfAnotherCharacterDoesNotInvalidateTheReceipt() async throws {
        let core = client()
        let agent = try await core.addAgent(name: "Mango")
        let store = LooksStore(client: core)
        await store.load()
        let original = try XCTUnwrap(store.look(of: agent.id))
        var mine = original, other = AgentLook()
        mine.hat = "beanie"
        other.hat = "cap"
        let editor = LookEditor(store: store, agent: agent.id, name: agent.name, fallback: original) {
            _ = try? await core.office(.wear(agent: "heron", other))
            await store.load()
        }
        let result = await editor.save(expected: original, next: mine)
        XCTAssertEqual(result, .saved(mine))
        XCTAssertEqual(store.look(of: agent.id), mine)
        XCTAssertEqual(store.look(of: "heron"), other)
    }

    func testArchivedCharacterCannotConfirmAgainstTheFallbackLook() async throws {
        let core = client()
        let agent = try await core.addAgent(name: "Mango")
        let store = LooksStore(client: core)
        await store.load()
        let original = try XCTUnwrap(store.look(of: agent.id))
        var mine = original
        mine.hat = "cap"
        let editor = LookEditor(store: store, agent: agent.id, name: agent.name, fallback: mine) {
            try? await core.archiveAgent(id: agent.id)
            await store.load()
        }
        let result = await editor.save(expected: original, next: mine)
        XCTAssertNil(store.look(of: agent.id))
        guard case .failed = result else { return XCTFail("Saved an archived character") }
    }
}
