import XCTest
@testable import HeronPlaces

final class LivingWorldTests: XCTestCase {
    func testHourBucketsFollowTheClock() {
        XCTAssertEqual(PlaceHour.at(hour: 6), .dawn)
        XCTAssertEqual(PlaceHour.at(hour: 10), .morning)
        XCTAssertEqual(PlaceHour.at(hour: 17), .golden)
        XCTAssertEqual(PlaceHour.at(hour: 20), .dusk)
        XCTAssertEqual(PlaceHour.at(hour: 23), .night)
        XCTAssertEqual(PlaceHour.at(hour: 2), .night)
        XCTAssertEqual(PlaceHour.at(hour: 99), .golden)
    }

    func testWeatherMapsFromLakeNamesAndFallsBackToClear() {
        XCTAssertEqual(PlaceWeather.fromLake("clear"), .clear)
        XCTAssertEqual(PlaceWeather.fromLake("clouds"), .partlyCloudy)
        XCTAssertEqual(PlaceWeather.fromLake("fog"), .overcast)
        XCTAssertEqual(PlaceWeather.fromLake("rain"), .rain)
        XCTAssertEqual(PlaceWeather.fromLake(nil), .clear)
        XCTAssertEqual(PlaceWeather.fromLake("hail"), .clear)
    }

    func testAtmosphereKeepsGoldenHourWarmAndRainChangesTheAir() {
        let golden = PlaceAtmosphere.make(hour: .golden, weather: .clear)
        XCTAssertEqual(golden.particles, .goldenMotes)
        XCTAssertGreaterThan(golden.ambientWarmth, 0.9)
        XCTAssertGreaterThan(golden.key.r, golden.key.b)
        XCTAssertFalse(golden.isNight)

        let rain = PlaceAtmosphere.make(hour: .morning, weather: .rain)
        XCTAssertEqual(rain.particles, .rain)
        XCTAssertLessThan(rain.keyIntensity, PlaceAtmosphere.make(hour: .morning, weather: .clear).keyIntensity)

        let night = PlaceAtmosphere.make(hour: .night, weather: .clear)
        XCTAssertTrue(night.isNight)
        XCTAssertEqual(night.particles, .none)

        let live = PlaceAtmosphere.live(weather: nil)
        XCTAssertEqual(PlaceHour.allCases.contains(live.hour), true)
        XCTAssertEqual(PlaceAtmosphere.goldenFallback.hour, .golden)
        XCTAssertGreaterThan(golden.sunElevation, PlaceAtmosphere.make(hour: .dusk, weather: .clear).sunElevation)
        XCTAssertGreaterThan(golden.iblIntensity, rain.iblIntensity)
        XCTAssertGreaterThan(golden.fill.b, golden.key.b)
        XCTAssertGreaterThan(golden.rim.r, golden.rim.b)
        XCTAssertLessThan(golden.rim.b, golden.fill.b)
    }

    func testFocusSessionStartsPausesResumesAndResets() {
        var session = FocusSession(duration: .custom(minutes: 1, breakMinutes: 1))
        XCTAssertEqual(session.phase, .idle)
        XCTAssertEqual(session.cue.posture, "stand")
        session.start(at: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(session.phase, .focusing)
        XCTAssertEqual(session.remaining, 60)
        XCTAssertEqual(session.cue.mood, "focused")
        session.tick()
        XCTAssertEqual(session.remaining, 59)
        session.pause(at: Date(timeIntervalSince1970: 11))
        XCTAssertEqual(session.phase, .paused)
        session.tick()
        XCTAssertEqual(session.remaining, 59, "paused time does not count down")
        session.resume()
        XCTAssertEqual(session.phase, .focusing)
        for _ in 0..<59 { session.tick() }
        XCTAssertEqual(session.phase, .breakTime)
        XCTAssertEqual(session.cue.posture, "lounge")
        session.pause()
        session.resume()
        XCTAssertEqual(session.phase, .breakTime)
        session.reset()
        XCTAssertEqual(session.phase, .idle)
        XCTAssertEqual(session.remaining, 60)
        XCTAssertEqual(session.clock, "1:00")
    }

    func testFocusWireRoundTripAndCustomClamp() {
        var session = FocusSession()
        session.start()
        session.tick()
        var other = FocusSession()
        other.apply(session.wire)
        XCTAssertEqual(other.phase, .focusing)
        XCTAssertEqual(other.remaining, session.remaining)
        XCTAssertEqual(FocusDuration.custom(minutes: 0).workSeconds, 60)
        XCTAssertEqual(FocusDuration.custom(minutes: 200).workSeconds, 180 * 60)
    }

    @MainActor
    func testTwoDevicesShareOneTimerAndTheNewestChangeWins() throws {
        var time = Date(timeIntervalSince1970: 1_000)
        let mac = FocusClock(now: { time }, automatic: false), phone = FocusClock(now: { time }, automatic: false)
        mac.start(duration: .short)
        let started = try XCTUnwrap(mac.unsent)
        mac.sent(started, started)
        XCTAssertNil(mac.unsent)
        phone.hear(started)
        XCTAssertEqual(phone.session.phase, .focusing)
        XCTAssertEqual(phone.session.clock, mac.session.clock)
        XCTAssertNil(phone.unsent, "what it heard is not sent back")

        time.addTimeInterval(60)
        phone.pause()
        let paused = try XCTUnwrap(phone.unsent)
        XCTAssertEqual([paused.left, paused.minutes, paused.rest], [840, 15, 180])
        phone.hear(started)
        XCTAssertEqual(phone.session.phase, .paused, "what was done here and not sent yet is newer")
        mac.hear(paused)
        XCTAssertEqual(mac.session.phase, .paused)
        XCTAssertEqual(mac.session.clock, "14:00")
        mac.hear(started)
        XCTAssertEqual(mac.session.phase, .paused, "an old answer that comes late changes nothing")
        XCTAssertEqual(try JSONDecoder().decode(SharedFocus.self, from: JSONEncoder().encode(paused)), paused)

        mac.hear(SharedFocus(phase: .idle, at: 1_100))
        XCTAssertEqual(mac.session.phase, .idle)
        phone.forget()
        XCTAssertNil(phone.unsent)
        XCTAssertEqual(phone.session.phase, .idle)
    }

    func testOfficePropsRouteToRealActions() {
        XCTAssertEqual(OfficePropShortcut.action(for: "macbook"), .newChat)
        XCTAssertEqual(OfficePropShortcut.action(for: "walnut-desk"), .newChat)
        XCTAssertEqual(OfficePropShortcut.action(for: "coffee_mug"), .takeBreak)
        XCTAssertEqual(OfficePropShortcut.action(for: "paper_airplane"), .inbox)
        XCTAssertEqual(OfficePropShortcut.action(for: "task-card"), .schedules)
        XCTAssertEqual(OfficePropShortcut.action(for: "newspaper"), .morningBriefing)
        XCTAssertEqual(OfficePropShortcut.action(for: "desk_lamp"), .lamp)
        XCTAssertNil(OfficePropShortcut.action(for: "lamp"), "a floor lamp in the team room is only furniture")
        XCTAssertEqual(OfficePropShortcut.action(along: ["mesh", "hero-desk"]), .newChat)
        XCTAssertEqual(OfficePropShortcut.action(for: "piece:desk"), .newChat)
        XCTAssertNil(OfficePropShortcut.action(for: "heron"))
        XCTAssertNil(OfficePropShortcut.action(for: "desktop-icon"))
        XCTAssertNil(OfficePropShortcut.action(for: "mugshot"))
        XCTAssertNil(OfficePropShortcut.action(for: "lampshade"))
        XCTAssertNil(OfficePropShortcut.action(for: nil))
        for action in OfficePropAction.allCases {
            XCTAssertFalse(OfficePropShortcut.title(for: action).isEmpty, action.rawValue)
        }
    }

    func testMailResumeKeepsUnconfirmedMessagesOutOfTheSpokenBrief() {
        for count in [0, 17] {
            let pending = MorningBriefing.compose(mail: count, mailPending: true, hour: 8)
            XCTAssertTrue(pending.spoken.contains("Mail is still catching up"))
            XCTAssertFalse(pending.spoken.contains("inbox is quiet"))
            XCTAssertFalse(pending.spoken.contains("new mail"))
            XCTAssertFalse(pending.spoken.contains("mail preview"))
        }
    }

    func testMorningBriefingUsesTheDayAndNeverInventsMail() {
        let quiet = MorningBriefing.compose(owner: "Sam", hour: 8)
        XCTAssertTrue(quiet.greeting.contains("Sam"))
        XCTAssertTrue(quiet.spoken.contains("Nothing is on the calendar."))
        XCTAssertTrue(quiet.spoken.contains("No recent mail previews"))
        XCTAssertTrue(MorningBriefing.compose(mail: 1).spoken.contains("1 recent mail preview."))

        let busy = MorningBriefing.compose(owner: "", events: ["Design review"], tasks: ["Write the note", "Call Ada"], mail: 2, waiting: 1, hour: 9)
        XCTAssertEqual(busy.greeting, "Good morning.")
        XCTAssertTrue(busy.spoken.contains("Design review"))
        XCTAssertTrue(busy.spoken.contains("2 tasks"))
        XCTAssertTrue(busy.spoken.contains("2 recent mail previews"))
        XCTAssertTrue(busy.spoken.contains("needs your answer"))
    }
}
