import os
import XCTest
import HeronCore
@testable import HeronUI

/// Settings › Usage: the spending limits.
@MainActor
final class SpendingTests: XCTestCase {
    func test_whatIsTypedIsSavedAndShownAsTheCoreHasIt() async throws {
        let store = SettingsStore(client: PreviewCoreClient())
        await store.load()
        var draft = SpendingDraft(try XCTUnwrap(store.usage?.spending))
        XCTAssertEqual(draft.month, "20")
        XCTAssertEqual(draft.day, "")
        XCTAssertEqual(draft.prices, ["my-own-model": SpendingDraft.Price()])
        draft.day = " $2,50 "
        draft.month = ""
        draft.bots["heron"] = "10"
        draft.prices["my-own-model"] = SpendingDraft.Price(input: "1", output: "0.5")
        await store.saveSpending(draft)
        XCTAssertNil(store.spendingError)
        let saved = try XCTUnwrap(store.usage?.spending)
        XCTAssertEqual(saved.dayLimit, 2.5)
        XCTAssertNil(saved.monthLimit, "an empty box takes the limit away")
        XCTAssertEqual(saved.bots.map(\.limit), [10, 5])
        XCTAssertEqual(saved.ownPrices, [Spending.OwnPrice(model: "my-own-model", input: 1, output: 0.5)])
        XCTAssertEqual(saved.unpriced, [])
    }

    func test_aCommaIsReadTheWayItIsMeant() async throws {
        let store = SettingsStore(client: PreviewCoreClient())
        await store.load()
        for (typed, amount) in [("1,000", 1000), ("$1,234,567.50", 1_234_567.5), ("4,50", 4.5), ("0,125", 0.125), ("0.125", 0.125)] {
            var draft = SpendingDraft(try XCTUnwrap(store.usage?.spending))
            draft.day = typed
            XCTAssertEqual(try draft.change().day, amount, typed)
        }
    }

    func testOnlyAnEmptyAmountCanClearAnExistingLimit() async throws {
        let store = SettingsStore(client: PreviewCoreClient())
        await store.load()
        let saved = try XCTUnwrap(store.usage?.spending)
        XCTAssertNotNil(saved.monthLimit)
        var draft = SpendingDraft(saved)
        draft.month = "  $  "
        await store.saveSpending(draft)
        XCTAssertEqual(store.spendingError, SpendingDraft.Problem.notAnAmount.sentence)
        XCTAssertEqual(store.usage?.spending, saved)
        for typed in ["$", "$\u{00A0}", "1 2", "12 34", "1 234 56", "1\n234", String(repeating: "9", count: 400)] {
            draft.month = typed
            XCTAssertThrowsError(try draft.change(), typed) { error in
                XCTAssertEqual(error as? SpendingDraft.Problem, .notAnAmount)
            }
        }
        draft.month = " \t\n"
        XCTAssertNil(try draft.change().month)
    }

    func testAmountsRetainCurrencyAndThousandsSeparators() async throws {
        let store = SettingsStore(client: PreviewCoreClient())
        await store.load()
        var draft = SpendingDraft(try XCTUnwrap(store.usage?.spending))
        for typed in ["$ 1 234.50", "1\u{00A0}234,50", " 1\u{202F}234.5 ", "$1,234.50"] {
            draft.month = typed
            XCTAssertEqual(try draft.change().month, 1_234.5, typed)
        }
        draft.month = " $ 0,125 "
        XCTAssertEqual(try draft.change().month, 0.125)
    }

    func testTheOwnerSaysWhetherAnUnconfirmedRequestWasCharged() async throws {
        struct Core { var rows = [2, 1], settled = [PaidTextRequest](), failure: CoreError? }
        let core = OSAllocatedUnfairLock(initialState: Core())
        let client = PreviewCoreClient()
        client.interceptPaidText { request in
            try core.withLock { core in
                if let failure = core.failure { throw failure }
                if case let .settleCost(cost, _) = request {
                    core.settled.append(request)
                    core.rows.removeAll { $0 == cost.id }
                    return Data(#"{"saved":true}"#.utf8)
                }
                let rows = core.rows.map { #"{"id":\#($0),"provider":"api.openai.com","model":"voice","estimate_usd":0.03,"at":\#($0 * 100)}"# }
                return Data(#"{"requests":[\#(rows.joined(separator: ","))]}"#.utf8)
            }
        }
        let store = SettingsStore(client: client)
        await store.loadUnconfirmedCosts()
        XCTAssertEqual(store.unconfirmedCosts.map(\.at), [200, 100])
        XCTAssertNil(store.usage)
        let first = try XCTUnwrap(store.unconfirmedCosts.first)
        await store.settle(first, charged: false)
        await store.settle(first, charged: true)
        XCTAssertEqual(core.withLock { $0.settled }, [.settleCost(first, charged: false)], "one answer for each request")
        XCTAssertEqual(store.unconfirmedCosts.map(\.id), [1])
        XCTAssertNotNil(store.usage, "the amounts are read again")
        core.withLock { $0.failure = .failed("Offline") }
        await store.settle(try XCTUnwrap(store.unconfirmedCosts.first), charged: true)
        XCTAssertEqual(store.unconfirmedCostError, "Offline")
        XCTAssertEqual(store.unconfirmedCosts.map(\.id), [1])
        core.withLock { $0.failure = .notFound }
        await store.loadUnconfirmedCosts()
        XCTAssertTrue(store.unconfirmedCosts.isEmpty)
    }

    func test_somethingElseThanAnAmountChangesNothing() async throws {
        let store = SettingsStore(client: PreviewCoreClient())
        await store.load()
        let before = try XCTUnwrap(store.usage?.spending)
        for typed in ["ten", "-1", "1.2.3", "1e5", "1,00,000"] {
            var draft = SpendingDraft(before)
            draft.day = typed
            await store.saveSpending(draft)
            XCTAssertEqual(store.spendingError, SpendingDraft.Problem.notAnAmount.sentence, typed)
        }
        var draft = SpendingDraft(before)
        draft.prices["my-own-model"] = SpendingDraft.Price(input: "1", output: "")
        await store.saveSpending(draft)
        XCTAssertEqual(store.spendingError, "Enter both prices for my-own-model, or neither.")
        XCTAssertEqual(store.usage?.spending, before)
    }

    func test_anAmountTypedDuringASaveStays() throws {
        let shown = { var d = SpendingDraft(Spending(today: 0, month: 0)); d.month = "20"; d.bots = ["heron": "", "gone": "3"]; return d }()
        var sent = shown
        sent.month = "15,00"
        var typed = sent
        typed.day = "2"
        var saved = shown
        saved.month = "15"
        saved.bots = ["heron": "", "new": "4"]
        let next = typed.following(saved, from: shown, sent: sent)
        XCTAssertEqual(next.day, "2", "typed after Save was pressed")
        XCTAssertEqual(next.month, "15", "saved, and shown the way Heron has it")
        XCTAssertEqual(next.bots, ["heron": "", "new": "4"], "a bot that is gone has no box any more")
    }
}
