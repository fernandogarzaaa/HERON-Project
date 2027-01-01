#if os(iOS)
import AVFoundation
@testable import HeronGlance
import XCTest
@testable import HeronPhone

/// Talking to an agent on the Watch, without a Watch.
@MainActor
final class WatchTalkTests: XCTestCase {
    private let id = UUID()
    private var onWatch: [Bool] = []

    private func model(allowed: Bool = true) async -> PhoneModel {
        let settings = UserDefaults(suiteName: UUID().uuidString)!
        let demo = DemoLink()
        let model = PhoneModel(vault: MemoryVault([Computer(id: "one", name: "Mac", hosts: ["mac.local"], port: 7879, fingerprint: "A", key: "k")]), settings: settings, connect: { _ in demo })
        model.resume()
        for _ in 0..<500 where model.status != .awake { try? await Task.sleep(for: .milliseconds(10)) }
        if allowed { model.allowAI() }
        return model
    }

    private func talk(_ model: PhoneModel, isOnCall: Bool = false, hears words: String = "What are you working on?") -> WatchTalk {
        WatchTalk(model, isOnCall: { isOnCall }, onChange: { [weak self] in self?.onWatch.append($0) }, recognize: { file in
            XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3]))
            return words
        })
    }

    @discardableResult
    private func ask(_ talk: WatchTalk, _ what: TalkAsk.What, id: UUID? = nil) async -> [TalkTell] {
        TalkWire.tells(await withCheckedContinuation { done in talk.hear(TalkWire.pack(TalkAsk(id ?? self.id, what))) { done.resume(returning: $0) } })
    }

    /// Everything up to the end of the answer, or of the talk.
    private func listen(_ talk: WatchTalk, after last: inout Int) async -> [TalkTell] {
        var all: [TalkTell] = []
        for _ in 0..<40 {
            for tell in await ask(talk, .next(after: last)) {
                XCTAssertEqual(tell.number, last + 1, "each one once, in order")
                last = tell.number
                all.append(tell)
                if tell.what == .done { return all }
                if case .over = tell.what { return all }
            }
        }
        XCTFail("the answer never ended")
        return all
    }

    private func words(_ tells: [TalkTell]) -> String { tells.compactMap { if case .says(let words, _) = $0.what { words } else { nil } }.joined(separator: " ") }

    func testAPhraseIsHeardAndAnsweredOutLoud() async {
        let talk = talk(await model())
        var last = 0
        await ask(talk, .begin(agent: "willow"))
        let hello = await listen(talk, after: &last)
        XCTAssertTrue(words(hello).contains("Willow"))
        await ask(talk, .said(phrase: 1, sound: Data([1, 2, 3]), seconds: 2, cutIn: false))
        let answer = await listen(talk, after: &last)
        XCTAssertEqual(answer.first?.what, .heard("What are you working on?"))
        XCTAssertFalse(words(answer).isEmpty)
        XCTAssertTrue(answer.allSatisfy { $0.phrase == 1 })
        XCTAssertEqual(onWatch, [true])
        await ask(talk, .hangUp)
        XCTAssertNil(talk.talk)
        XCTAssertEqual(onWatch, [true, false])
    }

    func testSwitchWhileRecognizingEndsTheWatchTalkWithoutPostingToEitherComputer() async throws {
        let name = "watch-switch-\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        let first = DemoLink(), second = DemoLink()
        let computers = ["one", "two"].map { Computer(id: $0, name: $0, hosts: [], port: 7879, fingerprint: $0, key: "k") }
        let model = PhoneModel(vault: MemoryVault(computers), settings: settings, connect: { $0.id == "one" ? first : second })
        defer { model.pause() }
        model.resume()
        for _ in 0..<500 where model.status != .awake { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.status, .awake)
        model.allowAI()
        let talk = WatchTalk(model, isOnCall: { false }, onChange: { _ in }, recognize: { _ in
            await MainActor.run { model.choose("two") }
            return "Describe this afternoon."
        })
        var last = 0
        await ask(talk, .begin(agent: "heron"))
        _ = await listen(talk, after: &last)
        await ask(talk, .said(phrase: 1, sound: Data([1, 2, 3]), seconds: 1, cutIn: false))
        let answer = await listen(talk, after: &last)
        XCTAssertEqual(model.chosen, "two")
        guard let final = answer.last, case .over(let reason?) = final.what, !reason.isEmpty else { return XCTFail("The first talk should end on a switch.") }
        XCTAssertNil(talk.talk)
        for peer in [first, second] {
            let chats = await peer.conversations()
            XCTAssertFalse(chats.contains { $0.id == "demo-call" })
        }
    }

    func testAYesOnTheWatchAllowsNothing() async {
        let model = await model()
        await model.refresh()
        let waits = model.needs.count, talk = talk(model, hears: "Yes, go ahead.")
        XCTAssertGreaterThan(waits, 0)
        var last = 0
        await ask(talk, .begin(agent: "willow"))
        _ = await listen(talk, after: &last)
        await ask(talk, .said(phrase: 1, sound: Data([1, 2, 3]), seconds: 1, cutIn: false))
        let answer = await listen(talk, after: &last)
        XCTAssertTrue(answer.contains { $0.what == .needsYou })
        XCTAssertTrue(words(answer).contains("on your iPhone"))
        await model.refresh()
        XCTAssertEqual(model.needs.count, waits)
    }

    func testGoodbyeEndsItAndNothingWithoutLeave() async {
        var last = 0
        let bye = talk(await model(), hears: "Goodbye Heron")
        await ask(bye, .begin(agent: "heron"))
        _ = await listen(bye, after: &last)
        await ask(bye, .said(phrase: 1, sound: Data([1, 2, 3]), seconds: 1, cutIn: false))
        let end = await listen(bye, after: &last)
        XCTAssertEqual(end.last?.what, .over(nil))
        XCTAssertNil(bye.talk)

        for talk in [talk(await model(allowed: false)), talk(await model(), isOnCall: true)] {
            last = 0
            await ask(talk, .begin(agent: "heron"))
            let told = await listen(talk, after: &last)
            guard told.count == 1, case .over(let why?) = told[0].what else { return XCTFail("it has to say why it can't") }
            XCTAssertTrue(why.contains("iPhone"))
        }
        let old = await ask(bye, .next(after: 7), id: UUID())
        XCTAssertEqual(old, [TalkTell(number: 8, phrase: 0, what: .over(nil))], "a Watch left behind hears that it is over")
    }

    func testAPhraseEndsAfterAPauseAndAClickIsNone() {
        var gate = SpeechGate()
        func hear(_ level: Float, from: Double, to: Double) -> [SpeechGate.Heard] { stride(from: from, to: to, by: 0.1).map { gate.hear(level, at: $0) } }
        XCTAssertTrue(hear(-52, from: 0, to: 2).allSatisfy { $0 == .quiet })
        XCTAssertEqual(gate.hear(-15, at: 2), .quiet, "a knock")
        XCTAssertTrue(hear(-52, from: 2.1, to: 3).allSatisfy { $0 == .quiet })
        XCTAssertEqual(hear(-22, from: 3, to: 5).last, .speaking)
        XCTAssertEqual(hear(-52, from: 5, to: 5.8).last, .speaking, "a breath")
        XCTAssertEqual(hear(-52, from: 5.8, to: 6.3).last, .over)
        gate.again()
        XCTAssertEqual(hear(-52, from: 0, to: 8.2).last, .stale)
        gate.again()
        XCTAssertEqual(hear(-20, from: 0, to: 24.2).last, .over, "it has to fit in one message")
    }

    func testOnlyAsMuchSoundAsOneMessageTakes() {
        let part = TalkTell(number: 1, phrase: 1, what: .says("Hi.", sound: Data(count: 30_000)))
        let done = TalkTell(number: 3, phrase: 1, what: .done)
        XCTAssertEqual(TalkWire.fitting([part, part, done]).count, 1)
        XCTAssertEqual(TalkWire.fitting([part, done]).count, 2)
        XCTAssertEqual(TalkWire.fitting([TalkTell(number: 1, phrase: 1, what: .says("Hi.", sound: Data(count: 70_000)))]).count, 1, "never stuck")
        XCTAssertLessThan(TalkWire.pack(TalkAsk(id, .said(phrase: 1, sound: Data(count: TalkWire.mostSound), seconds: 24, cutIn: false))).count, 64_000)
    }

    func testALongSentenceIsCutWhereItIsQuietAndCanBePlayed() async throws {
        // 14 seconds of a tone, silent for a moment after 9.
        let samples: [Float] = (0..<14 * WatchSound.rate).map { i in (216_000..<218_400).contains(i) ? 0 : sin(Float(i) * 0.06) * 0.5 }
        let parts = WatchSound.parts(samples)
        XCTAssertEqual(parts.map(\.count).reduce(0, +), samples.count)
        XCTAssertEqual(parts.count, 2)
        XCTAssertTrue((216_000...218_400).contains(parts[0].count))
        let packed = await WatchSound.pack(samples)
        // Two, or more where the encoder made one too big.
        XCTAssertGreaterThanOrEqual(packed.count, 2)
        var seconds = 0.0
        for part in packed {
            XCTAssertLessThan(part.count, TalkWire.mostSound)
            seconds += try AVAudioPlayer(data: part).duration
        }
        XCTAssertEqual(seconds, 14, accuracy: 0.5)
        XCTAssertTrue(WatchSound.parts([]).isEmpty)
    }
}
#endif
