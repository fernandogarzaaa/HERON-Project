import XCTest
@testable import HeronPhone
#if os(iOS)
import SwiftUI
import UIKit
import Observation
#endif

@MainActor
final class PhoneTourReturnTests: XCTestCase {
    private let suite = "tour-return-\(UUID().uuidString)"

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    private func phone(_ link: TourComputer) async throws -> PhoneModel {
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        let computers = ["work", "home"].map {
            Computer(id: $0, name: $0, hosts: [], port: 7879, fingerprint: $0, key: "fixture")
        }
        let reach = PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: settings)
        let outbox = Outbox(folder: URL.cachesDirectory.appending(path: suite))
        let model = PhoneModel(vault: MemoryVault(computers), pushKeys: OfficeKeys(), signer: OpenSigner(),
                               settings: settings, outbox: outbox, reach: reach, connect: { computer in
            if computer.id == "work" { return link }
            return VisitTestLink()
        })
        model.resume()
        let awake = await model.wakes(within: 5)
        XCTAssertTrue(awake)
        return model
    }

    func testOlderJobsReplyCannotReopenRunConfirmationAfterTheTourShowsViewOnly() async throws {
        let link = TourComputer()
        let model = try await phone(link)
        defer { model.pause() }
        let job = try XCTUnwrap(model.jobs?.next.first)
        XCTAssertEqual(PhoneFeatureTour.current(model).step(.schedules).destinations, [.jobs])
        var confirmations = 0
        _ = await model.run(job) { confirmations += 1; return false }
        XCTAssertEqual(confirmations, 1)

        await link.restrictDuringNextRead {
            await model.loadJobs()
            let current = PhoneFeatureTour.current(model)
            XCTAssertEqual(current.step(.schedules).destinations, [.jobs])
            XCTAssertEqual(current.jobsReadOnly, true)
        }
        await model.loadJobs()
        let reopened = PhoneFeatureTour.current(model)
        XCTAssertEqual(reopened.step(.schedules).destinations, [.jobs])
        XCTAssertEqual(reopened.jobsReadOnly, true)
        let visible = try XCTUnwrap(model.jobs?.next.first)
        XCTAssertEqual(visible.id, job.id)
        _ = await model.run(visible) { confirmations += 1; return false }
        XCTAssertEqual(confirmations, 1, "A view-only job must not ask to run")
    }

    func testEarlierReadCannotUndoPausingAJob() async throws {
        let link = TourComputer()
        let model = try await phone(link)
        defer { model.pause() }
        let job = try XCTUnwrap(model.jobs?.next.first)
        await link.beforeNextReply {
            await model.turn(job, on: false)
            XCTAssertEqual(model.jobs?.off.first?.id, job.id)
        }
        await model.loadJobs()
        XCTAssertEqual(model.jobs?.off.first?.id, job.id)
    }

    func testDelayedPauseReplyCannotRestoreEditingAfterAViewOnlyRefresh() async throws {
        let link = TourComputer()
        let model = try await phone(link)
        defer { model.pause() }
        let job = try XCTUnwrap(model.jobs?.next.first)
        await link.restrictDuringNextRead {
            await model.loadJobs()
            XCTAssertEqual(model.jobs?.readOnly, true)
        }
        await model.turn(job, on: false)
        XCTAssertEqual(PhoneFeatureTour.current(model).jobsReadOnly, true)
        let paused = try XCTUnwrap(model.jobs?.off.first)
        await model.turn(paused, on: true)
        let changes = await link.changes
        XCTAssertEqual(changes, [false])
    }

    func testReselectingTheSameConnectionRetiresItsEarlierJobsReply() async throws {
        let link = TourComputer()
        let model = try await phone(link)
        defer { model.pause() }
        await link.beforeNextReply { model.choose("work") }
        await model.loadJobs()
        XCTAssertNil(model.jobs)
        await model.loadJobs()
        XCTAssertEqual(model.jobs?.next.first?.name, "Briefing")
    }

    func testCancelledJobsRefreshCannotReplaceViewOnlyWithAnOlderEditableReply() async throws {
        let link = TourComputer()
        let model = try await phone(link)
        defer { model.pause() }
        await link.setReadOnly(true)
        await model.loadJobs()
        XCTAssertEqual(model.jobs?.readOnly, true)
        await link.setReadOnly(false)
        await link.beforeNextReply { withUnsafeCurrentTask { $0?.cancel() } }
        await Task { await model.loadJobs() }.value
        XCTAssertEqual(model.jobs?.readOnly, true)
        await model.loadJobs()
        XCTAssertEqual(model.jobs?.readOnly, false)
    }

    func testRevocationRetiresPendingJobsAndPreventsAnotherAction() async throws {
        let link = TourComputer()
        let model = try await phone(link)
        defer { model.pause() }
        let job = try XCTUnwrap(model.jobs?.next.first)
        await link.beforeNextReply {
            await link.revoke()
            await model.refreshNotice()
        }
        await model.loadJobs()
        XCTAssertEqual(PhoneFeatureTour.current(model).connection, .revoked)
        XCTAssertNil(model.jobs)
        await model.loadJobs()
        XCTAssertNil(model.jobs)
        await model.turn(job, on: false)
        let changes = await link.changes
        XCTAssertTrue(changes.isEmpty)
        _ = await model.run(job) { XCTFail("A revoked connection must not ask to run"); return false }
    }

    func testRunConfirmationExpiresEvenWhenReselectingTheSameConnection() async throws {
        let link = TourComputer()
        let model = try await phone(link)
        defer { model.pause() }
        let job = try XCTUnwrap(model.jobs?.next.first)
        let previous = await model.run(job) {
            model.choose("work")
            await model.loadJobs()
            return true
        }
        XCTAssertFalse(previous)
        let staleRuns = await link.runs
        XCTAssertTrue(staleRuns.isEmpty)
        let current = try XCTUnwrap(model.jobs?.next.first)
        let accepted = await model.run(current) { true }
        XCTAssertTrue(accepted)
        let runs = await link.runs
        XCTAssertEqual(runs, [current.id])
    }

    #if os(iOS)
    func testRevocationWithdrawsTheOpenTourControlAndChangingMacPopsTheTour() async throws {
        let link = TourComputer()
        let model = try await phone(link)
        defer { model.pause() }
        let route = TourRoute()
        let host = UIHostingController(rootView: TourStack(model: model, route: route).dynamicTypeSize(.large))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let frame = CGRect(x: 0, y: 0, width: 430, height: 932)
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: frame)
        window.frame = frame
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
            window.windowScene = nil
        }
        window.layoutIfNeeded()
        try await waitFor { route.control == .jobs }
        XCTAssertEqual(PhoneFeatureTour.current(model).step(.phoneData).destinations, [.reach])

        await link.revoke()
        await model.refreshNotice()
        let revoked = PhoneFeatureTour.current(model)
        XCTAssertEqual(revoked.connection, .revoked)
        XCTAssertEqual(model.chosen, "work")
        XCTAssertTrue(revoked.step(.phoneData).destinations.isEmpty)
        try await waitFor { route.control == nil }
        XCTAssertEqual(route.path, ["tour"])

        model.choose("home")
        try await waitFor { route.path.isEmpty }
        XCTAssertEqual(model.chosen, "home")
        let connecting = PhoneFeatureTour.current(model)
        XCTAssertEqual(connecting.connection, .connecting)
        XCTAssertEqual(connecting.step(.phoneData).destinations, [.reach])
        XCTAssertTrue(connecting.step(.schedules).destinations.isEmpty)
        model.resume()
        let awake = await model.wakes(within: 5)
        XCTAssertTrue(awake)
        let home = PhoneFeatureTour.current(model)
        XCTAssertEqual(home.connection, .connected)
        XCTAssertEqual(home.step(.chat).destinations, [.conversations])
        XCTAssertTrue(home.step(.schedules).destinations.isEmpty)
        XCTAssertTrue(home.step(.accounts).destinations.isEmpty)
        XCTAssertTrue(home.step(.suggestions).destinations.isEmpty)
        XCTAssertTrue(route.path.isEmpty)
    }

    private func waitFor(file: StaticString = #filePath, line: UInt = #line, _ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(ready(), file: file, line: line)
    }
    #endif
}

#if os(iOS)
@MainActor
@Observable
private final class TourRoute {
    var path = ["tour"]
    var control: PhoneFeatureTour.Destination?
}

private struct TourStack: View {
    let model: PhoneModel
    @Bindable var route: TourRoute

    var body: some View {
        NavigationStack(path: $route.path) {
            Text("Settings").navigationDestination(for: String.self) { _ in
                PhoneFeatureTourView(model: model, start: .schedules) { destination in
                    Text(destination.rawValue)
                        .onAppear { route.control = destination }
                        .onDisappear { route.control = nil }
                }
            }
        }
    }
}
#endif

private actor TourComputer: HeronLink {
    private var revoked = false
    private var snapshot = Jobs(paused: false, readOnly: false, now: [], jobs: [
        .init(id: 1, name: "Briefing", kind: .repeats, when: "Daily", on: true, next: nil, last: nil,
              result: nil, mayResume: false, running: false)
    ])
    private var duringRead: (@MainActor @Sendable () async -> Void)?
    private(set) var changes: [Bool] = []
    private(set) var runs: [Int] = []

    func beforeNextReply(_ action: @escaping @MainActor @Sendable () async -> Void) {
        duringRead = action
    }

    func turn(job: Int, on: Bool) async throws -> Jobs {
        guard let index = snapshot.jobs.firstIndex(where: { $0.id == job }) else { throw LinkError.unreachable }
        changes.append(on)
        snapshot.jobs[index].on = on
        snapshot.jobs[index].mayResume = !on
        return try await jobs()
    }

    func run(job: Int) { runs.append(job) }

    func setReadOnly(_ value: Bool) { snapshot.readOnly = value }

    func restrictDuringNextRead(_ refresh: @escaping @MainActor @Sendable () async -> Void) {
        duringRead = {
            await self.setReadOnly(true)
            await refresh()
        }
    }

    func jobs() async throws -> Jobs {
        let reply = snapshot
        if let refresh = duringRead {
            duringRead = nil
            await refresh()
        }
        return reply
    }

    func revoke() { revoked = true }
    func hello() throws -> Hello {
        if revoked { throw LinkError.notPaired("Pair again") }
        return Hello(computer: "work", hosts: [], ready: true)
    }

    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) throws -> Transcript { throw LinkError.unreachable }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) throws { throw LinkError.unreachable }
    func send(_ message: Outgoing) throws -> String { throw LinkError.unreachable }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { _ in } }
}
