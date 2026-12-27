#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import Foundation
import HeronVisit
import RealityKit
import XCTest

final class VisitConstructionTests: XCTestCase {
    func testSummaryUsesMedianNearestRankAndStrictFrameBudgets() throws {
        let sample = try XCTUnwrap(VisitSamples((1...20).reversed().map { Double($0) }))
        XCTAssertEqual(sample.median, 10.5)
        XCTAssertEqual(sample.p95, 19)
        XCTAssertEqual(sample.overBudget, 4)
        let edges = try XCTUnwrap(VisitSamples([1_000.0 / 60, 2_000.0 / 60, 34]))
        XCTAssertEqual(edges.median, 2_000.0 / 60)
        XCTAssertEqual(edges.overBudget, 2)
        XCTAssertEqual(edges.overTwoBudgets, 1)
        let uneven = try XCTUnwrap(VisitSamples([10, 30, 20]))
        XCTAssertEqual(uneven.perSecond, 50, accuracy: 0.001)
        XCTAssertNil(VisitSamples([]))
        XCTAssertNil(VisitSamples([0]))
        XCTAssertNil(VisitSamples([.nan]))
    }

    // Run each measurement alone in a fresh process. The first call can still benefit from OS caches.
    @MainActor
    func testFigureConstruction() throws {
        try VisitMeasurement.requireOptIn()
        try build("figure", marker: VisitMeasurement.sculptedFigureMarker) { RealityFigure.make(StageWardrobe()) }
    }

    @MainActor
    func testRoomConstruction() throws {
        try VisitMeasurement.requireOptIn()
        try build("room", marker: "shell") {
            RealityOffice.room(style: VisitMeasurement.place.id, night: false)
        }
    }

    @MainActor
    private func build(_ phase: String, marker: String, make: () -> Entity) throws {
        var costs = [Double]()
        var initial: VisitMeasurement.Content?
        for _ in 0..<6 {
            try autoreleasepool {
                let start = VisitMeasurement.nowMS()
                let node = make()
                costs.append(VisitMeasurement.nowMS() - start)
                _ = try XCTUnwrap(node.findEntity(named: marker))
                let content = VisitMeasurement.Content(node)
                XCTAssertGreaterThan(content.models, 0)
                XCTAssertGreaterThan(content.slots, 0)
                if let initial { XCTAssertEqual(content, initial) } else { initial = content }
            }
        }
        try VisitMeasurement.reportCosts(phase, costs)
        VisitMeasurement.report("\(phase)_content", "\(try XCTUnwrap(initial))")
    }

    @MainActor
    func testActingTickCost() throws {
        try VisitMeasurement.requireOptIn()
        let figure = RealityFigure.make(StageWardrobe())
        _ = try XCTUnwrap(figure.findEntity(named: VisitMeasurement.sculptedFigureMarker))
        let acting = VisitActing()
        acting.bind(figure)
        let ticks = 120
        var means = [Double]()
        for _ in 0..<6 {
            let before = figure.scale.y
            let start = VisitMeasurement.nowMS()
            for _ in 0..<ticks { acting.tick(dt: 1.0 / 60) }
            let elapsed = VisitMeasurement.nowMS() - start
            XCTAssertNotEqual(figure.scale.y, before)
            means.append(elapsed / Double(ticks))
        }
        try VisitMeasurement.reportCosts("acting_tick_\(ticks)_per_batch", means)
    }
}
#endif
