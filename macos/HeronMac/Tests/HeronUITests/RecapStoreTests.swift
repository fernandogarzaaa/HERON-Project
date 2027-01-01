import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// "While you were away" and the year's picture: when the recap opens, what counts as read, and what may be shared.
@MainActor
final class RecapStoreTests: XCTestCase {
    private actor Core {
        var asked: [RecapRequest] = []
        let show: Bool
        init(show: Bool) { self.show = show }

        func answer(_ request: RecapRequest) -> Data? {
            asked.append(request)
            guard request == .recap else { return nil }
            let item = #"{"session_id":"s1","agent":{"id":"heron","name":"Heron"},"title":"Fix the menu","origin":"user","started":200,"ended":800,"worked_seconds":540,"ok":true,"not_done":0,"facts":[],"said":"Done.","outside":false,"steps":[],"more_steps":0}"#
            return Data(#"{"since":100,"until":900,"show":\#(show),"items":[\#(item)],"more":0,"finished":1,"failed":0}"#.utf8)
        }
    }

    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_795_003_200)
    }

    private func make(show: Bool) -> (RecapStore, Core, Clock) {
        let core = Core(show: show), clock = Clock()
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: clock.now)
        client.interceptRecap { await core.answer($0) }
        return (RecapStore(client: client, now: { clock.now }), core, clock)
    }

    func test_itOpensOnReturnAndCountsAsReadOnlyWhenClosed() async {
        let (store, core, _) = make(show: true)
        await store.beat(active: true, idle: 1, mayOpen: true)
        XCTAssertTrue(store.isOpen)
        await store.beat(active: true, idle: 1, mayOpen: true)
        var asked = await core.asked
        XCTAssertEqual(asked, [.recap], "the core is not told the owner is here before they read it")

        XCTAssertTrue(store.isTelling)
        store.tellNext()
        XCTAssertFalse(store.isTelling)
        await store.close()
        XCTAssertFalse(store.isOpen)
        asked = await core.asked
        XCTAssertEqual(asked.last, .seen(until: 900), "what ended after it was made comes in the next one")
    }

    func test_itWaitsOnTodayWhenItMayNotOpen() async {
        let (store, core, _) = make(show: true)
        await store.beat(active: true, idle: 1, mayOpen: false)
        XCTAssertFalse(store.isOpen)
        XCTAssertNotNil(store.recap)
        let asked = await core.asked
        XCTAssertEqual(asked, [.recap])
        await store.openNow()
        XCTAssertTrue(store.isOpen)
    }

    func test_someoneWhoIsNotThereIsNotCountedAsHere() async {
        let (store, core, clock) = make(show: false)
        await store.beat(active: false, idle: 1, mayOpen: true)
        await store.beat(active: true, idle: 600, mayOpen: true)
        var asked = await core.asked
        XCTAssertTrue(asked.isEmpty)

        await store.beat(active: true, idle: 1, mayOpen: true)
        clock.now += 60
        await store.beat(active: true, idle: 1, mayOpen: true)
        asked = await core.asked
        XCTAssertEqual(asked, [.recap, .seen(until: nil), .seen(until: nil)], "a minute later there is nothing to ask")
        clock.now += 31 * 60
        await store.beat(active: true, idle: 1, mayOpen: true)
        asked = await core.asked
        XCTAssertEqual(asked.suffix(2), [.recap, .seen(until: nil)], "after an absence it asks first")
    }

    private func request(_ id: String) -> ApprovalRequest {
        ApprovalRequest(id: id, tool: "write_file", summary: "Write \(id)", risk: "write", detail: id, alwaysRule: nil, canAlways: false,
                        canSession: false, tainted: false, outsideSource: nil, reason: nil, sessionID: "s")
    }

    func test_theCardBeingReadChangesOnlyWhenTheOwnerAsksForTheNext() async {
        let (store, _, clock) = make(show: true)
        let approvals = ApprovalsStore(client: PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: clock.now))
        await approvals.load()
        approvals.replaceLive(with: [])
        store.showNext(from: approvals)
        let first = store.card
        XCTAssertNotNil(first, "the preview has something parked")

        approvals.add(request("new"))
        XCTAssertEqual(store.card, first, "a live request that arrives waits its turn")
        XCTAssertTrue(store.stands(in: approvals))
        store.showNext(from: approvals)
        XCTAssertEqual(store.card, .live(request("new")))

        // Answered on another device while it was being read.
        approvals.replaceLive(with: [request("other")])
        XCTAssertFalse(store.stands(in: approvals))
        await store.answer(live: .once, in: approvals)
        XCTAssertEqual(store.card, .live(request("new")), "the next request did not take its place")
        XCTAssertEqual(approvals.live.map(\.id), ["other"], "and was not answered in its place")
        XCTAssertEqual(store.answering, .reading)
    }

    func test_oneAnswerAnswersOneCard() async {
        let (store, _, clock) = make(show: true)
        let approvals = ApprovalsStore(client: PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: clock.now))
        await approvals.load()
        let before = approvals.parked.count
        XCTAssertGreaterThan(before, 0)
        store.showNext(from: approvals)
        await store.answer(parked: .dismiss, in: approvals)
        XCTAssertEqual(store.answering, .answered)
        await store.answer(parked: .dismiss, in: approvals)
        XCTAssertEqual(approvals.parked.count, before - 1, "a second click answers nothing")
    }

    func test_wordsSayWhatTheNumbersAre() {
        XCTAssertEqual(RecapWords.headline(Recap(since: 0, until: 0, show: true, finished: 1)), "1 job finished while you were away")
        XCTAssertEqual(RecapWords.headline(Recap(since: 0, until: 0, show: true, finished: 3, failed: 1)), "3 jobs finished and 1 didn't work out")
        XCTAssertEqual([45, 720, 7200, 12_000].map(RecapWords.time), ["45 s", "12 min", "2 h", "3 h 20 min"])
        XCTAssertEqual([59, 119, 180].map(RecapWords.hours(minutes:)), ["59 min", "1 hour", "3 hours"], "rounded down")
        let failed = Recap.Item(sessionID: "s", agent: .init(id: "a", name: "A"), title: "T", started: 0, ended: 1, workedSeconds: 60, ok: false, facts: ["1 command run"], notDone: 2)
        XCTAssertEqual(RecapWords.line(failed), "Didn't work out · 2 steps not done · Worked 1 min · 1 command run")

        var year = RecapYear(year: 2026, jobs: 3, since: 1_790_000_000)
        year.months[8] = 3
        XCTAssertNil(RecapWords.busiest(year), "one month alone is not the busiest")
        year.months[11] = 5
        XCTAssertEqual(RecapWords.busiest(year), "December")
        XCTAssertEqual(RecapWords.countingSince(year), "Counted since September")
    }

    func test_namesAreOffThePictureUntilTheOwnerPutsThemOn() {
        XCTAssertFalse(YearChoices().names)
    }

    /// Pictures for a reviewer when `HERON_PROOF_DIR` names a folder; otherwise it checks that the poster draws.
    func test_thePosterDrawsAtItsSize() throws {
        let year = RecapYear(year: 2026, jobs: 214, since: 1_772_323_200, months: [0, 0, 12, 18, 25, 31, 22, 9, 27, 30, 24, 16], workedSeconds: 346_000,
                             agents: [.init(id: "heron", name: "Heron", jobs: 120, workedSeconds: 200_000),
                                      .init(id: "ada", name: "Ada", jobs: 94, workedSeconds: 146_000, estimateMinutes: 20)], savedMinutes: 1880)
        var faces: [String: CGImage] = [:]
        for id in YearPoster.cast(year) { faces[id] = AvatarPicture.image(look: AgentLook(), mood: .done, framing: .full, pixels: 512) }
        let picture = try XCTUnwrap(YearPicture(YearPoster(year: year, choices: YearChoices(), faces: faces)))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: picture.png))
        XCTAssertEqual([bitmap.pixelsWide, bitmap.pixelsHigh], [1080, 1350])
        if let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty {
            let dir = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try picture.png.write(to: dir.appendingPathComponent("year.png"))
        }
    }

    func test_theYearIsTheCalendarYearInEveryCalendar() {
        let september = Date(timeIntervalSince1970: 1_790_000_000)
        for id in [Calendar.Identifier.hebrew, .buddhist, .islamicUmmAlQura] {
            var calendar = Calendar(identifier: id)
            calendar.timeZone = .gmt
            let store = RecapStore(client: PreviewCoreClient(), now: { september }, calendar: calendar)
            XCTAssertEqual(store.thisYear, 2026)
            XCTAssertEqual(store.latestYear, 2026)
            XCTAssertEqual(RecapWords.countingSince(RecapYear(year: 2026, jobs: 1, since: 1_790_000_000), calendar: calendar), "Counted since September")
        }
    }
}
