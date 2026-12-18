import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Writes PNGs of the bulk delete, schedule history and expiry views for a reviewer, when `HERON_PROOF_DIR` names a folder.
/// Without it the tests skip: they assert only that the picture was drawn.
@MainActor
final class ConversationsProofRenderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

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
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        for (id, title) in [("c1", "Prep my day"), ("c2", "Draft a reply to Maria"), ("c3", "Look at my downloads folder"),
                            ("c4", "Plan the Lisbon trip"), ("c5", "Northwind invoice questions")] {
            client.seedSession(id: id, title: title, origin: "user")
        }
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.chat.loadSessions()
        return (client, model)
    }

    func test_renderSidebarWithTwoSelectedAndTheDeleteConfirmation() async throws {
        let dir = try proofDir()
        let (_, model) = await makeModel()
        await model.chat.setPinned("c5", true)
        model.chat.beginSelecting()
        let order = model.chat.selectableIDs
        model.chat.select(order[1], extend: .toggle)
        model.chat.select(order[3], extend: .toggle)
        try write(SidebarView(model: model), "1-sidebar-two-selected", size: CGSize(width: 260, height: 780), to: dir)

        model.chat.select(order[2], extend: .toggle)
        let plan = try XCTUnwrap(model.chat.bulkDeletePlan)
        XCTAssertEqual(plan.title, "Delete 3 conversations?")
        try write(BulkDeleteBar(chat: model.chat, confirming: .constant(true)), "2-delete-confirmation-three", size: CGSize(width: 260, height: 190), to: dir)

        model.chat.select("c5", extend: .toggle)
        try write(BulkDeleteBar(chat: model.chat, confirming: .constant(true)), "3-delete-confirmation-with-pinned", size: CGSize(width: 260, height: 260), to: dir)
    }

    func test_renderScheduleHistory() async throws {
        let dir = try proofDir()
        let (_, model) = await makeModel()
        await model.schedules.load()
        let schedule = try XCTUnwrap(model.schedules.schedules.first { $0.id == 1 })
        await model.schedules.loadHistory(scheduleID: 1)
        let runs = model.schedules.history(for: 1)
        XCTAssertEqual(runs.map(\.transcriptLabel), ["Open transcript", "Transcript deleted"])
        try write(ScheduleHistoryView(model: model, schedule: schedule).padding(Spacing.s4), "4-schedule-history", size: CGSize(width: 640, height: 190), to: dir)
    }

    func test_renderExpiryPicker() async throws {
        let dir = try proofDir()
        let (_, model) = await makeModel()
        await model.settings.load()
        await model.settings.setConversationExpiry(days: 30)
        XCTAssertEqual(model.settings.conversationExpiryDays, 30)
        try write(SettingsTabContent(model: model, tab: .general), "5-settings-expiry-30-days", size: CGSize(width: 720, height: 560), to: dir)
    }
}
