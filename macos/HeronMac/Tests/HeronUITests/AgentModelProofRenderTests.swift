import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Writes PNGs of the Agents form with the model picker for a reviewer, when `HERON_PROOF_DIR` names a folder.
/// Without it the tests skip: they assert only that the picture was drawn.
@MainActor
final class AgentModelProofRenderTests: XCTestCase {
    private func proofDir() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write<V: View>(_ view: V, _ name: String, size: CGSize, to dir: URL) throws {
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false)
        let content = view
            .environment(\.colorScheme, .light)
            .environment(\.heronTheme, theme)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(theme.window)
        let image = try Snapshot.renderHosted(content, size: size, dark: false)
        let rep = NSBitmapImageRep(cgImage: image)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 2_000, "\(name) drew something")
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    func test_renderAgentsFormWithTheModelPicker() async throws {
        let dir = try proofDir()
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        _ = try await client.addAgent(name: "Mango")
        _ = try await client.addAgent(name: "Lux")
        _ = try await client.editAgent(id: "lux", instructions: "Keep the calendar tidy.", ceiling: .ask, voice: nil, model: "claude-haiku")
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.agents.load()
        try write(AgentsView(model: model), "1-agents-list-with-models", size: CGSize(width: 720, height: 520), to: dir)

        let mango = try XCTUnwrap(model.agents.agents.first { $0.id == "mango" })
        model.agents.beginEdit(mango, desktop: .ask)
        try write(AgentsView(model: model), "2-editor-same-as-heron", size: CGSize(width: 720, height: 900), to: dir)

        model.agents.draftOwnModel = true
        model.agents.draftModel = "claude-haiku"
        try write(AgentsView(model: model), "3-editor-specific-model", size: CGSize(width: 720, height: 900), to: dir)

        await model.settings.load()
        let keyed = APIKeyModelStore(settings: model.settings)
        keyed.keyDraft = "sk-openai"
        await keyed.use()
        try write(APIKeyModelSection(model: model).padding(24), "4-settings-api-key-menu", size: CGSize(width: 720, height: 340), to: dir)
        client.interceptTeams { request in
            guard case .accounts = request else { return nil }
            return Data(#"{"accounts":[],"presets":[{"id":"openai","name":"ChatGPT models (OpenAI API key)","provider":"http","base_url":"https://api.openai.com/v1","key_page":"https://platform.openai.com/api-keys","key_starts":[]}],"clis":[{"id":"claude-cli","name":"Claude Code (subscription)","installed":true,"separate_login":true,"sign_in":[],"models":["claude-opus-5-6"]}]}"#.utf8)
        }
        await model.teams.load()
        try write(ModelAccountsSection(store: model.teams, mainModelChanged: {}).padding(24), "5-accounts-with-model-menus", size: CGSize(width: 720, height: 620), to: dir)
        let menu = ModelMenuStore(client: client)
        await menu.follow(.key(provider: "http", baseURL: "https://api.openai.com/v1", key: ""))
        try write(ModelMenuChoices(selection: .constant("gpt-5.5"), store: menu, emptyTitle: "gpt-5.5 (default)", done: {}), "6-open-menu", size: CGSize(width: 340, height: 220), to: dir)
    }
}
