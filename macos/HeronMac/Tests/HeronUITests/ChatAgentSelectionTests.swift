import XCTest
import HeronCore
@testable import HeronUI

/// A reply stays with the agent whose conversation it is in.
@MainActor
final class ChatAgentSelectionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

    private func say(_ chat: ChatStore, _ client: PreviewCoreClient, _ text: String) async throws -> String {
        let stream = client.events(since: nil)
        await chat.send(text)
        for await event in stream { chat.handle(event); if case .runEnd = event.kind { break } }
        return try XCTUnwrap(chat.currentSessionID)
    }

    func testOpeningAConversationSelectsItsAgent() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        try await client.acceptRiskNotice(version: 3)
        _ = try await client.addAgent(name: "Mango")
        let agents = try await client.agents()
        let mango = try XCTUnwrap(agents.first { $0.id == "mango" })
        let chat = ChatStore(client: client, now: { self.now })
        chat.keepSelection(among: agents)

        chat.select(mango)
        let theirs = try await say(chat, client, "Water the beds")
        chat.selectMainAgent()
        chat.startNewConversation()
        let mine = try await say(chat, client, "Prep my day")

        await chat.open(id: theirs)
        XCTAssertEqual(chat.selectedAgentID, "mango")
        let stayed = try await say(chat, client, "Thank you")
        XCTAssertEqual(stayed, theirs)
        XCTAssertNil(client.lastSentAgent(), "the core keeps the conversation's own agent")

        await chat.open(id: mine)
        XCTAssertEqual(chat.selectedAgentID, NamedAgent.defaultID)
        chat.select(mango)
        await chat.open(id: mine)
        XCTAssertEqual(chat.selectedAgentID, "mango", "reading the same conversation again keeps the choice")

        chat.keepSelection(among: agents.filter { $0.id != "mango" })
        await chat.open(id: theirs)
        XCTAssertEqual(chat.selectedAgentID, NamedAgent.defaultID)
        _ = try await say(chat, client, "Still there?")
        XCTAssertNil(client.lastSentAgent(), "an agent that is gone is not named, and nobody else is")
    }

    func testAnAtNameInANewConversationReachesThatAgent() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        try await client.acceptRiskNotice(version: 3)
        _ = try await client.addAgent(name: "Mango")
        let chat = ChatStore(client: client, now: { self.now })
        chat.keepSelection(among: try await client.agents())
        _ = try await say(chat, client, "@Mango hello")
        XCTAssertNil(client.lastSentAgent())
        XCTAssertEqual(chat.selectedAgentID, "mango")
    }
}
