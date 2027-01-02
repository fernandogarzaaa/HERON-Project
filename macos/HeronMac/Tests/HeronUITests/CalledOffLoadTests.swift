import HeronCore
@testable import HeronUI
import XCTest

/// Every request ends the way one does when its page closes before the answer comes.
private final class CalledOffReplies: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.cancelled)) }
}

/// A new owner saw "The operation couldn't be completed. (Swift.CancellationError error 1.)" on the Agents page.
@MainActor
final class CalledOffLoadTests: XCTestCase {
    private func makeClient() -> CoreClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CalledOffReplies.self]
        let session = URLSession(configuration: config)
        addTeardownBlock { session.invalidateAndCancel() }
        return CoreClient(endpoint: .init(port: 9, token: "fixture", backgroundOwner: true, version: "test"), session: session)
    }

    func testTheRequestReallyEndsAsCalledOff() async {
        do {
            _ = try await makeClient().modelAccounts()
            XCTFail("the request should not have been answered")
        } catch { XCTAssertTrue(calledOff(error), "\(error)") }
    }

    func testALoadThatIsCalledOffShowsNoError() async {
        let model = AppModel(client: makeClient())
        await model.teams.load()
        XCTAssertNil(model.teams.loadError)
        let pages: [(String, Any, () async -> Void)] = [
            ("teams", model.teams, model.teams.load), ("agents", model.agents, model.agents.load),
            ("today", model.today, model.today.load), ("memory", model.memory, model.memory.load),
            ("tasks", model.tasks, model.tasks.load), ("schedules", model.schedules, model.schedules.load),
            ("activity", model.activity, model.activity.load), ("changes", model.changes, model.changes.load),
            ("approvals", model.approvals, model.approvals.load), ("offers", model.offers, model.offers.load),
            ("watch", model.watch, model.watch.load), ("opinions", model.opinions, model.opinions.load),
            ("passwords", model.passwords, model.passwords.load), ("calls", model.calls, model.calls.load),
            ("artifacts", model.artifacts, model.artifacts.load), ("follow-ups", model.followUps, model.followUps.load),
            ("bills", model.bills, model.bills.load), ("office", model.office, model.office.load),
            ("sessions", model.inherit, model.inherit.load), ("show", model.show, model.show.load),
            ("jobs", model.jobs, model.jobs.load), ("copies", model.copies, model.copies.load),
            ("backup", model.moveBackup, model.moveBackup.load), ("crash reports", model.crashReports, model.crashReports.load),
            ("phones", model.phones, model.phones.load), ("telegram", model.telegram, model.telegram.load),
            ("heads-ups", model.headsUps, model.headsUps.load), ("incoming", model.incoming, model.incoming.load),
            ("ask rules", model.askRules, model.askRules.load), ("recipes", model.recipes, model.recipes.load),
            ("plugins", model.plugins, model.plugins.load), ("runs", model.runs, model.runs.load),
            ("evolution", model.evolution, model.evolution.load), ("persona", model.persona, model.persona.load),
        ]
        for (name, store, load) in pages {
            await load()
            XCTAssertEqual(troubles(in: store), [], name)
        }
    }

    func testALoadThatReallyFailsStillSaysWhy() {
        XCTAssertEqual(LoadState.after(CancellationError()), .idle)
        XCTAssertEqual(LoadState.after(CoreError.failed("The disk is full.")), .failed("The disk is full."))
    }

    /// What the store would show of the cancellation: a text that names it, or a failed page.
    private func troubles(in store: Any) -> [String] {
        Mirror(reflecting: store).children.compactMap { child in
            guard let label = child.label else { return nil }
            if case .failed(let why)? = child.value as? LoadState { return "\(label): \(why)" }
            let texts = [child.value as? String].compactMap { $0 } + ((child.value as? [String: String]).map { Array($0.values) } ?? [])
            return texts.first { $0.contains("CancellationError") }.map { "\(label): \($0)" }
        }
    }
}

final class CornerPairTests: XCTestCase {
    func testTheSecondGoesBelowWhenItWouldCoverTheFirst() {
        XCTAssertTrue(CornerPair.isBeside(480, 150, spacing: 8, in: 660))
        XCTAssertFalse(CornerPair.isBeside(600, 190, spacing: 8, in: 660))
    }
}
