import CoreGraphics
import HeronAvatar
@testable import HeronVisit
import XCTest

/// The team's office on a phone: closer than on the Mac, so its owner looks around, and nobody gets lost outside the view.
@MainActor
final class OfficeScreenTests: XCTestCase {
    private let phone = CGSize(width: 393, height: 852)

    private func team(_ count: Int, _ state: (Int) -> OfficeNow.State = { _ in .working }) -> OfficeNow {
        OfficeNow(agents: (0..<count).map { .init(id: $0 == 0 ? "heron" : "a\($0)", name: "Agent \($0)", state: state($0)) })
    }

    private func office(_ now: OfficeNow) -> OfficeStage {
        let stage = OfficeStage(night: false, still: true, screen: .phone)
        stage.update(now)
        stage.resize(phone)
        stage.cover(top: 110, bottom: 190)
        stage.frame(1.0 / 60)
        return stage
    }

    func testEveryoneHasADeskOfTheirOwnAndANameOnThePhone() {
        for count in [1, 3, 8, 12] {
            let stage = office(team(count)), heads = stage.heads()
            XCTAssertEqual(Set(heads.map(\.id)).count, count)
            XCTAssertEqual(Set(heads.compactMap { stage.whereabouts(of: $0.id)?.spot?.key }).count, count, "\(count) agents share a desk")
            for head in heads {
                XCTAssertTrue((0...phone.width).contains(head.crown.x), head.id)
                XCTAssertTrue((100...(phone.height - 185)).contains(head.crown.y) || head.away == nil, head.id)
            }
        }
    }

    func testAFingerBringsWhoeverIsOutOfSightIntoView() throws {
        let stage = office(team(12))
        // Close enough that not everyone fits.
        stage.zoom(by: 2.5)
        stage.frame(1.0 / 60)
        let hidden = try XCTUnwrap(stage.heads().first { $0.away == .right || $0.away == .left })
        let way: CGFloat = hidden.away == .right ? -60 : 60
        var seen = false
        for _ in 0..<20 where !seen {
            stage.drag(by: CGSize(width: way, height: 0))
            stage.frame(1.0 / 60)
            seen = stage.heads().first { $0.id == hidden.id }?.away.map { $0 == .above || $0 == .below } ?? true
        }
        XCTAssertTrue(seen)
    }

    func testChoosingSomeoneBringsTheCameraToThem() throws {
        let stage = office(team(12))
        // Close enough that not everyone fits.
        stage.zoom(by: 2.5)
        stage.frame(1.0 / 60)
        let hidden = try XCTUnwrap(stage.heads().first { $0.away != nil })
        stage.select(hidden.id)
        stage.frame(1.0 / 60)
        XCTAssertNil(stage.heads().first { $0.id == hidden.id }?.away)
    }

    func testWhoeverWaitsOrWorksHasADeskBeforeTheFreeOnes() {
        let now = team(15) { $0 == 14 ? .waiting : $0 == 13 ? .working : .idle }
        let shown = OfficeStage.shown(now.agents).map(\.id)
        XCTAssertEqual(shown.count, OfficeStage.most)
        XCTAssertTrue(shown.contains("a14") && shown.contains("a13"))
        XCTAssertEqual(shown, now.agents.map(\.id).filter(shown.contains), "desks follow the order of the list")
    }

    func testEveryoneIsAtTheirDeskWhileTheComputerIsAway() {
        let stage = office(team(4) { _ in .idle })
        stage.isAway = true
        stage.frame(1.0 / 60)
        let desks = Set(stage.room.desks.map(\.spot.key))
        for id in ["heron", "a1", "a2", "a3"] { XCTAssertTrue(desks.contains(stage.whereabouts(of: id)?.spot?.key ?? ""), id) }
    }

    /// Building the place outside takes seconds on a slow Mac, and holds up everything else that loads.
    func testRoomsShareOnePictureOfWhatIsOutside() async throws {
        OfficeOutside.forget()
        async let first = OfficeOutside.take("lake", night: false)
        async let second = OfficeOutside.take("lake", night: false)
        let (a, b) = await (first, second)
        guard let a, let b else { throw XCTSkip("no graphics chip to draw with") }
        XCTAssertTrue(a === b, "the place was built twice")
        XCTAssertTrue(OfficeOutside.underway.isEmpty)
    }

    func testARoomThatIsGoneTakesNoPicture() async {
        OfficeOutside.forget()
        autoreleasepool { _ = office(team(1)) }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(OfficeOutside.underway.isEmpty)
        XCTAssertNil(OfficeOutside.known("lake", night: false))
    }

    func testATripKeepsTheFurnitureTheOwnerPlaced() throws {
        let planner = OfficePlanner.shared, mine = planner.style(planner.first, "cabin", furniture: true)
        XCTAssertEqual(planner.office(mine, in: "cabin"), mine)
        let space = planner.office(mine, in: "space")
        XCTAssertEqual(space.style, "space")
        XCTAssertEqual(planner.office(mine, in: "space"), space)
    }
}
