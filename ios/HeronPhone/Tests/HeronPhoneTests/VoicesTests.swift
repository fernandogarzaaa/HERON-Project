import XCTest
@testable import HeronPhone

@MainActor
final class VoicesTests: XCTestCase {
    /// As `list_voices`, `chosen` and `status` in src/server answer.
    func testVoicesAreRead() throws {
        let list = try Wire.decode(VoiceList.self, Data(#"{"engines":[],"voices":[{"engine":"system","id":"system","name":"System","installed":true,"cloned":false},{"engine":"kokoro","id":"af_heart","name":"Heart (American, female)","installed":true,"cloned":false},{"engine":"kokoro","id":"jf_alpha","name":"Alpha (Japanese, female)","installed":false,"cloned":false},{"engine":"pocket","id":"clone-1","name":"Ana (cloned)","installed":true,"cloned":true}]}"#.utf8)).voices
        XCTAssertEqual(list.filter(\.isOffered).map(\.id), ["af_heart", "jf_alpha", "clone-1"])
        XCTAssertEqual(list.map(\.title), ["System", "Heart", "Alpha", "Ana"])
        XCTAssertEqual(list.map(\.more), ["", "American, female", "Japanese, female", "Cloned"])
        let cloning = try Wire.decode(Cloning.self, Data(#"{"available":true,"ready":false,"agent_link":false,"clones":[]}"#.utf8))
        XCTAssertEqual([cloning.available, cloning.ready, cloning.agentLink], [true, false, false])
        let packs = try Wire.decode(VoicePacks.self, Data(#"{"available":true,"packs":[{"id":"british","title":"British English","voices":8,"missing":3,"removable":0,"bytes":300}],"engines":[{"id":"pocket","title":"Pocket TTS","about":"Copies.","languages":"English","bytes":124872269,"memory":650000000,"credit":"Kyutai","available":true,"installed":false,"warning":null},{"id":"qwen","title":"Qwen3-TTS","about":"Closer.","languages":"English","bytes":2516100848,"memory":4000000000,"credit":"Qwen","available":true,"installed":true,"warning":"Your Mac has 8 GB."}],"missing":3,"bytes":300,"job":{"id":1,"pack":null,"voice_id":null,"engine":"pocket","files":2,"done_files":0,"received":5,"bytes":10,"state":"running","error":null}}"#.utf8))
        XCTAssertEqual(packs.job?.want, .engine("pocket"))
        XCTAssertEqual(packs.job?.part, 0.5)
        XCTAssertEqual([packs.packs.count, packs.engines.count], [1, 2])
        XCTAssertEqual(packs.engines.map(\.warning), [nil, "Your Mac has 8 GB."])
        XCTAssertTrue(packs.closer)
        XCTAssertNil(try Wire.decode(MadeClone.self, Data(#"{"clone":null}"#.utf8)).clone)
        XCTAssertEqual(try Wire.decode(Reading.self, Data(#"{"id":"clone-1","pages":["a","b","c"]}"#.utf8)).pages.count, 3)
    }

    #if os(iOS)
    func testOnlyWhoeverHasTheSoundSwitchesItOff() throws {
        final class User: Sendable {}
        let recorder = User(), call = User(), told = expectation(description: "the recorder hears of it")
        try AppSound.take(recorder, lost: { told.fulfill() }) {}
        XCTAssertFalse(AppSound.isFree)
        try AppSound.take(call, lost: {}) {}
        wait(for: [told], timeout: 1)
        AppSound.release(recorder) { XCTFail("the call goes on") }
        XCTAssertFalse(AppSound.isFree)
        var isOff = false
        AppSound.release(call) { isOff = true }
        XCTAssertTrue(isOff && AppSound.isFree)
        XCTAssertThrowsError(try AppSound.take(call, lost: {}) { throw CocoaError(.featureUnsupported) })
        XCTAssertTrue(AppSound.isFree)
    }
    #endif

    func testAVoiceIsHeardAndChosenInTheDemo() async throws {
        let model = PhoneModel(vault: MemoryVault(), settings: try XCTUnwrap(UserDefaults(suiteName: "voices-\(UUID().uuidString)")))
        model.choose(PhoneModel.demoID)
        await model.loadVoices()
        XCTAssertEqual(model.voices.count, 6)
        XCTAssertEqual(model.voice(of: "mango")?.id, "am_puck")
        let emma = try XCTUnwrap(model.voices.first { $0.id == "bf_emma" })
        let heard = await model.sample(emma)
        XCTAssertGreaterThan(heard?.count ?? 0, 48_000, "more than a second")
        let kept = await model.speak(with: emma, agent: "mango")
        XCTAssertTrue(kept)
        await model.loadVoices()
        XCTAssertEqual(model.voice(of: "mango"), emma)
        XCTAssertEqual(model.cloning?.available, false)
        XCTAssertNil(model.problem)
        // A Personal Voice stays on this phone, until another voice is chosen.
        let mine = Voice(engine: Voice.personal, id: "me", name: "Me", installed: true)
        await model.speak(with: mine, agent: "mango")
        XCTAssertEqual(model.voice(of: "mango")?.id, "me")
        XCTAssertEqual(model.voice(of: "reed")?.id, "bm_george")
        await model.speak(with: emma, agent: "mango")
        XCTAssertEqual(model.voice(of: "mango"), emma)
    }
}
