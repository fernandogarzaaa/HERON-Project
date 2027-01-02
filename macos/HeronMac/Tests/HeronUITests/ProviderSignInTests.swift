import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Signing in to Claude Code or Codex from Settings and the first-run guide, against a made-up core.
@MainActor
final class ProviderSignInTests: XCTestCase {
    /// What the made-up core answers, one step at a time. The last one stays.
    private final class Steps: @unchecked Sendable {
        private let lock = NSLock()
        private var left: [String]
        private var seen: [TeamRequest] = []
        init(_ steps: [String]) { left = steps }
        func next(_ request: TeamRequest) -> String {
            lock.withLock {
                seen.append(request)
                return left.count > 1 ? left.removeFirst() : left[0]
            }
        }
        func note(_ request: TeamRequest) { lock.withLock { seen.append(request) } }
        func put(_ steps: [String]) { lock.withLock { left = steps } }
        var requests: [TeamRequest] { lock.withLock { seen } }
    }

    private nonisolated static func step(_ phase: String, of id: String = "codex-cli", url: String? = nil, takesCode: Bool = false, error: String? = nil) -> String {
        func text(_ s: String?) -> String { s.map { "\"\($0)\"" } ?? "null" }
        return "{\"account\":\"provider:\(id)\",\"method\":\"x\",\"phase\":\"\(phase)\",\"url\":\(text(url)),\"code\":null,\"takes_code\":\(takesCode),\"error\":\(text(error))}"
    }

    private func makeModel(_ steps: Steps) async -> (PreviewCoreClient, AppModel) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
        client.interceptTeams { request in
            switch request {
            case .providerSignIn, .providerSignInStatus: return Data(steps.next(request).utf8)
            case .providerSignInCode, .cancelProviderSignIn:
                steps.note(request)
                return Data("{}".utf8)
            default: return nil
            }
        }
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.settings.signIn.pollInterval = .milliseconds(5)
        await model.settings.load()
        return (client, model)
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<600 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), what)
    }

    func testOnlyClaudeAndChatGPTSignInHere() async throws {
        let steps = Steps([Self.step("starting")])
        let (_, model) = await makeModel(steps)
        XCTAssertEqual(Set(model.settings.providers.filter(\.signsInHere).map(\.id)), ["claude-cli", "codex-cli"])
        for other in ["antigravity-cli", "gemini-cli", "opencode-cli"] { await model.settings.signIn.begin(other) }
        XCTAssertTrue(steps.requests.isEmpty)
    }

    func testASignInIsFollowedToItsEnd() async throws {
        let steps = Steps([Self.step("starting"), Self.step("waiting", url: "https://auth.openai.com/x")])
        let (_, model) = await makeModel(steps)
        let store = model.settings.signIn!
        let run = Task { await store.begin("codex-cli") }
        try await wait("the page is ready") { store.progress?.phase == "waiting" }
        XCTAssertEqual(store.progress?.url, "https://auth.openai.com/x")
        await store.begin("claude-cli")
        XCTAssertEqual(store.providerID, "codex-cli", "one at a time")
        steps.put([Self.step("checking"), Self.step("done")])
        await run.value
        XCTAssertFalse(store.isOpen)
        XCTAssertTrue(store.problems.isEmpty)
        XCTAssertEqual(steps.requests.filter { $0 == .providerSignIn("codex-cli") }.count, 1)
    }

    func testTheCodeGoesToTheAppAndIsForgotten() async throws {
        let steps = Steps([Self.step("waiting", of: "claude-cli", url: "https://claude.ai/x", takesCode: true)])
        let (_, model) = await makeModel(steps)
        let store = model.settings.signIn!
        let run = Task { await store.begin("claude-cli") }
        try await wait("the page is ready") { store.progress?.takesCode == true }
        XCTAssertFalse(store.canSendCode)
        store.code = " abc#1 "
        await store.sendCode()
        XCTAssertEqual(store.code, "")
        XCTAssertTrue(steps.requests.contains(.providerSignInCode("claude-cli", "abc#1")))
        steps.put([Self.step("done", of: "claude-cli")])
        await run.value
    }

    func testAFailureIsSaidAndACancelIsNot() async throws {
        let steps = Steps([Self.step("failed", error: "The sign-in did not finish. Try again.")])
        let (_, model) = await makeModel(steps)
        let store = model.settings.signIn!
        await store.begin("codex-cli")
        XCTAssertEqual(store.problems["codex-cli"], "The sign-in did not finish. Try again.")
        steps.put([Self.step("waiting", url: "https://auth.openai.com/x")])
        let run = Task { await store.begin("codex-cli") }
        try await wait("the page is ready") { store.progress?.phase == "waiting" }
        XCTAssertNil(store.problems["codex-cli"], "a new try clears the old reason")
        steps.put([Self.step("failed", error: "Cancelled.")])
        await store.cancel()
        await run.value
        XCTAssertTrue(steps.requests.contains(.cancelProviderSignIn("codex-cli")))
        XCTAssertNil(store.problems["codex-cli"])
    }

    /// Writes pictures when `HERON_PROOF_DIR` names a folder.
    func testPictures() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func write<V: View>(_ view: V, _ name: String, _ size: CGSize, dark: Bool) throws {
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let content = view.environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme).environment(\.heronSnapshotMode, true)
                .frame(width: size.width, height: size.height, alignment: .topLeading).background(theme.window)
            let rep = NSBitmapImageRep(cgImage: try Snapshot.renderHosted(content, size: size, dark: dark))
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
        let out = { (id: String, name: String, command: String) in
            ProviderStatus(id: id, displayName: name, installed: true, version: "2.1.4", testedRange: nil, inRange: true, loggedIn: false,
                           experimental: false, versionAccepted: false, loginCommand: command, authKind: "subscription login", isActive: false)
        }
        let claude = out("claude-cli", "Claude Code (subscription)", "claude auth login")
        let codex = out("codex-cli", "Codex (ChatGPT subscription)", "codex login")
        let steps = Steps([Self.step("waiting", url: "https://auth.openai.com/x")])
        let (_, model) = await makeModel(steps)
        let store = model.settings.signIn!
        func rows() -> some View {
            ProviderRows(providers: [claude, codex], recommendedID: nil, selection: .constant(nil), installer: model.settings.installer, signIn: store)
                .padding(24)
        }
        let tab = CGSize(width: 720, height: 760), list = CGSize(width: 640, height: 330)
        for dark in [false, true] {
            try write(SettingsTabContent(model: model, tab: .model), "1-settings-signed-out", tab, dark: dark)
            try write(rows(), "2-guide-signed-out", list, dark: dark)
        }
        let first = Task { await store.begin("codex-cli") }
        try await wait("the page is ready") { store.progress?.phase == "waiting" }
        for dark in [false, true] { try write(SettingsTabContent(model: model, tab: .model), "3-settings-chatgpt-open", tab, dark: dark) }
        steps.put([Self.step("failed", error: "Nobody finished the sign-in within ten minutes. Start it again.")])
        await first.value
        for dark in [false, true] { try write(SettingsTabContent(model: model, tab: .model), "4-settings-did-not-work", tab, dark: dark) }
        steps.put([Self.step("waiting", of: "claude-cli", url: "https://claude.ai/x", takesCode: true)])
        let second = Task { await store.begin("claude-cli") }
        try await wait("the page is ready") { store.progress?.phase == "waiting" }
        for dark in [false, true] { try write(rows(), "5-guide-claude-open", list, dark: dark) }
        steps.put([Self.step("done", of: "claude-cli")])
        await second.value
    }
}
