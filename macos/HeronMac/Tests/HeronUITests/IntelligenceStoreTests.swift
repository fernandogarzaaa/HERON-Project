import XCTest
import HeronCore
@testable import HeronUI

@MainActor final class IntelligenceStoreTests: XCTestCase {
    private func client() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
    }
    func testProjectContextAndNewConversationAreBoundBeforeUse() async throws {
        let client = client()
        let store = IntelligenceStore(client: client)
        await store.saveProject(name: "Launch", summary: "Friday")
        let id = try XCTUnwrap(store.selectedProject)
        await store.addContext(project: id, kind: .constraint, content: "Use approved sources", source: nil)
        XCTAssertEqual(store.context.first?.content, "Use approved sources")
        let session = try await store.newConversation(project: id)
        let bound = try await store.conversationProject(session: session)
        XCTAssertEqual(bound, id)
        await store.saveProject(id: id, name: "Launch", summary: "Friday", archived: true)
        do { _ = try await store.newConversation(project: id); XCTFail("Archived project cannot admit a conversation") }
        catch { }
    }
    func testFailedRequestIsVisibleAndDoesNotPretendWorkStarted() async {
        let store = IntelligenceStore(client: client())
        await store.executionAction(.start("missing"))
        XCTAssertNotNil(store.error)
        XCTAssertNil(store.detail)
        XCTAssertFalse(store.busy)
    }
    func testChatBindsBeforeFirstSendAndRestoresProjectOnReopen() async throws {
        let client = client()
        try await client.acceptRiskNotice(version: 3)
        let store = IntelligenceStore(client: client)
        await store.saveProject(name: "Launch", summary: "Friday")
        let id = try XCTUnwrap(store.selectedProject)
        let chat = ChatStore(client: client)
        await chat.selectProject(id)
        await chat.send("Hello")
        XCTAssertEqual(client.sentMessages, ["Hello"])
        XCTAssertNil(chat.composerError)
        let session = try XCTUnwrap(chat.currentSessionID)
        let binding = try await store.conversationProject(session: session)
        XCTAssertEqual(binding, id)
        await chat.selectProject(nil)
        XCTAssertEqual(chat.projectID, id)
        XCTAssertNotNil(chat.projectError)
        let reopened = ChatStore(client: client)
        await reopened.open(id: session)
        XCTAssertEqual(reopened.projectID, id)
        reopened.startNewConversation()
        XCTAssertNil(reopened.projectID)
    }
}
