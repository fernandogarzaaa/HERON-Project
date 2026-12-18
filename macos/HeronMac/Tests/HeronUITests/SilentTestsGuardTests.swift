import XCTest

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
        let marked = ["AVSpeechSynthesizer()", "AVAudioEngine()"]
        let unguarded = try sources(in: "HeronUI")
            .filter { file in marked.contains { file.text.contains($0) } && !file.text.contains("SystemSideEffects.refuse") }
            .map(\.name)
        XCTAssertEqual(unguarded, [], "call SystemSideEffects.refuse before the real engine or synthesizer is built")
    }
}
