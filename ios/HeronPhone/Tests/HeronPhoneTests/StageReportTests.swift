#if os(iOS) || os(macOS)
import Foundation
import XCTest
#if os(iOS)
import HeronVisit
import Metal
import SwiftUI
import UIKit
#endif
@testable import HeronPhone

final class StageReportTests: XCTestCase {
    @MainActor
    func testTimingRequiresConsentAndDiscardedWindowsCannotReappear() throws {
        let report = StageReport()
        let clock = StageIntervals()
        func scene() -> StageIntervals.Visibility? {
            report.visibility(.lake, active: true, visible: true, reduceMotion: false)
        }
        XCTAssertFalse(report.isEnabled)
        XCTAssertNil(scene())
        report.isEnabled = true
        let first = try XCTUnwrap(scene())
        clock.show(first, at: 1, in: report)
        clock.frame(at: 2)
        clock.show(nil, at: 3, in: report)
        report.isEnabled = true
        XCTAssertEqual(report.readings[.lake]?.visibleSeconds, 2)
        clock.show(first, at: 4, in: report)
        clock.frame(at: 5)
        report.isEnabled = false
        XCTAssertNil(scene())
        XCTAssertTrue(report.readings.isEmpty)
        report.isEnabled = true
        clock.show(scene(), at: 10, in: report)
        XCTAssertTrue(report.readings.isEmpty)
        clock.frame(at: 12)
        report.reset()
        clock.show(scene(), at: 20, in: report)
        XCTAssertTrue(report.readings.isEmpty)
        clock.frame(at: 21)
        clock.show(nil, at: 22, in: report)
        XCTAssertEqual(report.readings[.lake], StageSummary(visibleSeconds: 2))
        XCTAssertFalse(StageReport().isEnabled)
    }

    @MainActor
    func testFixedRehearsalAndOfficeHaveIndependentClocks() throws {
        let report = StageReport()
        report.isEnabled = true
        let clock = StageIntervals()
        let practice = report.visibility(.practice, active: true, visible: true, reduceMotion: false)
        let office = report.visibility(.office, active: true, visible: true, reduceMotion: false)
        clock.show(practice, at: 0, in: report)
        clock.frame(at: 0.1)
        clock.frame(at: 0.12)
        clock.show(practice, at: 0.14, in: report)
        clock.frame(at: 0.19)
        clock.show(office, at: 3, in: report)
        clock.frame(at: 3.2)
        clock.frame(at: 3.22)
        clock.show(nil, at: 9, in: report)
        let active = try XCTUnwrap(report.readings[.practice])
        let idle = try XCTUnwrap(report.readings[.office])
        XCTAssertEqual(active.visibleSeconds, 3)
        XCTAssertEqual(active.gapCount, "1 of 2")
        XCTAssertEqual(active.longest, 0.07, accuracy: 0.00001)
        XCTAssertEqual(idle.visibleSeconds, 6)
        XCTAssertEqual(idle.gapCount, "0 of 1")
        XCTAssertEqual(idle.longest, 0.02, accuracy: 0.00001)
        XCTAssertNil(report.readings[.outdoors])
        report.reset()
        XCTAssertTrue(report.readings.isEmpty)
    }

    @MainActor
    func testHiddenTimeAndStaleCallbacksNeverBridgeVisibleWindows() throws {
        let report = StageReport()
        report.isEnabled = true
        let clock = StageIntervals()
        let playing = report.visibility(.practice, active: true, visible: true, reduceMotion: false)
        for hidden in [
            report.visibility(.practice, active: false, visible: true, reduceMotion: false),
            report.visibility(.practice, active: true, visible: false, reduceMotion: false),
            report.visibility(nil, active: true, visible: true, reduceMotion: false)
        ] {
            XCTAssertNil(hidden)
        }
        clock.frame(at: 1)
        clock.show(playing, at: 2, in: report)
        clock.frame(at: 2.5)
        clock.show(nil, at: 3, in: report)
        clock.frame(at: 4.7)
        clock.show(nil, at: 5, in: report)
        clock.show(playing, at: 8, in: report)
        clock.frame(at: 4.8)
        clock.frame(at: 8.1)
        clock.frame(at: 8.1)
        clock.frame(at: 8.05)
        clock.frame(at: .nan)
        clock.frame(at: .infinity)
        clock.frame(at: 8.13)
        clock.show(nil, at: 10, in: report)
        let reading = try XCTUnwrap(report.readings[.practice])
        XCTAssertEqual(reading.visibleSeconds, 3)
        XCTAssertEqual(reading.gapCount, "0 of 1")
        XCTAssertEqual(reading.longest, 0.03, accuracy: 0.00001)
    }

    @MainActor
    func testReduceMotionCountsVisibleTimeWithoutInventingFrames() throws {
        let report = StageReport()
        report.isEnabled = true
        let clock = StageIntervals()
        clock.show(report.visibility(.lake, active: true, visible: true, reduceMotion: true), at: 0, in: report)
        clock.frame(at: 1)
        clock.frame(at: 2)
        clock.show(report.visibility(.lake, active: true, visible: true, reduceMotion: false), at: 3, in: report)
        clock.frame(at: 4)
        clock.show(nil, at: 5, in: report)
        let lake = try XCTUnwrap(report.readings[.lake])
        XCTAssertEqual(lake.visibleSeconds, 5)
        XCTAssertEqual(lake.gapCount, "Unavailable")
    }

    @MainActor
    func testReleasingAClosedStageKeepsOnlyItsTotals() {
        let report = StageReport()
        report.isEnabled = true
        weak var probe: StageIntervals?
        do {
            let clock = StageIntervals()
            probe = clock
            clock.show(report.visibility(.outdoors, active: true, visible: true, reduceMotion: false), at: 0, in: report)
            clock.frame(at: 0)
            clock.frame(at: 0.05)
            clock.show(nil, at: 1, in: report)
        }
        XCTAssertNil(probe)
        XCTAssertEqual(report.readings[.outdoors]?.gapCount, "0 of 1")
    }

    func testOnlySingleBuildMemoryReportsDistinguishZeroFromMissingData() {
        let app = ReportBuild(device: "iPhone", system: "iOS 17", version: "2", build: "14")
        func load(version: String = "2", build: String? = "14", mixed: Bool = false,
                  count: Int? = 0, end: TimeInterval = 86_400) -> MemoryExitReport? {
            MemoryExitReport(app: app, version: version, build: build, mixed: mixed,
                             start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: end),
                             foregroundExits: count)
        }
        XCTAssertNil(load(version: "1"))
        XCTAssertNil(load(build: "13"))
        XCTAssertNil(load(build: nil))
        XCTAssertNil(load(mixed: true))
        XCTAssertNil(load(count: nil))
        XCTAssertNil(load(count: -1))
        XCTAssertNil(load(end: 0))
        XCTAssertEqual(load()?.foregroundExits, 0)
        XCTAssertEqual(load(count: 3)?.foregroundExits, 3)
    }

    #if os(iOS)
    @MainActor
    func testCancelledReportReaderIgnoresBufferedDelivery() async throws {
        let app = ReportBuild(device: "iPhone", system: "iOS 17", version: "3", build: "17")
        let reader = DeviceMemoryReports(app: app)
        let day = try XCTUnwrap(MemoryExitReport(app: app, version: "3", build: "17", mixed: false,
                                                start: Date(timeIntervalSince1970: 0),
                                                end: Date(timeIntervalSince1970: 86_400), foregroundExits: 1))
        let reports = AsyncStream<MemoryExitReport> { continuation in
            continuation.yield(day)
            continuation.finish()
        }
        let cancelled = Task { @MainActor in await reader.receive(reports) }
        cancelled.cancel()
        await cancelled.value
        XCTAssertNil(reader.latest)
        let active = AsyncStream<MemoryExitReport> { continuation in
            continuation.yield(day)
            continuation.finish()
        }
        await reader.receive(active)
        XCTAssertEqual(reader.latest, day)
    }

    @MainActor
    func testLateDailyReportsCannotReplaceNewerData() {
        let app = ReportBuild(device: "iPhone", system: "iOS 17", version: "3", build: "17")
        let reports = DeviceMemoryReports(app: app)
        let yesterday = Date(timeIntervalSince1970: 86_400)
        let today = Date(timeIntervalSince1970: 172_800)
        XCTAssertNil(reports.latest)
        reports.accept(MemoryExitReport(app: app, version: "3", build: "17", mixed: false,
                                        start: yesterday, end: today, foregroundExits: 0))
        reports.accept(MemoryExitReport(app: app, version: "3", build: "17", mixed: false,
                                        start: Date(timeIntervalSince1970: 0), end: yesterday, foregroundExits: 5))
        reports.accept(nil)
        XCTAssertEqual(reports.latest?.end, today)
        XCTAssertEqual(reports.latest?.foregroundExits, 0)
    }

    @MainActor
    func testAdvancingAnOffscreenSimulationNeverReportsRenderFrames() throws {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "RealityKit needs Metal")
        let report = StageReport()
        report.isEnabled = true
        let meter = StageIntervals()
        let stage = RealityVisitCanvas(visit: VisitPlace(kind: .office, id: "lakeside"),
                                       wardrobe: StageWardrobe(), night: false, still: false,
                                       typing: false, sheet: false, meter: meter, tapped: {})
        meter.show(report.visibility(.office, active: true, visible: true, reduceMotion: false), at: 0, in: report)
        for _ in 0..<10 { stage.tick(0.1) }
        meter.show(nil, at: 1, in: report)
        XCTAssertEqual(report.readings[.office]?.gapCount, "Unavailable")
    }

    @MainActor
    func testSavedComparisonContainsOnlyStageTotalsAndBuildDetails() throws {
        let app = ReportBuild(device: "iPad", system: "iPadOS 17", version: "3", build: "17")
        let saved = SavedStageReport(app: app, readings: [
            .practice: StageSummary(visibleSeconds: 35, intervals: 1499, longGaps: 7, longest: 0.09)
        ])
        let data = try JSONEncoder().encode(saved)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(root.keys), ["app", "readings"])
        let metadata = try XCTUnwrap(root["app"] as? [String: Any])
        XCTAssertEqual(Set(metadata.keys), ["device", "system", "version", "build"])
        XCTAssertEqual(try JSONDecoder().decode(SavedStageReport.self, from: data), saved)
    }

    @MainActor
    func testTheNarrowAccessibleRowSeparatesMissingAndSavedResults() {
        let entry = StageSummary(visibleSeconds: 55, intervals: 1099, longGaps: 3, longest: 0.08)
        let row = StageReadingView(scene: .practice, reading: nil, saved: entry)
        XCTAssertTrue(row.spokenValue.contains("No sample yet"))
        XCTAssertTrue(row.spokenValue.contains("Saved comparison"))
        XCTAssertTrue(row.spokenValue.contains("3 of 1099"))
        let still = StageReadingView(scene: .lake, reading: StageSummary(visibleSeconds: 2), saved: nil)
        XCTAssertTrue(still.spokenValue.contains("unavailable"))
        let host = UIHostingController(rootView: row.dynamicTypeSize(.accessibility2))
        let fit = host.sizeThatFits(in: CGSize(width: 280, height: 3000))
        XCTAssertLessThanOrEqual(fit.width, 281)
        XCTAssertGreaterThan(fit.height, 100)
    }
    #endif
}
#endif
