import XCTest
@testable import HeronPhone
#if os(iOS)
import SwiftUI
import UIKit
#endif

final class PhoneFeatureTourTests: XCTestCase {
    typealias Goal = PhoneFeatureTour.Goal

    func testAUserCanStartWithAnyGoalAndReturnToThePreviousTopic() {
        let tour = PhoneFeatureTour(name: "Pip", connection: .unpaired)
        var goal: Goal? = .pairing
        var visited = Set<Goal>()
        while let current = goal, visited.insert(current).inserted {
            let step = tour.step(current)
            XCTAssertFalse(step.benefit.isEmpty)
            XCTAssertFalse(step.data.isEmpty)
            XCTAssertFalse(step.choice.isEmpty)
            XCTAssertTrue(step.destinations.isEmpty, step.title)
            if let next = current.next { XCTAssertEqual(next.previous, current) }
            goal = current.next
        }
        XCTAssertNil(goal)
        XCTAssertNil(Goal.pairing.previous)
        XCTAssertEqual(visited, Set(Goal.allCases))
        XCTAssertTrue(tour.step(.voice).choice.contains("Pip"))
        XCTAssertTrue(tour.step(.chat).benefit.contains("Pip"))
    }

    func testAConnectedPhoneOpensExistingControlsAndKeepsMacAccessOnMac() {
        let tour = PhoneFeatureTour(name: "Kite", connection: .connected)
        XCTAssertEqual(tour.step(.chat).destinations, [.conversations])
        XCTAssertEqual(tour.step(.cost).destinations, [.models, .usage])
        XCTAssertTrue(tour.step(.cost).data.contains("own provider account"))
        XCTAssertTrue(tour.step(.cost).data.contains("no AI credits"))
        XCTAssertEqual(tour.step(.voice).destinations, [.voice])
        XCTAssertEqual(tour.step(.practice).destinations, [.practice])
        XCTAssertEqual(tour.step(.phoneData).destinations, [.reach])
        XCTAssertEqual(tour.step(.approvals).destinations, [.rules])
        XCTAssertEqual(tour.step(.memory).destinations, [.general, .memory])
        XCTAssertEqual(tour.step(.appearance).destinations, [.persona, .look])
        XCTAssertEqual(tour.step(.review).destinations, [.debugger])
        XCTAssertEqual(tour.step(.sessions).destinations, [.sessions])
        for goal in [Goal.teaching, .accounts, .apps, .search, .suggestions] {
            XCTAssertEqual(tour.step(goal).status, "Check on Mac")
            XCTAssertTrue(tour.step(goal).destinations.isEmpty)
        }
        XCTAssertTrue(tour.step(.search).data.contains("read-only"))
        XCTAssertTrue(tour.step(.search).data.contains("no extra access"))
        XCTAssertTrue(tour.step(.search).choice.contains("Connections"))
        XCTAssertTrue(tour.step(.teaching).choice.contains("Show Kite"))
        XCTAssertTrue(tour.step(.apps).choice.contains("Browse apps"))
        XCTAssertTrue(tour.step(.sessions).choice.contains("Import past AI sessions"))
    }

    func testUnknownSettingsAreDistinctFromOffAndReadOnlyStaysVisible() {
        var tour = PhoneFeatureTour(name: "Pip", connection: .connected)
        XCTAssertEqual(tour.step(.memory).status, "Check on Mac")
        XCTAssertEqual(tour.step(.quiet).status, "Check on Mac")
        XCTAssertEqual(tour.step(.chat).status, "Check on Mac")
        XCTAssertEqual(tour.step(.phoneData).status, "All phone data switches off")
        XCTAssertTrue(tour.step(.schedules).destinations.isEmpty)

        tour.autoMemory = false
        tour.aiAllowed = false
        tour.quietHours = QuietHours(from: nil, to: nil)
        tour.phoneSwitches = [.calendar]
        XCTAssertEqual(tour.step(.memory).status, "Off at last check")
        XCTAssertEqual(tour.step(.chat).status, "AI permission needed")
        XCTAssertEqual(tour.step(.quiet).status, "Off at last check")
        XCTAssertEqual(tour.step(.phoneData).status, "Switched on here · Calendar")

        tour.autoMemory = true
        tour.aiAllowed = true
        tour.quietHours = QuietHours(from: "22:00", to: "06:00")
        tour.quietHours?.readOnly = true
        tour.jobsReadOnly = true
        tour.jobsPaused = false
        XCTAssertEqual(tour.step(.memory).status, "On at last check")
        XCTAssertEqual(tour.step(.chat).status, "AI sharing allowed")
        XCTAssertEqual(tour.step(.quiet).status, "On at last check · View only")
        XCTAssertEqual(tour.step(.quiet).destinations, [.quiet])
        XCTAssertTrue(tour.step(.quiet).choice.contains("with permission"))
        XCTAssertTrue(tour.step(.phoneData).benefit.contains("confirm"))
        XCTAssertTrue(tour.step(.phoneData).data.contains("force quit"))
        XCTAssertEqual(tour.step(.schedules).status, "View only")
        XCTAssertEqual(tour.step(.schedules).destinations, [.jobs])
        XCTAssertTrue(tour.step(.schedules).choice.contains("on your Mac"))
    }

    func testOfflineAndRevokedConnectionsDoNotOfferLiveActions() {
        for connection in [PhoneFeatureTour.Connection.connecting, .away, .revoked] {
            let tour = PhoneFeatureTour(name: "Pip", connection: connection)
            let links = Goal.allCases.flatMap { tour.step($0).destinations }
            XCTAssertEqual(links, connection == .revoked ? [] : [.reach])
        }
        let demo = PhoneFeatureTour(name: "Pip", connection: .demo)
        XCTAssertTrue(demo.step(.practice).destinations.isEmpty)
        XCTAssertTrue(demo.step(.practice).status.contains("Pair a Mac"))
    }

    @MainActor
    func testReplayingUsesTheCurrentNameWithoutChangingConsentOrAskingForData() throws {
        let suite = "tour-\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let reach = PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: settings)
        let model = PhoneModel(vault: MemoryVault(), settings: settings, reach: reach)
        XCTAssertEqual(PhoneFeatureTour.current(model).connection, .unpaired)
        model.choose(PhoneModel.demoID)
        for name in ["Pip", "Kite"] {
            model.rememberMainBot(name)
            let before = settings.persistentDomain(forName: suite) as NSDictionary?
            let tour = PhoneFeatureTour.current(model)
            XCTAssertEqual(tour.name, name)
            XCTAssertEqual(tour.connection, .demo)
            XCTAssertTrue(tour.step(.chat).benefit.contains(name))
            for goal in Goal.allCases { _ = tour.step(goal) }
            XCTAssertEqual(before, settings.persistentDomain(forName: suite) as NSDictionary?)
            XCTAssertEqual(model.chosen, PhoneModel.demoID)
            XCTAssertFalse(model.asksAI)
            XCTAssertNil(reach.question)
            XCTAssertNil(model.computerSettings)
        }
    }

    #if os(iOS)
    @MainActor
    func testUnpairedTourShowsTheIndexAndDetailsBeforeChoosingAComputer() async throws {
        let suite = "phone-tour-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reach = PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: defaults)
        let model = PhoneModel(vault: MemoryVault(), settings: defaults, reach: reach)
        let before = defaults.persistentDomain(forName: suite) as NSDictionary?
        let pages: [Goal?] = [nil, .pairing, .search]
        var rendered = Set<Data>()
        for page in pages {
            let content = NavigationStack {
                PhoneFeatureTourView(model: model, start: page) { _ in
                    Text("Unexpected action").onAppear { XCTFail("Unpaired tour offered a control") }
                }
            }
            let host = UIHostingController(rootView: content)
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let size = CGRect(x: 0, y: 0, width: 390, height: 844)
            let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: size)
            window.frame = size
            window.isUserInteractionEnabled = false
            window.rootViewController = host
            window.overrideUserInterfaceStyle = page == .search ? .dark : .light
            window.isHidden = false
            defer {
                window.isHidden = true
                window.rootViewController = nil
                window.windowScene = nil
            }
            window.layoutIfNeeded()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            window.layoutIfNeeded()
            host.view.layoutIfNeeded()
            let bounds = host.view.bounds
            XCTAssertGreaterThanOrEqual(bounds.width, 320)
            XCTAssertGreaterThanOrEqual(bounds.height, 568)
            let image = UIGraphicsImageRenderer(bounds: bounds).image { context in
                if window.windowScene != nil {
                    XCTAssertTrue(host.view.drawHierarchy(in: bounds, afterScreenUpdates: true))
                } else {
                    host.view.layer.render(in: context.cgContext)
                }
            }
            let pixels = try XCTUnwrap(image.pngData())
            XCTAssertTrue(rendered.insert(pixels).inserted)
            let attachment = XCTAttachment(data: pixels, uniformTypeIdentifier: "public.png")
            attachment.name = "FeatureTour-" + (page.map { String(describing: $0) } ?? "topics")
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertNil(model.chosen)
        XCTAssertNil(reach.question)
        XCTAssertFalse(model.asksAI)
        XCTAssertEqual(before, defaults.persistentDomain(forName: suite) as NSDictionary?)
    }

    @MainActor
    func testLongTopicsWrapAtAccessibilitySizesOnANarrowPhone() {
        let tour = PhoneFeatureTour(name: "River", connection: .connected)
        for goal in Goal.allCases {
            let card = PhoneTourCard(step: tour.step(goal), number: goal.id + 1, count: Goal.allCases.count)
            let normal = UIHostingController(rootView: card.dynamicTypeSize(.large))
            let large = UIHostingController(rootView: card.dynamicTypeSize(.accessibility3))
            let proposal = CGSize(width: 252, height: 10_000)
            let fit = large.sizeThatFits(in: proposal)
            XCTAssertLessThanOrEqual(fit.width, proposal.width + 1)
            XCTAssertGreaterThan(fit.height, normal.sizeThatFits(in: proposal).height)
        }
    }
    #endif
}
