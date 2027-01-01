import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class OrganismStoreTests: XCTestCase {
    func testPauseAndResumeMoveTheLoopAndAskTheCore() async {
        let store = OrganismStore()
        var commands: [OrganismCommand] = []
        store.onCommand = { commands.append($0) }
        store.apply(CoreEvent(runID: "run", kind: .feedbackTick(iteration: 1, verdict: "success", status: "active")), openSession: nil)
        await store.pause()
        XCTAssertEqual(store.continuity.status, "paused")
        await store.pause()
        await store.resume()
        XCTAssertEqual(store.continuity.status, "active")
        XCTAssertEqual(commands, [.pause("run"), .resume("run")])
    }

    func testOnlyRealFeedbackForThisSessionShowsAControl() {
        let store = OrganismStore()
        store.apply(CoreEvent(sessionID: "chat", runID: "ordinary", kind: .text("hello")), openSession: "chat")
        XCTAssertFalse(store.continuity.isVisible)
        store.apply(CoreEvent(sessionID: "chat", runID: "first", kind: .feedbackTick(iteration: 1, verdict: "partial", status: "active")), openSession: "chat")
        XCTAssertTrue(store.continuity.isVisible(in: "chat"))
        XCTAssertFalse(store.continuity.isVisible(in: "other"))
        XCTAssertFalse(store.continuity.isVisible(in: nil))
        store.apply(CoreEvent(sessionID: "chat", runID: "first", kind: .sessionHandoff(fromSession: "chat", toSession: "next", generation: 1, reason: "manual", tainted: false)), openSession: "chat")
        XCTAssertTrue(store.continuity.isVisible(in: "next"))
        store.apply(CoreEvent(sessionID: "chat", runID: "second", kind: .feedbackTick(iteration: 1, verdict: "success", status: "completed")), openSession: "chat")
        XCTAssertFalse(store.continuity.canChangeStatus)
        XCTAssertTrue(store.continuity.handoffs.isEmpty)
    }

    func testFailedPauseKeepsActiveAndAllowsRetry() async {
        let store = OrganismStore()
        store.apply(CoreEvent(runID: "first", kind: .feedbackTick(iteration: 1, verdict: "partial", status: "active")), openSession: nil)
        store.onCommand = { _ in throw CancellationError() }
        await store.pause()
        XCTAssertEqual(store.continuity.status, "active")
        XCTAssertNotNil(store.commandError)
        XCTAssertFalse(store.isChanging)
        store.onCommand = { _ in }
        await store.pause()
        XCTAssertTrue(store.continuity.isPaused)
        XCTAssertNil(store.commandError)
    }

    func testLatePauseCannotChangeAnotherRun() async {
        let store = OrganismStore()
        store.apply(CoreEvent(runID: "first", kind: .feedbackTick(iteration: 1, verdict: "partial", status: "active")), openSession: nil)
        store.onCommand = { [weak store] _ in
            XCTAssertEqual(store?.continuity.status, "active")
            store?.apply(CoreEvent(runID: "second", kind: .feedbackTick(iteration: 1, verdict: "partial", status: "active")), openSession: nil)
        }
        await store.pause()
        XCTAssertEqual(store.continuity.runID, "second")
        XCTAssertEqual(store.continuity.status, "active")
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
