import Foundation
import XCTest
@testable import HeronPractice

@MainActor
final class ObjectionDeckTests: XCTestCase {
    func testMissedCardsRepeatAfterOthersAndMasteredCardsDropOut() async throws {
        let first = try ObjectionCard(objection: "It's too late.")
        let second = try ObjectionCard(objection: "That would cost too much.")
        var deck = try ObjectionDeck().applying(.save(first)).applying(.save(second))
        XCTAssertEqual(deck.active.map(\.id), [first.id, second.id])
        deck = try deck.applying(.mark(first.id, .repeatSoon))
        XCTAssertEqual(deck.active.map(\.id), [second.id, first.id])
        deck = try deck.applying(.mark(second.id, .mastered))
        XCTAssertEqual(deck.active.map(\.id), [first.id])
        deck = try deck.applying(.mark(first.id, .mastered))
        XCTAssertTrue(deck.active.isEmpty)
        deck = try deck.applying(.mark(second.id, .repeatSoon))
        XCTAssertEqual(deck.active.map(\.id), [second.id])
        let revised = try ObjectionCard(id: first.id, objection: "We have another supplier.")
        deck = try deck.applying(.save(revised))
        XCTAssertEqual(deck.active.first, revised)
        XCTAssertEqual(deck.cards.count, 2)
    }

    func testSavingTheSameCardKeepsItsProgressAndPosition() throws {
        let first = try ObjectionCard(objection: "We already have a supplier.", context: "Renewal is in April.")
        let second = try ObjectionCard(objection: "Why now?")
        let deck = try ObjectionDeck().applying(.save(first)).applying(.save(second))
        for status in [ObjectionCard.Status.mastered, .repeatSoon] {
            let marked = try deck.applying(.mark(first.id, status))
            let unchanged = try ObjectionCard(id: first.id, objection: "  \(first.objection)\n", context: first.context)
            XCTAssertEqual(try marked.applying(.save(unchanged)), marked)
            let revised = try ObjectionCard(id: first.id, objection: first.objection, context: "Renewal is in May.")
            XCTAssertEqual(try marked.applying(.save(revised)).active, [second, revised])
        }
    }

    func testOfflinePartnerAnswersADirectQuestionWithoutInventingADate() async throws {
        let card = try ObjectionCard(objection: "We can't switch.", context: "I need delivery by Friday.")
        XCTAssertEqual(card.scriptedReply(to: "When is your deadline?"), "I need delivery by Friday.")
        let budget = card.scriptedReply(to: "How much is in the budget?")
        XCTAssertTrue(budget.contains("cost"))
        XCTAssertFalse(budget.contains("Friday"))
        XCTAssertTrue(card.scriptedReply(to: "Who approves this?").contains("approve"))
        XCTAssertTrue(card.scriptedReply(to: "What proof would convince you?").contains("trial"))
        XCTAssertTrue(card.scriptedReply(to: "I can save 12 hours.").contains("number"))
        XCTAssertTrue(card.scriptedReply(to: "Which site should we visit?").contains("don’t have that detail"))
    }

    func testBuyerDistinguishesBudgetApprovalAndTimingFromPrice() throws {
        let owner = try ObjectionCard(objection: "That costs too much.", context: "The director signs off.")
        XCTAssertEqual(owner.scriptedReply(to: "Who approves the budget?"), "The director signs off.")
        let date = try ObjectionCard(objection: "That takes too long.", context: "We have two weeks.")
        XCTAssertEqual(date.scriptedReply(to: "How much time do we have?"), "We have two weeks.")
        XCTAssertEqual(date.scriptedReply(to: "When does the budget close?"), "We have two weeks.")
        XCTAssertTrue(date.scriptedReply(to: "How much does delivery cost?").contains("cost"))
    }

    func testBuyerUsesSavedTimingForLeadTimeAndNotice() throws {
        let card = try ObjectionCard(objection: "We need time to switch.", context: "We have two weeks.")
        for question in ["How much lead time do you need?", "How much notice do you need",
                         "How much more advance notice would help?", "What's the lead-time?"] {
            XCTAssertEqual(card.scriptedReply(to: question), "We have two weeks.", question)
        }
        XCTAssertTrue(card.scriptedReply(to: "What did you notice?").contains("don’t have that detail"))
    }

    func testBuyerKeepsDeliveryCostAndApproverSeparateFromMissingTiming() throws {
        let price = try ObjectionCard(objection: "Delivery is expensive.", context: "Delivery costs $800.")
        XCTAssertEqual(price.scriptedReply(to: "How much does delivery cost?"), "Delivery costs $800.")
        let reply = price.scriptedReply(to: "How much notice do you need?")
        XCTAssertTrue(reply.contains("timing"))
        XCTAssertFalse(reply.contains("$800"))
        let owner = try ObjectionCard(objection: "I need approval.", context: "The director signs off.")
        XCTAssertEqual(owner.scriptedReply(to: "Who approves the delivery cost?"), "The director signs off.")
    }

    func testDeliveryQuestionsDistinguishCostTimingAndApproval() throws {
        let price = try ObjectionCard(objection: "Too expensive.", context: "Delivery costs $800.")
        let date = try ObjectionCard(objection: "Too slow.", context: "We need it by Friday.")
        let owner = try ObjectionCard(objection: "I need approval.", context: "The director signs off.")
        for ask in ["What is the delivery cost?", "Is there a delivery fee?", "What are the shipping charges?"] {
            XCTAssertEqual(price.scriptedReply(to: ask), price.context, ask)
            XCTAssertTrue(date.scriptedReply(to: ask).contains("cost"), ask)
        }
        XCTAssertEqual(date.scriptedReply(to: "When is delivery?"), date.context)
        XCTAssertEqual(date.scriptedReply(to: "How long does shipping take?"), date.context)
        XCTAssertEqual(date.scriptedReply(to: "When is the delivery fee due?"), date.context)
        XCTAssertTrue(price.scriptedReply(to: "How long does delivery take?").contains("timing"))
        XCTAssertEqual(owner.scriptedReply(to: "Who approves the delivery fee?"), owner.context)
        XCTAssertEqual(owner.scriptedReply(to: "Do we need approval for shipping charges?"), owner.context)
        XCTAssertEqual(owner.scriptedReply(to: "Does the delivery fee require approval?"), owner.context)
        XCTAssertEqual(date.scriptedReply(to: "When does delivery need approval?"), date.context)
        for ask in ["Does shipping require manager approval?", "Does the delivery need your director's approval?", "Do shipping charges require approval?"] {
            XCTAssertEqual(owner.scriptedReply(to: ask), owner.context, ask)
        }
        XCTAssertEqual(date.scriptedReply(to: "Does shipping need time before approval?"), date.context)
    }

    func testDeckRejectsDuplicatesOversizedCardsAndObsoleteUpdates() async throws {
        XCTAssertThrowsError(try ObjectionCard(objection: " \n"))
        XCTAssertThrowsError(try ObjectionCard(objection: String(repeating: "x", count: 401)))
        XCTAssertThrowsError(try ObjectionCard(objection: "Wait.", context: String(repeating: "x", count: 401)))
        let card = try ObjectionCard(objection: "Wait.")
        let one = try ObjectionDeck().applying(.save(card))
        XCTAssertThrowsError(try one.applying(.save(ObjectionCard(objection: " WAIT. "))))
        XCTAssertThrowsError(try one.applying(.mark(UUID(), .mastered)))
        var full = one
        for id in 1...63 { full = try full.applying(.save(ObjectionCard(objection: "Question \(id)"))) }
        XCTAssertThrowsError(try full.applying(.save(ObjectionCard(objection: "Extra."))))
        XCTAssertEqual(full.cards.count, 64)
    }

    func testOnlyExplicitCardsSurviveReopeningAndSelectionsCannotMix() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ObjectionArchive(folder: root)
        let empty = try await archive.load(owner: "first")
        XCTAssertTrue(empty.cards.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        let card = try ObjectionCard(objection: "Why switch?", context: "I have a supplier.")
        _ = card.scriptedReply(to: "Private answer")
        let saved = try await archive.apply(.save(card), to: empty, owner: "first")
        let marked = try await archive.apply(.mark(card.id, .mastered), to: saved, owner: "first")
        let reopened = try await ObjectionArchive(folder: root).load(owner: "first")
        let other = try await archive.load(owner: "second")
        XCTAssertEqual(reopened, marked)
        XCTAssertTrue(reopened.active.isEmpty)
        XCTAssertTrue(other.cards.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let data = try Data(contentsOf: XCTUnwrap(files.first))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Private answer"))
        do {
            _ = try await archive.apply(.remove(card.id), to: saved, owner: "first")
            XCTFail("A stale copy replaced the latest progress.")
        } catch CardIssue.stale {}
        _ = try await archive.apply(.remove(card.id), to: reopened, owner: "first")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testUnreadableDeckCannotBeSilentlyReplaced() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ObjectionArchive(folder: root)
        let card = try ObjectionCard(objection: "Why change now?")
        let saved = try await archive.apply(.save(card), to: .init(), owner: "test")
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        let broken = Data("not a deck".utf8)
        try broken.write(to: file)
        do {
            _ = try await archive.apply(.remove(card.id), to: saved, owner: "test")
            XCTFail("A corrupt deck was overwritten.")
        } catch CardIssue.unavailable {}
        XCTAssertEqual(try Data(contentsOf: file), broken)
    }
}
