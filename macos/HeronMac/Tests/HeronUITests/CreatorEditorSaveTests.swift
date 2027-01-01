import XCTest
import HeronAvatar
import HeronCore
@testable import HeronUI

@MainActor
final class CreatorEditorSaveTests: XCTestCase {
    private actor Requests {
        private(set) var all: [OfficeRequest] = []
        func record(_ request: OfficeRequest) { all.append(request) }
    }

    private func client() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "fixture", backgroundOwner: true, version: "test"),
                          now: Date(timeIntervalSince1970: 1_795_003_200))
    }

    func testPairedEditDuringOfficeRefreshSupersedesBothReceiptAndConflict() async throws {
        for alreadyChanged in [false, true] {
            let core = client()
            let office = OfficeStore(client: core)
            let store = office.looks
            await store.load()
            let original = try XCTUnwrap(store.look(of: "heron"))
            var mine = original, first = original, latest = original
            mine.wear = "backpack"
            first.wear = "tie"
            latest.wear = "cape"
            if alreadyChanged { _ = try await core.office(.wear(agent: "heron", first)) }
            core.interceptOffice { [weak core, latest] request in
                if request == .now { _ = try await core?.office(.wear(agent: "heron", latest)) }
                return nil
            }
            let editor = LookEditor(store: store, agent: "heron", name: "Heron", fallback: original) {
                XCTAssertEqual(store.look(of: "heron"), alreadyChanged ? first : mine)
                await office.load()
            }
            let result = await editor.save(expected: original, next: mine)
            XCTAssertEqual(office.now.agents.first { $0.id == "heron" }?.look, latest)
            XCTAssertEqual(store.look(of: "heron"), latest)
            XCTAssertEqual(result, .changed(latest))
        }
    }

    func testSettingsChecksTheSavedLookWithoutAVisitEvent() async throws {
        let core = client(), remote = client()
        let store = LooksStore(client: core)
        await store.load()
        let original = try XCTUnwrap(store.look(of: "heron"))
        var mine = original, paired = original
        mine.hat = "cap"
        paired.hat = "chef"
        let requests = Requests()
        core.interceptOffice { [paired] request in
            await requests.record(request)
            let response = try await remote.office(request)
            if case .replaceLook = request {
                _ = try await remote.office(.wear(agent: "heron", paired))
            }
            return response
        }
        let editor = LookEditor(store: store, agent: "heron", name: "Heron", fallback: original) {}
        let result = await editor.save(expected: original, next: mine)
        XCTAssertEqual(result, .changed(paired))
        XCTAssertEqual(store.look(of: "heron"), paired)
        let sent = await requests.all
        XCTAssertEqual(sent, [.looks, .replaceLook(agent: "heron", expected: original, next: mine), .looks])
    }

    func testFailedRefreshCannotConfirmTheReceipt() async throws {
        let core = client()
        let office = OfficeStore(client: core)
        await office.looks.load()
        let original = try XCTUnwrap(office.looks.look(of: "heron"))
        var mine = original
        mine.hat = "cap"
        let editor = LookEditor(store: office.looks, agent: "heron", name: "Heron", fallback: original) {
            await office.load()
            core.interceptOffice { request in
                if request == .looks { throw CoreError.failed("Offline") }
                return nil
            }
        }
        let result = await editor.save(expected: original, next: mine)
        XCTAssertEqual(office.now.agents.first { $0.id == "heron" }?.look, mine)
        guard case .failed = result else { return XCTFail("Used the cached receipt after a failed refresh") }
    }

    func testVisitChangeDuringVerificationUsesTheNewerLook() async throws {
        let core = client()
        let store = LooksStore(client: core)
        await store.load()
        let original = try XCTUnwrap(store.look(of: "heron"))
        var mine = original, paired = original
        mine.hat = "cap"
        paired.hat = "chef"
        let editor = LookEditor(store: store, agent: "heron", name: "Heron", fallback: original) {
            core.interceptOffice { [weak core, weak store, paired] request in
                guard request == .looks, let core else { return nil }
                core.interceptOffice(nil)
                let stale = try await core.office(.looks)
                _ = try await core.office(.wear(agent: "heron", paired))
                await store?.load()
                return stale
            }
        }
        let result = await editor.save(expected: original, next: mine)
        XCTAssertEqual(result, .changed(paired))
        XCTAssertEqual(store.look(of: "heron"), paired)
    }

    func testRepeatedVisitChangesCannotKeepTheEditorBusy() async throws {
        let core = client(), remote = client()
        let store = LooksStore(client: core)
        await store.load()
        let original = try XCTUnwrap(store.look(of: "heron"))
        var mine = original, first = original, latest = original
        mine.hat = "cap"
        first.hat = "chef"
        latest.hat = "wizard"
        let requests = Requests()
        core.interceptOffice { [weak store, first, latest] request in
            let response = try await remote.office(request)
            guard request == .looks else { return response }
            await requests.record(request)
            let reads = await requests.all.count
            if reads == 2 || reads == 3 {
                _ = try await remote.office(.wear(agent: "heron", reads == 2 ? first : latest))
                await store?.load()
            }
            return response
        }
        let editor = LookEditor(store: store, agent: "heron", name: "Heron", fallback: original) {}
        let result = await editor.save(expected: original, next: mine)
        let reads = await requests.all.count
        XCTAssertTrue((3...4).contains(reads), "Expected one preflight, two checks and at most one deferred read")
        guard case .failed(let reason) = result else { return XCTFail("Confirmed an unstable look") }
        XCTAssertFalse(reason.isEmpty)
        let retry = await editor.save(expected: latest, next: mine)
        XCTAssertEqual(retry, .saved(mine))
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
