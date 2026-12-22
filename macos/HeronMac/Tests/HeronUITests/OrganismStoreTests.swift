import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class OrganismStoreTests: XCTestCase {
    func testPauseAndResumeMoveTheLoopAndAskTheCore() {
        let store = OrganismStore()
        var commands: [OrganismCommand] = []
        store.onCommand = { commands.append($0) }
        store.apply(CoreEvent(runID: "run", kind: .feedbackTick(iteration: 1, verdict: "success", status: "active")), openSession: nil)
        store.pause()
        XCTAssertEqual(store.continuity.status, "paused")
        store.pause()
        store.resume()
        XCTAssertEqual(store.continuity.status, "active")
        XCTAssertEqual(commands, [.pause("run"), .resume("run")])
    }

    func testHandoffFollowsTheOpenSessionAndExpandsTheCapsule() {
        let store = OrganismStore()
        var followed: [String] = []
        store.onFollow = { followed.append($0) }
        store.apply(CoreEvent(sessionID: "s1", runID: "run", kind: .sessionHandoff(fromSession: "s1", toSession: "s2", generation: 1, reason: "context_pressure", tainted: true)), openSession: "s1")
        XCTAssertEqual(followed, ["s2"])
        XCTAssertFalse(store.continuity.expanded)
        store.toggleCapsule()
        XCTAssertTrue(store.continuity.expanded)
        store.apply(CoreEvent(sessionID: "s2", runID: "run", kind: .sessionHandoff(fromSession: "s2", toSession: "s3", generation: 2, reason: "manual", tainted: true)), openSession: "elsewhere")
        XCTAssertEqual(followed, ["s2"])
        XCTAssertEqual(store.continuity.chainLabel, "Session 1 → Session 2 → Session 3")
        XCTAssertEqual(store.continuity.currentSessionID, "s3")
    }
}
