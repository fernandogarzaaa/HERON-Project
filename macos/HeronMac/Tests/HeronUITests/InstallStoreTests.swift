import XCTest
import HeronCore
@testable import HeronUI

/// Settings › AI accounts › Install on a missing CLI, against the `PreviewCoreClient` stub.
@MainActor
final class InstallStoreTests: XCTestCase {
    static let cursor = ProviderStatus(id: "cursor-cli", displayName: "Cursor", installed: false, version: nil, testedRange: nil,
                                       inRange: false, loggedIn: false, experimental: true, versionAccepted: false,
                                       loginCommand: "agent login", authKind: "Cursor subscription", isActive: false,
                                       install: .page(URL(string: "https://cursor.com/cli")!))

    private func makeStore() async -> (PreviewCoreClient, SettingsStore) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
        client.addProvider(Self.cursor)
        let settings = SettingsStore(client: client)
        settings.installer.pollInterval = .milliseconds(5)
        await settings.load()
        return (client, settings)
    }

    private func provider(_ id: String, in settings: SettingsStore) throws -> ProviderStatus {
        try XCTUnwrap(settings.providers.first { $0.id == id }, id)
    }

    func test_installSheetShowsCommand() async throws {
        let (client, settings) = await makeStore()
        let qwen = try provider("qwen-cli", in: settings)
        XCTAssertEqual(qwen.rowState, .notInstalled)
        settings.installer.begin(qwen)
        XCTAssertEqual(settings.installer.phase, .confirming)
        XCTAssertEqual(settings.installer.command, "npm install -g --ignore-scripts @qwen-code/qwen-code@0.30.6")
        XCTAssertTrue(InstallStore.warning.contains("third-party code"))
        XCTAssertTrue(InstallStore.warning.contains("home folder"))
        XCTAssertTrue(settings.installer.showsScriptsSkipped)
        XCTAssertFalse(settings.installer.showsScriptWarning)
        XCTAssertTrue(InstallStore.scriptsSkipped.contains("--ignore-scripts"))
        XCTAssertEqual(client.recordedInstallCalls, [], "opening the sheet runs nothing")
    }

    func test_installSheetWarnsWhenThePackageRunsScripts() async throws {
        let (_, settings) = await makeStore()
        let claude = ProviderStatus(id: "claude-cli", displayName: "Claude Code", installed: false, version: nil, testedRange: nil,
                                    inRange: false, loggedIn: false, experimental: false, versionAccepted: false,
                                    loginCommand: "claude auth login", authKind: "subscription", isActive: false,
                                    install: .command("npm install -g @anthropic-ai/claude-code@2.1.352", viaHomebrew: false, runsInstallScripts: true))
        settings.installer.begin(claude)
        XCTAssertTrue(settings.installer.showsScriptWarning)
        XCTAssertFalse(settings.installer.showsScriptsSkipped)
        XCTAssertTrue(InstallStore.scriptsWarning.contains("install scripts"))
        XCTAssertTrue(InstallStore.scriptsWarning.contains("Keychain"))
    }

    func test_installStreamsOutput() async throws {
        let (client, settings) = await makeStore()
        client.scriptInstall(lines: ["npm http fetch", "added 312 packages in 9s"])
        settings.installer.begin(try provider("qwen-cli", in: settings))
        await settings.installer.confirm()
        XCTAssertEqual(settings.installer.lines, ["npm http fetch", "added 312 packages in 9s"])
        XCTAssertEqual(settings.installer.phase, .finished(installed: true))
        XCTAssertEqual(client.recordedInstallCalls.first, "start:qwen-cli")
        XCTAssertTrue(settings.providers.first { $0.id == "qwen-cli" }?.installed == true, "the row is re-read after the install")
    }

    func testABriefFailureWhileInstallingDoesNotEndTheWatching() async throws {
        let (client, settings) = await makeStore()
        client.scriptInstall(lines: ["added 312 packages in 9s"])
        client.failInstallStatus(times: 4, with: .failed("The connection was lost."))
        settings.installer.begin(try provider("qwen-cli", in: settings))
        await settings.installer.confirm()
        XCTAssertEqual(settings.installer.phase, .finished(installed: true))
        XCTAssertEqual(settings.installer.lines, ["added 312 packages in 9s"])
    }

    func testAnInstallThatCanNoLongerBeSeenIsSaid() async throws {
        let (client, settings) = await makeStore()
        client.failInstallStatus(times: .max, with: .failed("The connection was lost."))
        settings.installer.begin(try provider("qwen-cli", in: settings))
        await settings.installer.confirm()
        XCTAssertEqual(settings.installer.phase, .failed("The connection was lost."))
        settings.installer.close()
        let before = client.recordedInstallCalls.count
        client.failInstallStatus(times: .max, with: .notFound)
        settings.installer.begin(try provider("qwen-cli", in: settings))
        await settings.installer.confirm()
        guard case .failed = settings.installer.phase else { return XCTFail("\(settings.installer.phase)") }
        XCTAssertEqual(client.recordedInstallCalls.count, before + 2, "an install the core does not know will not come back")
    }

    func test_installCancelCallsDelete() async throws {
        let (client, settings) = await makeStore()
        client.scriptInstall(lines: ["fetching"], holds: true)
        settings.installer.begin(try provider("qwen-cli", in: settings))
        let running = Task { await settings.installer.confirm() }
        for _ in 0..<400 where !client.recordedInstallCalls.contains(where: { $0.hasPrefix("status:") }) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(settings.installer.isRunning)
        await settings.installer.cancel()
        await running.value
        XCTAssertTrue(client.recordedInstallCalls.contains("cancel:qwen-cli"))
        XCTAssertEqual(settings.installer.phase, .failed("Cancelled."))
        XCTAssertTrue(settings.providers.first { $0.id == "qwen-cli" }?.installed == false)
    }

    func test_pageInstallOpensURL() async throws {
        let (client, settings) = await makeStore()
        var opened: [URL] = []
        settings.installer.openURL = { opened.append($0) }
        let cursor = try provider("cursor-cli", in: settings)
        settings.installer.begin(cursor)
        XCTAssertEqual(opened, [URL(string: "https://cursor.com/cli")!])
        XCTAssertEqual(settings.installer.phase, .idle, "a page has no sheet and nothing to run")
        XCTAssertEqual(settings.installer.waitingForPage, "cursor-cli")
        XCTAssertEqual(client.recordedInstallCalls, [])
    }

    func test_checkAgainRedetects() async throws {
        let (client, settings) = await makeStore()
        settings.installer.begin(try provider("cursor-cli", in: settings))
        await settings.installer.checkAgain()
        XCTAssertFalse(try provider("cursor-cli", in: settings).installed, "nothing changed on this Mac, so the row stays")
        XCTAssertEqual(settings.installer.waitingForPage, "cursor-cli", "still waiting until the CLI shows up")
        client.markProviderInstalled("cursor-cli")
        await settings.installer.checkAgain()
        XCTAssertTrue(try provider("cursor-cli", in: settings).installed)
        XCTAssertNil(settings.installer.waitingForPage)
    }

    func test_appBecomingActiveRereadsOnlyWhileAPageIsWaiting() async throws {
        let (client, settings) = await makeStore()
        client.markProviderInstalled("cursor-cli")
        await settings.installer.appBecameActive()
        XCTAssertFalse(try provider("cursor-cli", in: settings).installed, "no page is waiting, so activation reads nothing")
        settings.installer.begin(try provider("cursor-cli", in: settings))
        await settings.installer.appBecameActive()
        XCTAssertTrue(try provider("cursor-cli", in: settings).installed)
        XCTAssertNil(settings.installer.waitingForPage)
    }

    func test_installOffersSignIn() async throws {
        let (_, settings) = await makeStore()
        settings.installer.begin(try provider("qwen-cli", in: settings))
        XCTAssertNil(settings.installer.signInCommand, "nothing to sign in to before it is installed")
        await settings.installer.confirm()
        XCTAssertEqual(settings.installer.signInCommand, "qwen")
    }

    func test_aRunningInstallCannotBeClosedOrStartedTwice() async throws {
        let (client, settings) = await makeStore()
        client.scriptInstall(lines: [], holds: true)
        settings.installer.begin(try provider("qwen-cli", in: settings))
        let running = Task { await settings.installer.confirm() }
        for _ in 0..<400 where !settings.installer.isRunning { try await Task.sleep(for: .milliseconds(5)) }
        settings.installer.close()
        XCTAssertTrue(settings.installer.isRunning)
        settings.installer.begin(try provider("qwen-cli", in: settings))
        XCTAssertTrue(settings.installer.isRunning)
        await settings.installer.cancel()
        await running.value
    }
}
