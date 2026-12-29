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
}
