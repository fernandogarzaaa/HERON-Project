import XCTest
@testable import HeronPhone

private actor UnrestrictedLink: HeronLink {
    var on: Bool
    init(on: Bool) { self.on = on }
    func set(_ on: Bool) { self.on = on }

    func hello() -> Hello {
        var hello = Hello(computer: "one", hosts: [], ready: true)
        hello.unrestricted = on
        return hello
    }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) -> Transcript { Transcript(id: id, title: "", messages: [], busy: false, team: false) }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) {}
    func send(_ message: Outgoing) -> String { "s" }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { _ in } }
}

@MainActor
final class UnrestrictedNoticeTests: XCTestCase {
    func testTheBannerShowsOnlyWhileUnrestrictedModeIsOn() {
        XCTAssertFalse(UnrestrictedNotice.isVisible(nil))
        XCTAssertFalse(UnrestrictedNotice.isVisible(false))
        XCTAssertTrue(UnrestrictedNotice.isVisible(true))
    }

    func testTheNoticeNamesTheModeAndAddsRemainingTimeWhenTheComputerSaidWhenItEnds() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(UnrestrictedNotice.text(now: now),
                       "Unrestricted mode is on. Heron acts almost always without asking, and its commands run without the sandbox.")
        XCTAssertEqual(UnrestrictedNotice.text(until: now.addingTimeInterval(90 * 60), now: now),
                       "Unrestricted mode is on. Heron acts almost always without asking, and its commands run without the sandbox. 1 h 30 min left.")
        XCTAssertEqual(UnrestrictedNotice.text(until: now.addingTimeInterval(45), now: now),
                       "Unrestricted mode is on. Heron acts almost always without asking, and its commands run without the sandbox. less than a minute left.")
        XCTAssertEqual(UnrestrictedNotice.remaining(20 * 60), "20 min")
    }

    func testThePhoneHearsUnrestrictedModeFromHello() async throws {
        let link = UnrestrictedLink(on: true)
        let computer = Computer(id: "one", name: "one", hosts: ["one.local"], port: 7879, fingerprint: "A", key: "k")
        let model = PhoneModel(vault: MemoryVault([computer]), settings: UserDefaults(suiteName: "heron-unres-\(UUID().uuidString)")!, connect: { _ in link })
        model.resume()
        for _ in 0..<500 where !model.unrestricted { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.unrestricted)
        XCTAssertTrue(UnrestrictedNotice.isVisible(model.unrestricted))
        await link.set(false)
        await model.refresh()
        XCTAssertFalse(model.unrestricted)
        XCTAssertFalse(UnrestrictedNotice.isVisible(model.unrestricted))
    }

    func testHelloReadsUnrestrictedFromTheComputer() throws {
        let on = try Wire.decode(Hello.self, Data(#"{"computer":"Mac","hosts":[],"ready":true,"unrestricted":true}"#.utf8))
        XCTAssertEqual(on.unrestricted, true)
        let old = try Wire.decode(Hello.self, Data(#"{"computer":"Mac","hosts":[],"ready":true}"#.utf8))
        XCTAssertNil(old.unrestricted)
        XCTAssertFalse(UnrestrictedNotice.isVisible(old.unrestricted))
    }

    func testHelloReadsTheUnrestrictedModeObjectAndTheLegacyUntilField() throws {
        let shaped = try Wire.decode(Hello.self, Data(#"{"computer":"Mac","hosts":[],"ready":true,"unrestricted":true,"unrestricted_mode":{"active":true,"expires_at":1800003600,"remaining_secs":3600,"expired":false}}"#.utf8))
        XCTAssertEqual(shaped.unrestricted, true)
        XCTAssertEqual(shaped.unrestrictedUntil, 1_800_003_600)
        XCTAssertEqual(shaped.unrestrictedMode?.remainingSecs, 3600)
        XCTAssertTrue(UnrestrictedNotice.isVisible(shaped.unrestricted))

        let expired = try Wire.decode(Hello.self, Data(#"{"computer":"Mac","hosts":[],"ready":true,"unrestricted_mode":{"active":false,"expires_at":1,"remaining_secs":0,"expired":true}}"#.utf8))
        XCTAssertEqual(expired.unrestricted, false)
        XCTAssertFalse(UnrestrictedNotice.isVisible(expired.unrestricted))

        let legacy = try Wire.decode(Hello.self, Data(#"{"computer":"Mac","hosts":[],"ready":true,"unrestricted":true,"unrestricted_until":1800003600}"#.utf8))
        XCTAssertEqual(legacy.unrestricted, true)
        XCTAssertEqual(legacy.unrestrictedUntil, 1_800_003_600)
        XCTAssertNil(legacy.unrestrictedMode)
    }
}
