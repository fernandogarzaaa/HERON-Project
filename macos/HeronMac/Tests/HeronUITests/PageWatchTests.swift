import XCTest
import HeronCore
@testable import HeronUI

@MainActor final class PageWatchTests: XCTestCase {
    func testTheCoresPageIsRead() throws {
        let json = #"""
        [{"id":4,"name":"Lamp","cron":"@page:{}","prompt":"","enabled":false,"next_run":null,"last_run":null,"last_result":null,"allow":"","quiet":false,"last_tokens":0,"trigger":"When the price at shop.example drops","outline":null,"uses_model":null,
          "page":{"url":"https://shop.example/lamp","host":"shop.example","title":"Lamp","every":60,"how_often":"every hour","once":true,"about_price":true,"tells_only":true,"checked_at":1795000000,"next_at":null,"looking_again":false,"shows":"$45.00","history":[[1794990000,60.0],[1795000000,45]],"problem":"","hit_at":1795000000,"finished":true,"owed":false}}]
        """#
        let item = try XCTUnwrap(CoreWire.schedules(Data(json.utf8)).first)
        let page = try XCTUnwrap(item.page)
        XCTAssertEqual(page.history.map(\.amount), [60, 45])
        XCTAssertEqual(page.link?.host, "shop.example")
        XCTAssertEqual(PageWatchRow.status(item, page, now: Date(timeIntervalSince1970: 1_795_000_010)), "It happened just now, and this watch is done · Now $45.00")
        XCTAssertEqual(PageWatchRow.plan(item, page), "When the price at shop.example drops. Heron tells you")
        XCTAssertNil(PageWatch(url: "javascript:alert(1)").link)
    }

    func testAWatchIsMadeAndListedApartFromOtherSchedules() async throws {
        let client = PreviewCoreClient()
        let store = SchedulesStore(client: client)
        await store.load()
        let others = store.active.count
        let seen = try await client.lookAtPage(url: "https://shop.example/lamp")
        XCTAssertEqual(PageWatchSheet.conditions(for: seen).count, 7)
        XCTAssertEqual(PageWatchSheet.conditions(for: PagePreview(title: "", text: "x", cut: false, prices: [])), [.changes, .about, .says, .stopsSaying])
        var draft = PageWatchDraft(url: "https://shop.example/lamp", condition: .priceAtMost, price: seen.prices.first)
        XCTAssertFalse(draft.isComplete, "an amount is missing")
        draft.amount = "50"
        XCTAssertTrue(draft.isComplete)
        try await client.addPageWatch(draft)
        await store.load()
        XCTAssertEqual(store.pages.count, 1)
        XCTAssertEqual(store.active.count, others)
        await store.remove(try XCTUnwrap(store.pages.first))
        XCTAssertTrue(store.pages.isEmpty)
    }
}
