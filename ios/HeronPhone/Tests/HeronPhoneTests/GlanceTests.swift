import HeronGlance
import HeronPush
import XCTest
@testable import HeronPhone

@MainActor
final class GlanceTests: XCTestCase {
    private func glance(at: Date = .now, waiting: Int = 1, working: Int = 2) -> Glance {
        Glance(computer: "one", at: at, waiting: waiting, working: working, finished: 213, agents: [.init(id: "w", name: "Willow", state: .waiting)], asks: [.init(id: "q", agent: "w", words: "Willow wants to change a file")])
    }

    private func store() -> GlanceStore { GlanceStore(folder: FileManager.default.temporaryDirectory.appending(path: "glance-\(UUID().uuidString)")) }

    /// The demo's agents and question, at a computer that is really paired.
    func testTheWidgetsLearnWhoAndHowManyAndNeverWhat() async throws {
        let one = Computer(id: "one", name: "Mac", hosts: ["mac.local"], port: 7879, fingerprint: "A", key: "k")
        let demo = DemoLink()
        let model = PhoneModel(vault: MemoryVault([one]), connect: { _ in demo })
        XCTAssertNil(model.glance, "nothing before the computer said it")
        await model.refresh()
        let glance = try XCTUnwrap(model.glance), need = try XCTUnwrap(model.needs.first)
        XCTAssertEqual([glance.computer, glance.agents.first?.id, glance.asks.first?.agent], ["one", "willow", "willow"])
        XCTAssertEqual([glance.waiting, glance.agents.filter { $0.state == .waiting }.count], [model.needs.count, 1])
        XCTAssertEqual(glance.working, glance.agents.filter { $0.state == .working }.count)
        let kept = String(decoding: try JSONEncoder().encode(glance), as: UTF8.self)
        XCTAssertFalse(need.summary.isEmpty)
        for secret in [need.summary, need.detail] + model.workers.compactMap(\.detail) + model.conversations.map(\.title) where !secret.isEmpty {
            XCTAssertFalse(kept.contains(secret), secret)
        }
        model.choose(PhoneModel.demoID)
        await model.refresh()
        XCTAssertNil(model.glance, "made-up numbers are not shown")
    }

    func testOldNumbersAreNotShown() {
        let now = Date.now
        XCTAssertEqual(glance(at: now).news(at: now), .needs)
        XCTAssertEqual(glance(at: now, waiting: 0).news(at: now), .working)
        XCTAssertEqual(glance(at: now, waiting: 0, working: 0).news(at: now), .quiet)
        XCTAssertEqual(glance(at: now).news(at: now.addingTimeInterval(3601)), .old)
        XCTAssertEqual([glance().needsWords, glance(waiting: 2).needsWords, glance().finishedWords], ["1 needs you", "2 need you", "213 jobs finished"])
    }

    func testANotificationBringsNumbersOnlyFromItsOwnComputerAndOnlyNews() {
        let now = Date.now, before = glance(at: now.addingTimeInterval(-100))
        var it = before
        XCTAssertFalse(it.hear(working: 0, waiting: 0, from: "two", at: now, now: now))
        XCTAssertFalse(it.hear(working: 0, waiting: 0, from: "one", at: now.addingTimeInterval(-200), now: now), "it came late")
        XCTAssertFalse(it.hear(working: -1, waiting: 0, from: "one", at: now, now: now))
        XCTAssertEqual(it, before)
        XCTAssertTrue(it.hear(working: 5, waiting: 0, from: "one", at: now.addingTimeInterval(50), now: now))
        XCTAssertEqual([it.working, it.waiting, it.agents.count, it.asks.count], [5, 0, 0, 0], "it doesn't say who")
        XCTAssertEqual(it.at, now, "a fast clock at the computer keeps nothing on screen for longer")
        XCTAssertNil(it.finishedWords, "it doesn't say how many finished, and the old count is not news")
    }

    func testANoteFromAnOlderComputerHasNoNumbers() throws {
        let old = try JSONDecoder().decode(PushNote.self, from: Data(#"{"kind":"done","title":"t","body":"b","level":"active","computer":"one"}"#.utf8))
        XCTAssertNil(old.working)
        XCTAssertNil(old.waiting)
        let new = try JSONDecoder().decode(PushNote.self, from: Data(#"{"kind":"done","title":"t","body":"b","level":"active","computer":"one","at":5,"working":3,"waiting":0}"#.utf8))
        XCTAssertEqual([new.working, new.waiting], [3, 0])
    }

    func testWhatIsKeptGoesWithItsComputer() {
        let store = store()
        store.write(glance())
        XCTAssertFalse(store.follow(chosen: "one", paired: ["one", "two"]))
        XCTAssertFalse(store.follow(chosen: PhoneModel.demoID, paired: ["one"]), "looking at the demo changes nothing")
        XCTAssertEqual(store.read()?.computer, "one")
        XCTAssertTrue(store.follow(chosen: "two", paired: ["two", "one"]))
        XCTAssertNil(store.read())
        store.write(glance())
        XCTAssertTrue(store.follow(chosen: nil, paired: []), "the last computer is gone")
        store.write(glance())
        XCTAssertTrue(store.follow(chosen: PhoneModel.demoID, paired: []))
        XCTAssertNil(store.read())
    }

    func testPicturesAreKeptByNameAndNothingElseIsWritten() {
        let store = store(), name = GlanceStore.name(for: "a look")
        var it = glance()
        it.agents[0].face = name
        XCTAssertEqual(store.missing(it), [name])
        XCTAssertFalse(store.add(Data([1]), named: "../glance.json"))
        XCTAssertFalse(store.add(Data([1]), named: "glance.json"))
        XCTAssertTrue(store.add(Data([1]), named: name))
        XCTAssertTrue(store.missing(it).isEmpty)
        store.tidy(it)
        XCTAssertNotNil(store.picture(name))
        store.tidy(glance())
        XCTAssertNil(store.picture(name))
        store.clear()
    }

    func testOnlyTheExactLinkShowsWhatWaits() throws {
        XCTAssertTrue(GlanceLink.isNeeds(GlanceLink.needs))
        for other in ["heron://needs/x", "heron://needs?h=evil", "heron://needs.evil", "heron://pair?v=1", "https://needs", "heron:needs", "heron://a@needs"] {
            XCTAssertFalse(GlanceLink.isNeeds(try XCTUnwrap(URL(string: other))), other)
        }
        XCTAssertNil(PairLink(GlanceLink.needs.absoluteString))
    }

    func testDelayedQuestionOpensOnlyItsOriginalPendingItem() {
        let sent = Date(timeIntervalSince1970: 120)
        let question = GlanceWire.Question(need: "q", computer: "one", sentAt: sent)
        let packed = GlanceWire.pack(.question(question))
        XCTAssertEqual(GlanceWire.open(packed), .question(question))
        XCTAssertEqual(question.target(on: "one", waiting: ["other", "q"], at: sent), "q")
        XCTAssertNil(question.target(on: "two", waiting: ["q"], at: sent))
        XCTAssertNil(question.target(on: "one", waiting: ["other"], at: sent))
        XCTAssertNil(question.target(on: "one", waiting: ["q"], at: sent.addingTimeInterval(600)))
    }

    func testTalkLabelFollowsTheMainAssistantAndDropsOutdatedNames() {
        var snapshot = glance()
        snapshot.agents.append(.init(id: "heron", name: "Indigo", state: .resting))
        XCTAssertEqual(snapshot.mainTalkLabel, "Talk to Indigo")
        XCTAssertTrue(snapshot.hear(working: 1, waiting: 0, from: snapshot.computer, at: snapshot.at.addingTimeInterval(10)))
        XCTAssertEqual(snapshot.mainTalkLabel, "Talk to your main assistant")
    }

    func testTheWatchReadsWhatTheIPhoneSends() {
        for message in [GlanceWire.Message.glance(glance()), .glance(nil), .want(["a"]), .show("live-1")] { XCTAssertEqual(GlanceWire.open(GlanceWire.pack(message)), message) }
        XCTAssertNil(GlanceWire.open(["glance": Data([1, 2])]), "a broken one is not an empty one")
        XCTAssertNil(GlanceWire.open([:]))
    }
}
