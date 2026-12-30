import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class FeatureTourReturnTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private func makeModel(_ client: PreviewCoreClient) async throws -> AppModel {
        try await client.acceptRiskNotice(version: 3)
        return AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
    }

    func testFirstRunRevisitsConnectionsWithoutRestartingPendingConsent() async throws {
        let client = PreviewCoreClient()
        client.completeSignIn(afterPolls: nil)
        let model = try await makeModel(client)
        model.firstRun.step = .next
        model.chat.composer = "Unsent question"
        let tour = FeatureTour(model: model)
        let accounts = try XCTUnwrap(tour.page(.accounts).links.first { $0 == .settings(.connections) })
        let general = try XCTUnwrap(tour.page(.ask).links.first { $0 == .settings(.general) })
        let suggestions = try XCTUnwrap(tour.page(.suggestions).links.first { $0 == .settings(.connections) })
        var tabs: [SettingsTab] = []
        func visit(_ link: TourLink) async {
            link.open(on: model, settings: { tabs.append(model.settingsTab) }, window: { _ in XCTFail("Left setup") })
            await model.settings.load()
        }

        await visit(accounts)
        XCTAssertEqual(tabs, [.connections])
        var opened = 0
        let waiting = model.settings.beginSignIn(.google) { _ in opened += 1; return true }
        for _ in 0..<20_000 where model.settings.signingIn?.attempt == nil { await Task.yield() }
        guard let attempt = model.settings.signingIn?.attempt else {
            model.settings.cancelSignIn()
            await waiting.value
            return XCTFail("Preview consent did not start")
        }
        await visit(general)
        await visit(suggestions)
        XCTAssertEqual(tabs, [.connections, .general, .connections])
        XCTAssertEqual(model.settings.signingIn?.attempt, attempt)
        XCTAssertEqual(model.settings.signingIn?.provider, .google)
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(client.oauthStartRequests.count, 1)
        XCTAssertTrue(client.sourceRequests.isEmpty)
        XCTAssertTrue(model.showsSetup)
        XCTAssertEqual(model.firstRun.step, .next)
        XCTAssertEqual(model.chat.composer, "Unsent question")
        model.settings.cancelSignIn()
        await waiting.value
        XCTAssertNil(model.settings.signingIn)
    }

    func testSuggestionsLinksRecheckAnApprovalBeforeLeavingChat() async throws {
        let client = PreviewCoreClient()
        let model = try await makeModel(client)
        await model.finishFirstRun(opening: .chat)
        client.seedBusySession(id: "review")
        await model.chat.open(id: "review")
        let links = FeatureTour(model: model).page(.suggestions).links
        let connections = try XCTUnwrap(links.first { $0 == .settings(.connections) })
        let inbox = try XCTUnwrap(links.first { $0 == .page(.inbox) })
        let previousTab = model.settingsTab
        XCTAssertNotEqual(previousTab, .connections)
        XCTAssertNil(connections.unavailableReason(in: model))
        XCTAssertNil(inbox.unavailableReason(in: model))
        let request = ApprovalRequest(id: "write", tool: "write_file", summary: "Create notes", risk: "write",
                                      detail: "notes.txt", alwaysRule: nil, canAlways: false, canSession: false,
                                      tainted: false, outsideSource: nil, reason: nil, sessionID: "review")
        model.chat.handle(CoreEvent(sessionID: "review", runID: "r", kind: .approval(request)))
        XCTAssertEqual(model.chat.liveApproval?.id, request.id)
        var tabs: [SettingsTab] = []
        for link in [connections, inbox] {
            XCTAssertNotNil(link.unavailableReason(in: model))
            link.open(on: model, settings: { tabs.append(model.settingsTab) }, window: { _ in XCTFail("Left review") })
        }
        XCTAssertTrue(tabs.isEmpty)
        XCTAssertEqual(model.settingsTab, previousTab)
        XCTAssertEqual(model.selection, .chat)
        XCTAssertEqual(model.chat.currentSessionID, "review")
        XCTAssertEqual(model.chat.liveApproval?.id, request.id)

        SettingsMainAction.questions.perform(on: model, existing: { nil }) { _ in XCTFail("Left the approval") }
        XCTAssertEqual(model.chat.liveApproval?.id, request.id)
        XCTAssertEqual(model.chat.currentSessionID, "review")

        model.chat.handle(CoreEvent(sessionID: "review", runID: "r", kind: .approvalResolved(id: request.id, decision: "deny")))
        XCTAssertNil(model.chat.liveApproval)
        connections.open(on: model, settings: { tabs.append(model.settingsTab) }, window: { _ in XCTFail("Expected Settings") })
        XCTAssertEqual(tabs, [.connections])
        XCTAssertNil(inbox.unavailableReason(in: model))
        XCTAssertTrue(client.oauthStartRequests.isEmpty)
        XCTAssertTrue(client.sourceRequests.isEmpty)
    }

    func testQuestionsWaitForTheLastAttachmentAndNeverReplaceADraft() async throws {
        let client = PreviewCoreClient()
        let model = try await makeModel(client)
        await model.finishFirstRun(opening: .chat)
        let attachment = SharedItem(kind: .document, name: "brief.txt", text: "In progress")
        var opened = 0
        func start() {
            SettingsMainAction.questions.perform(on: model, existing: { nil }) { _ in opened += 1 }
        }
        model.chat.share([attachment])
        start()
        XCTAssertEqual(model.chat.attachments, [attachment])
        XCTAssertTrue(model.chat.composer.isEmpty)
        model.chat.share([])
        model.chat.composer = "Keep my text"
        start()
        XCTAssertEqual(model.chat.composer, "Keep my text")
        XCTAssertEqual(opened, 0)
        model.chat.composer = ""
        start()
        XCTAssertTrue(model.chat.composer.contains("Ask me a few questions"))
        start()
        XCTAssertEqual(opened, 1)
        XCTAssertTrue(client.sentMessages.isEmpty)
    }

    func testStartingQuestionsFromTourSettingsPreservesUnsentWork() async throws {
        let client = PreviewCoreClient()
        let model = try await makeModel(client)
        await model.finishFirstRun(opening: .chat)
        client.seedSession(id: "existing", title: "Project", origin: SessionSummary.typedOrigin)
        await model.chat.open(id: "existing")
        let attachment = SharedItem(kind: .document, name: "notes.txt", text: "Unsent notes")
        model.chat.share([attachment])
        model.chat.composer = "Check these notes"
        let links = FeatureTour(model: model).page(.appearance).links
        let heron = try XCTUnwrap(links.first { $0 == .settings(.heron) })
        var tabs: [SettingsTab] = []
        heron.open(on: model, settings: { tabs.append(model.settingsTab) }, window: { _ in XCTFail("Expected Settings") })
        XCTAssertEqual(tabs, [.heron])
        XCTAssertEqual(model.chat.currentSessionID, "existing")
        XCTAssertEqual(model.chat.composer, "Check these notes")
        XCTAssertEqual(model.chat.attachments, [attachment])

        SettingsMainAction.questions.perform(on: model, existing: { nil }) { _ in }
        XCTAssertEqual(model.chat.currentSessionID, "existing")
        XCTAssertEqual(model.chat.composer, "Check these notes")
        XCTAssertEqual(model.chat.attachments, [attachment])
        XCTAssertTrue(client.sentMessages.isEmpty)
    }
}
