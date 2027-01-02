#if os(iOS)
import HeronAvatar
import HeronVisit
@testable import HeronPhone
import XCTest

/// What the phone's office says about the team, and when the camera is close to the main agent instead.
@MainActor
final class TeamRoomTests: XCTestCase {
    private func worker(_ id: String, _ state: Worker.State, saved: Bool = true) -> Worker {
        Worker(id: id, name: id.capitalized, state: state, saved: saved, sessionId: saved ? nil : "s")
    }

    private func now(_ workers: [Worker], asking: Set<String> = [], voices: [String: AgentVoiceState] = [:], awake: Bool = true) -> OfficeNow {
        TeamRoom.now(workers: workers, office: nil, mainName: "Pip", look: { _ in AgentLook() }, asking: asking, teams: [], voices: voices, awake: awake)
    }

    func testTheOfficeShowsTheTrueStates() {
        let team = [worker("heron", .idle), worker("reed", .working), worker("mango", .error), worker("guest", .thinking, saved: false)]
        let office = now(team, asking: ["heron"])
        XCTAssertEqual(office.agents.map(\.id), ["heron", "reed", "mango", "guest"])
        XCTAssertEqual(office.agents.map(\.state), [.waiting, .working, .error, .thinking])
        XCTAssertEqual(now(team, voices: ["reed": .speaking]).agents[1].state, .talking)
        XCTAssertTrue(now(team, awake: false).agents.allSatisfy { $0.state == .idle }, "nobody knows what they do now")
    }

    func testTheMainAgentIsThereBeforeTheComputerAnswers() {
        XCTAssertEqual(now([]).agents.map(\.name), ["Pip"])
    }

    func testTheCameraIsCloseOnlyForTheMainAgentAlone() {
        let loft = VisitPlace(kind: .office, id: "loft"), deck = VisitPlace(kind: .outdoor, id: "deck")
        XCTAssertFalse(LakeHome.isCloseUp(loft, caller: nil, panel: nil, eats: false))
        XCTAssertFalse(LakeHome.isCloseUp(loft, caller: "reed", panel: .bot("reed"), eats: false))
        XCTAssertTrue(LakeHome.isCloseUp(loft, caller: "heron", panel: nil, eats: false))
        XCTAssertTrue(LakeHome.isCloseUp(loft, caller: nil, panel: .feed, eats: false))
        XCTAssertTrue(LakeHome.isCloseUp(loft, caller: nil, panel: nil, eats: true))
        XCTAssertFalse(LakeHome.isCloseUp(deck, caller: "heron", panel: .feed, eats: true))
    }

    func testTheSavedRoomIsReadAndForgottenWithItsComputer() throws {
        let settings = try XCTUnwrap(UserDefaults(suiteName: "TeamRoomTests"))
        defer { settings.removePersistentDomain(forName: "TeamRoomTests") }
        TeamRoom.save(Data(#"{"style": "cabin"}"#.utf8), computer: "mac", settings: settings)
        XCTAssertEqual(TeamRoom.load(computer: "mac", settings: settings)?.style, "cabin")
        XCTAssertEqual(TeamRoom.plan(TeamRoom.load(computer: "mac", settings: settings), style: "space").style, "space")
        TeamRoom.forget(computer: "mac", settings: settings)
        XCTAssertNil(TeamRoom.load(computer: "mac", settings: settings))
    }
}
#endif
