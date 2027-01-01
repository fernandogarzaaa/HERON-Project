import XCTest
@testable import HeronPhone

@MainActor
final class QuietHoursTests: XCTestCase {
    private let suite = "heron-quiet-\(UUID().uuidString)"
    private let night = QuietHours(from: "23:15", to: "06:45")
    private let off = QuietHours(from: nil, to: nil)

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    private func phone(_ link: QuietLink) -> PhoneModel {
        let mac = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k")
        return PhoneModel(vault: MemoryVault([mac]), signer: OpenSigner(), settings: UserDefaults(suiteName: suite)!, connect: { _ in link })
    }

    func testOpeningQuietHoursCannotSaveDefaultsBeforeOrDuringARefresh() async {
        let link = QuietLink()
        let model = phone(link)
        let early = await model.setQuiet(.usual)
        XCTAssertFalse(early)
        await link.reply(night)
        await model.loadQuietHours()
        let previous = night
        await link.reply(night) {
            XCTAssertEqual(model.quietHours, previous)
            let saved = await model.setQuiet(.usual)
            XCTAssertFalse(saved)
        }
        await model.loadQuietHours()
        let writes = await link.writes
        XCTAssertEqual(writes, [])
        XCTAssertEqual(model.quietHours, night)
    }

    func testAFailedRefreshPreservesTheLastScheduleAndRequiresRetryBeforeSaving() async {
        let link = QuietLink()
        let model = phone(link)
        await link.reply(night)
        await model.loadQuietHours()
        await link.reply(nil)
        await model.loadQuietHours()
        XCTAssertEqual(model.quietHours, night)
        let stale = await model.setQuiet(nil)
        XCTAssertFalse(stale)
        await link.reply(night)
        await model.loadQuietHours()
        let saved = await model.setQuiet(nil)
        XCTAssertTrue(saved)
        let writes = await link.writes
        XCTAssertEqual(writes, [off])
        XCTAssertEqual(model.quietHours, off)
    }

    func testDelayedRefreshCannotUndoANewerReadOnlySchedule() async {
        let link = QuietLink()
        let model = phone(link)
        var locked = night
        locked.readOnly = true
        let latest = locked
        await link.reply(off) {
            await link.reply(latest)
            await model.loadQuietHours()
        }
        await model.loadQuietHours()
        XCTAssertEqual(model.quietHours, latest)
        let changed = await model.setQuiet(.usual)
        XCTAssertFalse(changed)
        let writes = await link.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testDelayedRefreshCannotReappearAfterReselectingTheSameMac() async {
        let link = QuietLink()
        let model = phone(link)
        let current = off
        await link.reply(night) {
            model.choose("one")
            await link.reply(current)
            await model.loadQuietHours()
        }
        await model.loadQuietHours()
        XCTAssertEqual(model.quietHours, off)
    }

    func testCancelledRefreshCannotPublishItsResultOrEnableAnEdit() async {
        let link = QuietLink()
        let model = phone(link)
        await link.reply(night)
        await model.loadQuietHours()
        await link.reply(off) { withUnsafeCurrentTask { $0?.cancel() } }
        await Task { await model.loadQuietHours() }.value
        XCTAssertEqual(model.quietHours, night)
        let changed = await model.setQuiet(.usual)
        XCTAssertFalse(changed)
        let writes = await link.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testSavingPreventsOverlappingWritesAndReads() async {
        let link = QuietLink()
        let model = phone(link)
        await link.reply(night)
        await model.loadQuietHours()
        await link.beforeSave {
            let other = await model.setQuiet(.usual)
            XCTAssertFalse(other)
            await model.loadQuietHours()
        }
        let saved = await model.setQuiet(nil)
        let reads = await link.reads
        let writes = await link.writes
        XCTAssertTrue(saved)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(writes, [off])
        XCTAssertEqual(model.quietHours, off)
    }

    func testQuietHoursOnlyCountsPairedNullTimesAsOff() throws {
        XCTAssertEqual(try Wire.decode(QuietHours.self, Data(#"{"from":null,"to":null}"#.utf8)), off)
        for json in [#"{}"#, #"{"from":"22:00"}"#, #"{"from":null,"to":"07:00"}"#,
                     #"{"from":"22:30:bad","to":"07:00"}"#, #"{"from":"22:00","to":"22:00"}"#] {
            XCTAssertThrowsError(try Wire.decode(QuietHours.self, Data(json.utf8)))
        }
    }

    func testQuietHoursGuideExplainsWhereToCheckAndWhoCanEdit() {
        var guide = PhoneFeatureTour(name: "Pip", connection: .connected)
        XCTAssertEqual(guide.step(.quiet).status, "Check in Quiet hours")
        guide.quietHours = night
        guide.quietHours?.readOnly = true
        XCTAssertTrue(guide.step(.quiet).choice.contains("view only"))
        XCTAssertTrue(guide.step(.quiet).choice.contains("with permission"))
        XCTAssertEqual(guide.step(.quiet).destinations, [.quiet])
    }
}

private actor QuietLink: HeronLink {
    typealias Action = @MainActor @Sendable () async -> Void
    private var hours: QuietHours?
    private var onRead: Action?
    private var onSave: Action?
    private(set) var reads = 0
    private(set) var writes: [QuietHours] = []

    func reply(_ hours: QuietHours?, before action: Action? = nil) {
        self.hours = hours
        onRead = action
    }

    func beforeSave(_ action: @escaping Action) { onSave = action }

    func quietHours() async throws -> QuietHours {
        reads += 1
        let snapshot = hours, action = onRead
        onRead = nil
        await action?()
        guard let snapshot else { throw LinkError.unreachable }
        return snapshot
    }

    func setQuietHours(from: String?, to: String?) async throws -> QuietHours {
        let reply = QuietHours(from: from, to: to)
        writes.append(reply)
        let action = onSave
        onSave = nil
        await action?()
        hours = reply
        return reply
    }

    func hello() -> Hello { Hello(computer: "one", hosts: [], ready: true) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) {}
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { $0.finish() } }
}
