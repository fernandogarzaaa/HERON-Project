import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Writes a PNG of the plans sheet while a slow proposal is still drafting, when `HERON_PROOF_DIR` names a folder.
@MainActor
final class PlanDraftingProofRenderTests: XCTestCase {
    func test_renderPlansSheetWhileTheProposalIsStillDrafting() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
        client.setSlowProposal(true)
        let store = IntelligenceStore(client: client)
        await store.propose(task: 4, instruction: "Tidy the inbox")
        XCTAssertNotNil(store.drafting); XCTAssertFalse(store.busy)
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false)
        let view = IntelligenceExecutionView(store: store, taskID: 4)
            .environment(\.colorScheme, .light).environment(\.heronTheme, theme)
            .frame(width: 620, height: 550).background(theme.window)
        let image = try Snapshot.renderHosted(view, size: CGSize(width: 620, height: 550), dark: false)
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 2_000)
        try png.write(to: dir.appendingPathComponent("U26-drafting.png"))
        store.stopDrafting()
    }
}
