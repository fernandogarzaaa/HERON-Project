import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Writes PNGs of the Install sheet and the Model tab rows when `HERON_PROOF_DIR` names a folder.
/// Without it the tests skip: they assert only that the picture was drawn.
@MainActor
final class InstallProofRenderTests: XCTestCase {
    static let cursor = ProviderStatus(id: "cursor-cli", displayName: "Cursor", installed: false, version: nil, testedRange: nil,
                                       inRange: false, loggedIn: false, experimental: true, versionAccepted: false,
                                       loginCommand: "agent login", authKind: "Cursor subscription", isActive: false,
                                       install: .page(URL(string: "https://cursor.com/cli")!))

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

    private func makeModel() async -> (PreviewCoreClient, AppModel) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        client.addProvider(Self.cursor)
        model.settings.installer.pollInterval = .milliseconds(5)
        await model.settings.load()
        return (client, model)
    }

    func test_renderInstallSheetStatesAndModelRows() async throws {
        let dir = try proofDir()
        let (client, model) = await makeModel()
        let installer = model.settings.installer!
        let qwen = try XCTUnwrap(model.settings.providers.first { $0.id == "qwen-cli" })
        let cursor = try XCTUnwrap(model.settings.providers.first { $0.id == "cursor-cli" })

        try write(SettingsTabContent(model: model, tab: .model), "1-model-tab-install-buttons", size: CGSize(width: 720, height: 640), to: dir)

        installer.begin(qwen)
        try write(InstallSheetView(store: installer), "2-install-sheet-command-and-warning", size: CGSize(width: 520, height: 300), to: dir)

        client.scriptInstall(lines: ["npm http fetch GET 200 https://registry.npmjs.org/@qwen-code/qwen-code", "npm http fetch GET 200 .../qwen-code-0.30.6.tgz", "added 312 packages in 9s"], holds: true)
        let running = Task { await installer.confirm() }
        for _ in 0..<400 where installer.lines.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        try write(InstallSheetView(store: installer), "3-install-sheet-streaming-with-cancel", size: CGSize(width: 520, height: 420), to: dir)
        await installer.cancel()
        await running.value
        try write(InstallSheetView(store: installer), "4-install-sheet-cancelled", size: CGSize(width: 520, height: 420), to: dir)
        installer.close()

        client.scriptInstall(lines: ["added 312 packages in 9s"], holds: false)
        installer.begin(qwen)
        await installer.confirm()
        try write(InstallSheetView(store: installer), "5-install-sheet-done-offers-sign-in", size: CGSize(width: 520, height: 360), to: dir)
        installer.close()

        installer.begin(cursor)
        XCTAssertEqual(model.urlOpener.recorded, [URL(string: "https://cursor.com/cli")!], "the vendor page was recorded, not opened")
        try write(SettingsTabContent(model: model, tab: .model), "6-model-tab-page-install-check-again", size: CGSize(width: 720, height: 640), to: dir)
    }
}
