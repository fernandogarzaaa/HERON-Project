import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Views and engines must not reach the speaker, the microphone or the browser on their own. The real ones are wired
/// only by the app target, so a test run never speaks or opens a page (the 2026-12 overnight incident).
final class SilentTestsGuardTests: XCTestCase {
    private func sources(in target: String) throws -> [(name: String, text: String)] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = root.appendingPathComponent("Sources/\(target)")
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil))
        return try walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map {
            ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8))
        }
    }

    func test_noHeronUIFileOpensThePageInTheRealBrowser() throws {
        let offenders = try sources(in: "HeronUI").filter { $0.text.contains("NSWorkspace.shared.open(") }.map(\.name)
        XCTAssertEqual(offenders, [], "open pages through the injected URLOpener; only the app target owns NSWorkspace")
    }

    func test_everyFileThatBuildsARealSpeakerOrSynthesizerRefusesUnderTests() throws {
        let marked = ["AVSpeechSynthesizer()", "AVAudioEngine()", "AudioDeviceCreateIOProcIDWithBlock("]
        let unguarded = try sources(in: "HeronUI")
            .filter { file in marked.contains { file.text.contains($0) } && !file.text.contains("SystemSideEffects.refuse") }
            .map(\.name)
        XCTAssertEqual(unguarded, [], "call SystemSideEffects.refuse before the real engine or synthesizer is built")
    }
}

@MainActor
final class SilentSideEffectsTests: XCTestCase {
    private func makeModel() async -> (PreviewCoreClient, AppModel) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        client.addProvider(InstallProofRenderTests.cursor)
        await model.settings.load()
        return (client, model)
    }

    func test_installingAPageProviderRecordsTheUrlAndOpensNothing() async throws {
        let (_, model) = await makeModel()
        let cursor = try XCTUnwrap(model.settings.providers.first { $0.id == "cursor-cli" })
        let content = SettingsTabContent(model: model, tab: .model)
            .environment(\.heronURLOpener, model.urlOpener)
            .frame(width: 720, height: 640)
        _ = try Snapshot.renderHosted(content, size: CGSize(width: 720, height: 640), dark: false)
        model.settings.installer.begin(cursor)
        XCTAssertEqual(model.urlOpener.recorded, [URL(string: "https://cursor.com/cli")!])
        XCTAssertEqual(model.settings.installer.waitingForPage, "cursor-cli")
    }

    func test_theDefaultOpenerRecordsAndOpensNothing() {
        let opener = URLOpener()
        let url = URL(string: "https://example.com/x")!
        XCTAssertTrue(opener.open(url))
        XCTAssertEqual(opener.recorded, [url])
    }

    func test_anOpenerHandlerIsCalledOnlyWhenOneIsGiven() {
        let seen = LockedURLs()
        let opener = URLOpener { seen.append($0); return false }
        let url = URL(string: "https://example.com/y")!
        XCTAssertFalse(opener.open(url))
        XCTAssertEqual(seen.values, [url])
    }

    func test_theMacsVoiceRefusesUnderTestWithoutTheAudibleSwitch() async {
        let before = SystemSideEffects.refusals.count
        do {
            _ = try await SystemVoiceRenderer().render("Hello.")
            XCTFail("the real voice must not render under test")
        } catch let error as SystemSideEffects.Refused {
            XCTAssertTrue(error.localizedDescription.contains(SystemSideEffects.audibleVariable))
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(SystemSideEffects.refusals.count, before + 1)
    }

    func test_theSharedEngineAndMicrophoneRefuseUnderTestWithoutTheAudibleSwitch() {
        XCTAssertThrowsError(try SharedAudioEngine().startPlayback())
        XCTAssertThrowsError(try SharedAudioEngine().startCapture { _ in })
    }

    func test_theAudibleSwitchLetsHardwareThrough() {
        let env = ["XCTestConfigurationFilePath": "/x", "HERON_AUDIBLE_TESTS": "1"]
        XCTAssertNoThrow(try SystemSideEffects.refuse("speaker", environment: env))
        XCTAssertThrowsError(try SystemSideEffects.refuse("speaker", environment: ["XCTestConfigurationFilePath": "/x"]))
        XCTAssertThrowsError(try SystemSideEffects.refuse("speaker", environment: [:]), "XCTestCase is loaded, so this process is a test run")
    }

    func test_speakingThroughTheDefaultAppModelStaysSilent() async {
        let (client, model) = await makeModel()
        client.setSpeech(.unavailable("Kokoro isn't on this Mac"))
        let before = SystemSideEffects.refusals.count
        await model.audio.speak("Hello.")
        XCTAssertGreaterThanOrEqual(SystemSideEffects.refusals.count, before + 1, "the real voice was asked and refused, not heard")
    }
}

private final class LockedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    var values: [URL] { lock.withLock { stored } }
    func append(_ url: URL) { lock.withLock { stored.append(url) } }
}
