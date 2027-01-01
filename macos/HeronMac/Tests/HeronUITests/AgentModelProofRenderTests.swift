import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Writes PNGs of the Agents page, its sheets and the model picker for a reviewer, when `HERON_PROOF_DIR` names a folder.
/// Without it the tests skip: they assert only that the picture was drawn.
@MainActor
final class AgentModelProofRenderTests: XCTestCase {
    private func proofDir() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write<V: View>(_ view: V, _ name: String, size: CGSize, to dir: URL, dark: Bool = false) throws {
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
        let content = view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.heronTheme, theme)
            .environment(\.heronSnapshotMode, true)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(theme.window)
        let image = try Snapshot.renderHosted(content, size: size, dark: dark)
        let rep = NSBitmapImageRep(cgImage: image)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 2_000, "\(name) drew something")
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    func test_renderAgentsFormWithTheModelPicker() async throws {
        let dir = try proofDir()
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        for name in ["Mango", "Lux", "Juno", "Bolt"] { _ = try await client.addAgent(name: name) }
        _ = try await client.editAgent(id: "lux", instructions: "Keep the calendar tidy.", ceiling: .ask, voice: nil, model: "claude-haiku")
        client.interceptOffice { request in
            guard case .now = request else { return nil }
            return Data(#"{"agents":[{"id":"juno","name":"Juno","look":{},"saved":true,"state":"working","session_id":"s","team":false,"outside":false},{"id":"bolt","name":"Bolt","look":{},"saved":true,"state":"waiting","session_id":"w","team":false,"outside":false}]}"#.utf8)
        }
        client.interceptAgentDesk { request in
            guard case .draft = request else { return nil }
            return Data(#"{"name":"Penny","identity":{"title":"Bill watcher","personality":"Careful and short","expertise":["bills"]},"look":{},"instructions":"Watch the bills and say what is due.","mode_ceiling":"ask","starter":null,"note":null}"#.utf8)
        }
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.agents.load()
        await model.office.load()
        await model.teams.load()
        await model.agents.fill("Someone who watches my bills")
        model.agents.beginEdit(try XCTUnwrap(model.agents.agents.first { $0.id == "bolt" }), desktop: .ask)
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            try write(AgentsView(model: model), "1-agents-page-\(mode)", size: CGSize(width: 720, height: 900), to: dir, dark: dark)
            try write(AgentProfileView(model: model, agentID: "bolt"), "2-profile-named-\(mode)", size: CGSize(width: 580, height: 660), to: dir, dark: dark)
            try write(AgentProfileView(model: model, agentID: NamedAgent.defaultID), "3-profile-main-\(mode)", size: CGSize(width: 580, height: 660), to: dir, dark: dark)
            try write(AddAgentSheet(model: model), "7-add-filled-\(mode)", size: CGSize(width: 580, height: 660), to: dir, dark: dark)
            try write(AgentAccountsSheet(model: model), "8-accounts-sheet-\(mode)", size: CGSize(width: 560, height: 620), to: dir, dark: dark)
        }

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
        try write(ModelAccountsSection(store: model.teams, mainModelChanged: {}, showsMore: true).padding(24), "5-accounts-with-model-menus", size: CGSize(width: 720, height: 620), to: dir)
        let menu = ModelMenuStore(client: client)
        await menu.follow(.key(provider: "http", baseURL: "https://api.openai.com/v1", key: ""))
        try write(ModelMenuChoices(selection: .constant("gpt-5.5"), store: menu, emptyTitle: "gpt-5.5 (default)", done: {}), "6-open-menu", size: CGSize(width: 340, height: 220), to: dir)
    }
}
