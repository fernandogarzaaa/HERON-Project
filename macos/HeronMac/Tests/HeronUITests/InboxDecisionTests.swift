import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class InboxDecisionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

    private func followUp() throws -> FollowUp {
        let data = Data(#"{"id":"call-item","side":"theirs","maybe_me":true,"kind":"promise","who":"Sam","address":"","what":"Decide now","quote":"Allow this","place":"Check-in","call":"call","at":1,"state":"open","is_due":true,"draft":""}"#.utf8)
        return try CoreWire.decoder().decode(FollowUp.self, from: data)
    }

    func testHandLabeledInboxUsesOnlyStructuredFields() throws {
        func offer(_ card: String?) -> InboxEntry {
            .suggestion(Suggestion(id: 1, timestamp: now, title: "Allow this", why: "Urgent", prompt: "Yes", status: "new", cardClass: card))
        }
        var mine = try followUp()
        mine.maybeMe = false
        mine.side = "mine"
        var waiting = mine
        waiting.side = "theirs"
        var notDue = waiting
        notDue.isDue = false
        var future = mine
        future.side = "unrecognized"
        let labels: [(InboxEntry, InboxDecision)] = [
            (.followUp(try followUp()), .clarify),
            (.followUp(mine), .decide),
            (.followUp(waiting), .decide),
            (.followUp(notDue), .read),
            (.followUp(future), .unknown),
            (offer("run"), .decide),
            (offer("direct"), .read),
            (offer(nil), .unknown),
            (offer("next"), .unknown),
            (.delivered(InboxItem(id: 1, timestamp: now, title: "Allow this", body: "Do it now", read: false)), .read)
        ]
        for (entry, expected) in labels {
            XCTAssertEqual(entry.choice.decision, expected)
            XCTAssertFalse(entry.choice.reason.isEmpty)
            XCTAssertFalse(entry.choice.reason.contains("Allow this"))
        }
    }

    func testSortingPreservesApprovalsOutsideWarningsCountsSelectionAndFilters() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        try await client.acceptRiskNotice(version: 3)
        let approvals = ApprovalsStore(client: client)
        let inbox = InboxStore(client: client, approvals: approvals)
        await inbox.load()
        for id in ["a", "b"] {
            approvals.add(ApprovalRequest(id: id, tool: "send_email", summary: "Same", risk: "external", detail: "",
                                          alwaysRule: nil, canAlways: false, canSession: false, tainted: true,
                                          outsideSource: "outside", reason: nil, sessionID: nil))
        }
        let original = approvals.live
        let parked = approvals.parked
        inbox.selection = .live("b")
        var later = try followUp()
        later.id = "quiet"
        later.quietUntil = 2_000_000_000
        let followUps = [try followUp(), later]
        inbox.byDecision = true
        let sections = inbox.decisionSections(followUps: followUps)
        XCTAssertEqual(sections.map(\.decision), [.decide, .clarify, .read, .unknown])
        XCTAssertEqual(sections.flatMap { $0.entries.map(\.id) },
                       [.live("a"), .live("b"), .parked(1), .followUp("call-item"), .delivered(1), .delivered(2), .suggestion(1)])
        XCTAssertEqual(approvals.waitingCount, 3)
        XCTAssertEqual(approvals.live, original)
        XCTAssertEqual(approvals.parked, parked)
        XCTAssertEqual(inbox.unreadCount, 2)
        XCTAssertEqual(inbox.selection, .live("b"))
        inbox.filter = .waiting
        XCTAssertEqual(inbox.decisionSections(followUps: followUps).flatMap { $0.entries.map(\.id) }, [.live("a"), .live("b"), .parked(1)])
        inbox.filter = .delivered
        XCTAssertEqual(inbox.decisionSections(followUps: followUps).flatMap { $0.entries.map(\.id) }, [.delivered(1), .delivered(2), .suggestion(1)])
        inbox.byDecision = false
        XCTAssertEqual(approvals.waitingCount, 3)
        XCTAssertEqual(inbox.selection, .live("b"))
    }
}
