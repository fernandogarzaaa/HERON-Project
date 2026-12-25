import XCTest
@testable import HeronPhone

@MainActor
final class VoicesTests: XCTestCase {
    /// As `list_voices`, `chosen` and `status` in src/server answer.
    func testVoicesAreRead() throws {
        let list = try Wire.decode(VoiceList.self, Data(#"{"engines":[],"voices":[{"engine":"system","id":"system","name":"System","installed":true,"cloned":false},{"engine":"kokoro","id":"af_heart","name":"Heart (American, female)","installed":true,"cloned":false},{"engine":"kokoro","id":"jf_alpha","name":"Alpha (Japanese, female)","installed":false,"cloned":false},{"engine":"pocket","id":"clone-1","name":"Ana (cloned)","installed":true,"cloned":true}]}"#.utf8)).voices
        XCTAssertEqual(list.filter(\.isHere).map(\.id), ["af_heart", "clone-1"])
        XCTAssertEqual(list.map(\.title), ["System", "Heart", "Alpha", "Ana"])
        XCTAssertEqual(list.map(\.more), ["", "American, female", "Japanese, female", "Cloned"])
        let cloning = try Wire.decode(Cloning.self, Data(#"{"available":true,"ready":false,"agent_link":false,"download":{"running":true,"received":5,"bytes":10,"error":null},"clones":[{"id":"clone-1","engine":"pocket","name":"Ana","title":"Ana (cloned)","mine":false,"made_at":1}]}"#.utf8))
        XCTAssertEqual([cloning.available, cloning.ready, cloning.download.running], [true, false, true])
        XCTAssertEqual(cloning.clones.map(\.title), ["Ana (cloned)"])
        XCTAssertNil(try Wire.decode(MadeClone.self, Data(#"{"clone":null}"#.utf8)).clone)
        XCTAssertEqual(try Wire.decode(Reading.self, Data(#"{"id":"clone-1","pages":["a","b","c"]}"#.utf8)).pages.count, 3)
    }

    func testAVoiceIsHeardAndChosenInTheDemo() async throws {
        let model = PhoneModel(vault: MemoryVault())
        model.choose(PhoneModel.demoID)
        await model.loadVoices()
        XCTAssertEqual(model.voices.count, 6)
        XCTAssertEqual(model.chosenVoices["mango"]?.id, "am_puck")
        let emma = try XCTUnwrap(model.voices.first { $0.id == "bf_emma" })
        let heard = await model.sample(emma)
        XCTAssertGreaterThan(heard?.count ?? 0, 48_000, "more than a second")
        let kept = await model.speak(with: emma, agent: "mango")
        XCTAssertTrue(kept)
        await model.loadVoices()
        XCTAssertEqual(model.chosenVoices["mango"], emma)
        XCTAssertEqual(model.cloning?.available, false)
        XCTAssertNil(model.problem)
    }
}
