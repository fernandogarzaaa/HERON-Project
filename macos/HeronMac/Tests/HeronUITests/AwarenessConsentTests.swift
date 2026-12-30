import XCTest
import HeronCore
@testable import HeronUI

extension AwarenessSettingsTests {
    func testReflectionNeedsConsentAndReadsBackBothSwitches() async throws {
        let store = settings([status(), (200, "{}"), status(reflection: true, revision: "changed")])
        await store.refreshAwareness()
        let shown = try XCTUnwrap(store.awarenessStatus)
        let edit = try XCTUnwrap(store.awarenessEdit(.reflection, to: true, reviewing: shown))
        XCTAssertTrue(edit.requiresConsent)
        await store.saveAwareness(edit)
        XCTAssertEqual(requests, ["GET /api/awareness"])
        XCTAssertEqual(store.awarenessStatus?.evidence?.reflectionEnabled, false)
        await store.saveAwareness(edit, sharingConfirmed: true)
        XCTAssertEqual(requests, ["GET /api/awareness", "POST /api/awareness", "GET /api/awareness"])
        XCTAssertNil(store.awarenessIssue)
        XCTAssertEqual(store.awarenessStatus?.enabled, true)
        XCTAssertEqual(store.awarenessStatus?.evidence?.reflectionEnabled, true)
    }

    func testReflectionCanBeTurnedOffWhileAwarenessIsInactive() async throws {
        let store = settings([status(enabled: false, reflection: true), (200, "{}"), status(enabled: false, revision: "off")])
        await store.refreshAwareness()
        let shown = try XCTUnwrap(store.awarenessStatus)
        let edit = try XCTUnwrap(store.awarenessEdit(.reflection, to: false, reviewing: shown))
        XCTAssertFalse(edit.requiresConsent)
        await store.saveAwareness(edit)
        let updated = try XCTUnwrap(store.awarenessStatus)
        XCTAssertFalse(updated.enabled)
        XCTAssertEqual(updated.evidence?.reflectionEnabled, false)
        XCTAssertNil(store.awarenessEdit(.reflection, to: true, reviewing: updated))
        let resume = try XCTUnwrap(store.awarenessEdit(.awareness, to: true, reviewing: updated))
        XCTAssertFalse(resume.requiresConsent)
        XCTAssertNil(store.awarenessIssue)
        XCTAssertEqual(requests, ["GET /api/awareness", "POST /api/awareness", "GET /api/awareness"])
    }

    func testResumingWithConsentKeepsReflectionEnabled() async throws {
        let store = settings([status(enabled: false, reflection: true), (200, "{}"), status(reflection: true, revision: "on")])
        await store.refreshAwareness()
        let shown = try XCTUnwrap(store.awarenessStatus)
        let edit = try XCTUnwrap(store.awarenessEdit(.awareness, to: true, reviewing: shown))
        XCTAssertTrue(edit.requiresConsent)
        await store.saveAwareness(edit, sharingConfirmed: true)
        XCTAssertEqual(store.awarenessStatus?.enabled, true)
        XCTAssertEqual(store.awarenessStatus?.evidence?.reflectionEnabled, true)
        XCTAssertNil(store.awarenessIssue)
        XCTAssertEqual(requests, ["GET /api/awareness", "POST /api/awareness", "GET /api/awareness"])
    }

    func testMissingRevisionPreventsNewSharing() async throws {
        let store = settings([status(enabled: false, reflection: true, revision: ""), status(revision: "")])
        await store.refreshAwareness()
        let inactive = try XCTUnwrap(store.awarenessStatus)
        XCTAssertNil(store.awarenessEdit(.awareness, to: true, reviewing: inactive))
        await store.refreshAwareness()
        let active = try XCTUnwrap(store.awarenessStatus)
        XCTAssertNil(store.awarenessEdit(.reflection, to: true, reviewing: active))
        XCTAssertEqual(requests, ["GET /api/awareness", "GET /api/awareness"])
    }

    func testConsentCannotFollowAChangedRevisionOrStaleEvidence() async throws {
        for next in [status(revision: "elsewhere"), status(age: 7200)] {
            let store = settings([status(), next])
            await store.refreshAwareness()
            let shown = try XCTUnwrap(store.awarenessStatus)
            let edit = try XCTUnwrap(store.awarenessEdit(.reflection, to: true, reviewing: shown))
            await store.refreshAwareness()
            await store.saveAwareness(edit, sharingConfirmed: true)
            XCTAssertTrue(store.awarenessIsStale(at: Date()))
            XCTAssertEqual(requests, ["GET /api/awareness", "GET /api/awareness"])
        }
    }

    func testReflectionConflictRequiresAnotherReviewAndHidesServerDetails() async throws {
        let store = settings([status(), (409, #"{"error":"private.file"}"#), status(revision: "new")])
        await store.refreshAwareness()
        let shown = try XCTUnwrap(store.awarenessStatus)
        let edit = try XCTUnwrap(store.awarenessEdit(.reflection, to: true, reviewing: shown))
        await store.saveAwareness(edit, sharingConfirmed: true)
        let issue = try XCTUnwrap(store.awarenessIssue)
        XCTAssertFalse(issue.contains("private.file"))
        XCTAssertNil(store.awarenessEdit(.reflection, to: true, reviewing: shown))
        await store.refreshAwareness()
        XCTAssertNil(store.awarenessIssue)
        XCTAssertEqual(store.awarenessStatus?.evidence?.reflectionEnabled, false)
        XCTAssertEqual(requests, ["GET /api/awareness", "POST /api/awareness", "GET /api/awareness"])
    }

    func testReflectionDoesNotAcceptASuccessfulPostWithMismatchedReadback() async throws {
        for next in [status(), status(enabled: false, reflection: true), status(age: 7200, reflection: true),
                     status(reflection: true, revision: "")] {
            let store = settings([status(), (200, "{}"), next])
            await store.refreshAwareness()
            let shown = try XCTUnwrap(store.awarenessStatus)
            let edit = try XCTUnwrap(store.awarenessEdit(.reflection, to: true, reviewing: shown))
            await store.saveAwareness(edit, sharingConfirmed: true)
            XCTAssertNotNil(store.awarenessIssue)
            XCTAssertTrue(store.awarenessIsStale(at: Date()))
            XCTAssertEqual(requests, ["GET /api/awareness", "POST /api/awareness", "GET /api/awareness"])
        }
    }
}
