import Observation
import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class SandboxSettingsTests: XCTestCase {
    private let changed = ToolchainStatus(state: .changed, toolchains: ["stable-x"], files: ["bin/rustc", "bin/cargo"], since: 100,
                                          during: "cargo install --path .")

    private func loadedStore(toolchain: ToolchainStatus? = nil) async -> (SettingsStore, PreviewCoreClient) {
        let client = PreviewCoreClient()
        if let toolchain { client.setToolchain(toolchain) }
        let store = SettingsStore(client: client)
        await store.load()
        return (store, client)
    }

    func test_sandboxSettingsShowsChangedToolchain() async throws {
        let (store, _) = await loadedStore(toolchain: changed)
        let status = try XCTUnwrap(store.toolchain)
        XCTAssertEqual(status.state, .changed)
        XCTAssertEqual(SandboxCopy.toolchainLine(status),
                       "The Rust toolchain changed while “cargo install --path .” was running: bin/rustc, bin/cargo. Until you trust it again, sandboxed commands that run it ask first.")
        let (trustedStore, _) = await loadedStore()
        XCTAssertEqual(trustedStore.toolchain?.state, .trusted)
        XCTAssertEqual(SandboxCopy.toolchainLine(try XCTUnwrap(trustedStore.toolchain)), "The Rust toolchain is the one you trusted.")
    }

    func test_trustToolchainCallsCore() async throws {
        let (store, client) = await loadedStore(toolchain: changed)
        await store.trustToolchain()
        XCTAssertEqual(client.toolchainTrustRequests, [100], "the since the screen showed goes to the core")
        XCTAssertEqual(store.toolchain?.state, .trusted)
        XCTAssertNil(store.toolchainError)
        await store.trustToolchain()
        XCTAssertEqual(client.toolchainTrustRequests, [100], "a trusted toolchain has nothing to trust")
    }

    func test_trustRefusedAfterAnotherChangeShowsTheNewerChange() async throws {
        let (store, client) = await loadedStore(toolchain: changed)
        var newer = changed
        newer.since = 200
        newer.files = ["bin/rustdoc"]
        client.setToolchain(newer)
        await store.trustToolchain()
        XCTAssertEqual(store.toolchainError, "The toolchain changed again since you looked. Check it again before you trust it.")
        XCTAssertEqual(store.toolchain, newer, "the page now shows what changed last")
        await store.trustToolchain()
        XCTAssertEqual(client.toolchainTrustRequests, [100, 200])
        XCTAssertEqual(store.toolchain?.state, .trusted)
    }

    func test_unrestrictedModeIsTurnedOnOnlyOnceTheMacConfirmedItsOwner() async throws {
        let (store, client) = await loadedStore()
        for answer in [OwnerCheck.cancelled, .failed("Not you.")] {
            store.confirmOwner = { _ in answer }
            await store.turnOnUnrestricted()
            let state = try await client.state()
            XCTAssertFalse(state.unrestricted || store.unrestricted)
        }
        XCTAssertEqual(store.unrestrictedError, "Not you.")
        store.confirmOwner = { _ in .confirmed }
        await store.turnOnUnrestricted()
        let state = try await client.state()
        XCTAssertTrue(state.unrestricted && store.unrestricted)
        XCTAssertNil(store.unrestrictedError)
        await store.setMode(.ask)
        XCTAssertFalse(store.unrestricted, "choosing a mode ends it")
    }

    func test_theBannersTurnOffReachesSettingsToo() async throws {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.settings.load()
        model.settings.confirmOwner = { _ in .confirmed }
        await model.settings.turnOnUnrestricted()
        await model.refreshState()
        XCTAssertEqual(model.state?.unrestricted, true)
        XCTAssertEqual(model.footerLine, "Unrestricted · No sandbox")
        await model.endUnrestricted()
        XCTAssertEqual(model.state?.unrestricted, false)
        XCTAssertFalse(model.settings.unrestricted)
    }

    private func timedState() throws -> CoreState {
        let json = """
        {"name":"Sam","version":"test","model":"sample","mode":"ask","workspace":"workspace",
         "paused":false,"waiting":0,"unread":0,"memories":0,"onboarded":true,"risk_notice_accepted":true,
         "sandbox":"seatbelt","has_key":true,"unrestricted":true,
         "unrestricted_mode":{"active":true,"expires_at":1900000000,"remaining_secs":1,"expired":false}}
        """
        return try CoreWire.state(Data(json.utf8))
    }

    func test_unrestrictedExpiryChecksBothScreensAndKeepsTheWarningUntilConfirmed() async throws {
        let end = Date(timeIntervalSince1970: 1_900_000_000)
        for fails in [false, true] {
            let client = PreviewCoreClient()
            var clock = end.addingTimeInterval(-0.01)
            let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                                 userFirstName: "Sam", now: { clock })
            await model.settings.load()
            let original = try XCTUnwrap(model.settings.settings)
            if fails { client.failStateReads(with: .failed("Core unavailable.")) }
            model.receiveState(try timedState())
            let date = end.formatted(date: .abbreviated, time: .standard)
            XCTAssertTrue(UnrestrictedCopy.status(UnrestrictedCopy.banner, window: model.state?.unrestrictedMode).contains(date))
            XCTAssertTrue(UnrestrictedCopy.status(UnrestrictedCopy.on, window: model.settings.unrestrictedMode).contains(date))
            XCTAssertFalse(model.unrestrictedCheckFailed)
            clock = end
            let checked = expectation(description: "The scheduled read updates the warning")
            withObservationTracking {
                _ = model.state
                _ = model.unrestrictedCheckFailed
            } onChange: { checked.fulfill() }
            await fulfillment(of: [checked], timeout: 2)
            XCTAssertEqual(model.unrestrictedCheckFailed, fails)
            XCTAssertEqual(model.state?.unrestricted, fails)
            XCTAssertEqual(model.settings.unrestricted, fails)
            XCTAssertEqual(model.settings.state?.unrestricted, fails)
            if fails {
                XCTAssertEqual(model.settings.unrestrictedMode?.activeUntil, end)
                client.failStateReads(with: nil)
                await model.refreshState()
            }
            XCTAssertFalse(model.unrestrictedCheckFailed)
            XCTAssertEqual(model.state?.unrestricted, false)
            XCTAssertEqual(model.settings.settings, original)
            XCTAssertNil(model.settings.state?.unrestrictedMode)
        }
    }

    func test_unrestrictedChangeIsReadFromTheCoreAndFailureCanBeRetried() async throws {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.refreshState()
        try await client.setUnrestricted(true)
        client.failStateReads(with: .failed("Core unavailable."))
        let failed = expectation(description: "Surface the missed update")
        withObservationTracking {
            _ = model.unrestrictedCheckFailed
        } onChange: { failed.fulfill() }
        model.route(CoreEvent(kind: .unrestrictedChanged))
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertTrue(model.unrestrictedCheckFailed)
        client.failStateReads(with: nil)
        await model.refreshState()
        XCTAssertEqual(model.state?.unrestricted, true)
        XCTAssertFalse(model.unrestrictedCheckFailed)
        try await client.setUnrestricted(false)
        let ended = expectation(description: "The current status replaces the notice")
        withObservationTracking {
            _ = model.state
        } onChange: { ended.fulfill() }
        model.route(CoreEvent(kind: .unrestrictedChanged))
        await fulfillment(of: [ended], timeout: 2)
        XCTAssertEqual(model.state?.unrestricted, false)
        XCTAssertFalse(model.settings.unrestricted)
    }

    func test_unrestrictedPastDeadlineStillActiveDoesNotPoll() async throws {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { Date(timeIntervalSince1970: 1_900_000_001) })
        let poll = expectation(description: "Only Retry should request another check")
        poll.isInverted = true
        client.runBeforeStateReturns { poll.fulfill() }
        model.receiveState(try timedState())
        await fulfillment(of: [poll], timeout: 0.05)
        XCTAssertTrue(model.unrestrictedCheckFailed)
        XCTAssertEqual(model.state?.unrestricted, true)
        XCTAssertEqual(UnrestrictedCopy.status(UnrestrictedCopy.banner, window: nil), UnrestrictedCopy.banner)
    }

    func test_unrestrictedLateReadCannotUndoTurnOffOrModeSelection() async throws {
        for chooseMode in [false, true] {
            let client = PreviewCoreClient()
            let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                                 userFirstName: "Sam", now: { Date(timeIntervalSince1970: 1_899_999_000) })
            try await client.setUnrestricted(true)
            await model.settings.load()
            model.receiveState(try timedState())
            client.runBeforeStateReturns {
                if chooseMode { await model.setMode(.auto) } else { await model.endUnrestricted() }
            }
            await model.refreshState()
            let latest = try await client.state()
            XCTAssertFalse(latest.unrestricted)
            XCTAssertEqual(model.state?.unrestricted, false)
            XCTAssertFalse(model.settings.unrestricted)
            XCTAssertNil(model.settings.unrestrictedMode)
            XCTAssertFalse(model.unrestrictedCheckFailed)
        }
    }

    func test_unrestrictedLateSettingsLoadCannotBringBackAnEndedWindow() async throws {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             userFirstName: "Sam", now: { Date(timeIntervalSince1970: 1_899_999_000) })
        let off = try await client.state()
        try await client.setUnrestricted(true)
        model.receiveState(try timedState())
        client.runBeforeStateReturns { await model.receiveState(off) }
        await model.settings.load()
        XCTAssertEqual(model.settings.loadState, .loaded)
        XCTAssertEqual(model.state?.unrestricted, false)
        XCTAssertEqual(model.settings.settings?.unrestricted, false)
        XCTAssertEqual(model.settings.state?.unrestricted, false)
    }

    func test_workFolderEditsSurviveFailedReadsBetweenSaves() async throws {
        let (store, client) = await loadedStore()
        client.failNextSettingsRead(with: .failed("Offline"))
        let added = await store.addWorkFolder("/Projects/Code")
        XCTAssertTrue(added)
        XCTAssertEqual(store.settings?.workFolders, ["/Projects/Code"])
        await store.addWorkFolder("/Projects/Notes")
        let afterAdding = try await client.settings()
        XCTAssertEqual(afterAdding.workFolders, ["/Projects/Code", "/Projects/Notes"])

        client.failNextSettingsRead(with: .failed("Offline"))
        await store.removeWorkFolder("/Projects/Code")
        XCTAssertEqual(store.settings?.workFolders, ["/Projects/Notes"])
        await store.addWorkFolder("/Projects/Design")
        let afterRemoval = try await client.settings()
        XCTAssertEqual(afterRemoval.workFolders, ["/Projects/Notes", "/Projects/Design"])
    }

    func test_workFoldersAndCommandsOutsideTheSandboxRoundTrip() async throws {
        let (store, client) = await loadedStore()
        let added = await store.addWorkFolder("/Users/x/Code")
        XCTAssertTrue(added)
        let again = await store.addWorkFolder("/Users/x/Code")
        XCTAssertFalse(again)
        XCTAssertEqual(store.sandboxError, "/Users/x/Code is already on the list.")
        let refused = await store.addWorkFolder("Code")
        XCTAssertFalse(refused)
        XCTAssertEqual(store.sandboxError, "A work folder needs its full path: Code.")
        await store.setAskOutsideSandbox(true)
        let held = try await client.settings()
        XCTAssertEqual(held.workFolders, ["/Users/x/Code"])
        XCTAssertTrue(held.askOutsideSandbox)
        await store.removeWorkFolder("/Users/x/Code")
        XCTAssertEqual(store.settings?.workFolders, [])
    }

    func test_egressHostListRoundTrips() async throws {
        let (store, client) = await loadedStore()
        let before = try XCTUnwrap(store.settings?.egressAllow)
        let added = await store.addEgressHost("  *.example.com ")
        XCTAssertTrue(added)
        XCTAssertEqual(store.settings?.egressAllow, before + ["*.example.com"])
        XCTAssertEqual(client.sandboxRequests.last?.hosts, before + ["*.example.com"])
        let reloaded = try await client.settings()
        XCTAssertEqual(reloaded.egressAllow, before + ["*.example.com"], "the core holds it")
        await store.removeEgressHost("*.example.com")
        XCTAssertEqual(store.settings?.egressAllow, before)
        let afterRemoval = try await client.settings().egressAllow
        XCTAssertEqual(afterRemoval, before)
    }

    func test_whatIsTypedWhileAHostOrPortIsAddedStays() async throws {
        let (store, _) = await loadedStore()
        store.hostDraft = "a.example"
        withObservationTracking { _ = store.isChangingSandbox } onChange: { MainActor.assumeIsolated { store.hostDraft = "b.example" } }
        await store.addDraftedHost()
        XCTAssertEqual(store.settings?.egressAllow.last, "a.example")
        XCTAssertEqual(store.hostDraft, "b.example")
        store.portDraft = "5432"
        withObservationTracking { _ = store.isChangingSandbox } onChange: { MainActor.assumeIsolated { store.portDraft = "8080" } }
        await store.addDraftedPort()
        XCTAssertEqual(store.settings?.denyLocalPorts, [5432])
        XCTAssertEqual(store.portDraft, "8080")
        await store.addDraftedPort()
        XCTAssertEqual(store.portDraft, "", "an added port leaves the field")
    }

    func test_sandboxChangesKeepTheOtherValues() async throws {
        let (store, client) = await loadedStore()
        let hosts = try XCTUnwrap(store.settings?.egressAllow)
        await store.addDeniedPort("5432")
        XCTAssertEqual(client.sandboxRequests.last, PreviewSandboxRequest(egress: "allowlist", hosts: hosts, denyPorts: [5432], maxRepeats: 4))
        await store.setEgress("open")
        XCTAssertEqual(client.sandboxRequests.last, PreviewSandboxRequest(egress: "open", hosts: hosts, denyPorts: [5432], maxRepeats: 4))
        XCTAssertEqual(store.settings?.egress, "open")
        await store.removeDeniedPort(5432)
        XCTAssertEqual(store.settings?.denyLocalPorts, [])
    }

    func test_refusedHostShowsTheCoresSentenceAndChangesNothing() async throws {
        let (store, _) = await loadedStore()
        let before = store.settings?.egressAllow
        let added = await store.addEgressHost("not a host")
        XCTAssertFalse(added)
        XCTAssertEqual(store.sandboxError, "Not a host name: not a host.")
        XCTAssertEqual(store.settings?.egressAllow, before)
        _ = await store.addEgressHost("github.com")
        XCTAssertEqual(store.sandboxError, "github.com is already on the list.")
    }

    func test_badPortIsRefusedBeforeAnyRequest() async throws {
        let (store, client) = await loadedStore()
        for text in ["0", "65536", "http", ""] {
            let added = await store.addDeniedPort(text)
            XCTAssertFalse(added, text)
        }
        XCTAssertEqual(store.sandboxError, "Enter a port from 1 to 65535.")
        XCTAssertTrue(client.sandboxRequests.isEmpty)
    }

    func test_toolchainRouteFailureLeavesTheRestOfSettingsLoaded() async throws {
        let client = PreviewCoreClient()
        client.failNextToolchainRead(with: .failed("The toolchain check stopped."))
        let store = SettingsStore(client: client)
        await store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertNil(store.toolchain)
        XCTAssertEqual(store.toolchainError, "The toolchain check stopped.")
    }
}
