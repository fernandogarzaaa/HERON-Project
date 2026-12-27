#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import Combine
import Foundation
import HeronVisit
import Metal
import RealityKit
import XCTest

struct VisitSamples {
    private let ms: [Double]

    init?(_ milliseconds: [Double]) {
        guard !milliseconds.isEmpty, milliseconds.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        ms = milliseconds.sorted()
    }

    var median: Double { (ms[(ms.count - 1) / 2] + ms[ms.count / 2]) / 2 }
    var p95: Double { ms[(95 * ms.count + 99) / 100 - 1] }
    var perSecond: Double { 1_000 * Double(ms.count) / ms.reduce(0, +) }
    var overBudget: Int { ms.filter { $0 > 1_000.0 / 60 }.count }
    var overTwoBudgets: Int { ms.filter { $0 > 2_000.0 / 60 }.count }

    var summary: String {
        String(format: "n=%ld median_ms=%.4f p95_ms=%.4f min_ms=%.4f max_ms=%.4f",
               ms.count, median, p95, ms[0], ms[ms.count - 1])
    }
}

@MainActor
enum VisitMeasurement {
    static let sculptedFigureMarker = "toeL0"
    static let place = VisitPlace(kind: .office, id: "lakeside")

    static func requireOptIn() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["HERON_MEASURE_VISIT"] == "1", "Optional visit measurements")
        try XCTSkipUnless(env["HERON_TEST_ISOLATION"] == "1", "Visit measurements require isolation")
    }

    static func nowMS() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }

    static func report(_ phase: String, _ fields: String) {
        #if targetEnvironment(simulator)
        let host = "ios-simulator"
        #elseif os(iOS)
        let host = "ios-device"
        #else
        let host = "macos"
        #endif
        print("VISIT_MEASURE host=\(host) phase=\(phase) \(fields)")
    }

    struct Content: Equatable, CustomStringConvertible {
        private(set) var entities = 0
        private(set) var models = 0
        private(set) var slots = 0

        @MainActor
        init(_ node: Entity) {
            entities = 1
            if let model = node.components[ModelComponent.self] {
                models = 1
                slots = model.materials.count
            }
            for child in node.children {
                let next = Content(child)
                entities += next.entities
                models += next.models
                slots += next.slots
            }
        }

        var description: String { "entities=\(entities) models=\(models) material_slots=\(slots)" }
    }

    static func figure(in root: Entity) throws -> Entity {
        let figure = try XCTUnwrap(root.findEntity(named: "heron"))
        _ = try XCTUnwrap(figure.findEntity(named: sculptedFigureMarker), "The bundled figure did not load")
        _ = try XCTUnwrap(root.findEntity(named: "office:lakeside"), "The planned office did not load")
        return figure
    }

    static func canvas(_ view: ARView, buildMS: Double, screenHz: Int?, dress: (StageWardrobe) -> Void) async throws {
        let root = try XCTUnwrap(view.scene.anchors.first)
        let figure = try Self.figure(in: root)
        let counts = Content(root)
        let character = Content(figure)
        XCTAssertGreaterThan(view.bounds.width, 0)
        XCTAssertGreaterThan(view.bounds.height, 0)
        XCTAssertGreaterThan(character.models, 0)
        XCTAssertGreaterThan(character.slots, 0)
        XCTAssertGreaterThan(counts.models, character.models)
        let maximum = screenHz.map { String($0) } ?? "unknown"
        report("canvas", "init_ms=\(buildMS) width_pt=\(view.bounds.width) height_pt=\(view.bounds.height) "
               + "screen_max_hz=\(maximum) shaders_compiled=\(VisitShaders.compiled) \(counts)")
        report("canvas_figure", "\(character)")
        await updates(view, figure: figure)
        if let device = MTLCreateSystemDefaultDevice() {
            report("allocations", "metal_bytes=\(device.currentAllocatedSize)")
        }

        var crowned = StageWardrobe()
        crowned.look.hat = "crown"
        var putOn = [Double](), takeOff = [Double]()
        for _ in 0..<6 {
            for wear in [true, false] {
                let wardrobe = wear ? crowned : StageWardrobe()
                let elapsed = autoreleasepool {
                    let start = nowMS()
                    dress(wardrobe)
                    return nowMS() - start
                }
                let next = try Self.figure(in: XCTUnwrap(view.scene.anchors.first))
                let hat = next.findEntity(named: "hat:crown")
                if wear {
                    let crown = try XCTUnwrap(hat)
                    XCTAssertGreaterThan(Content(crown).models, 0)
                    putOn.append(elapsed)
                } else {
                    XCTAssertNil(hat)
                    takeOff.append(elapsed)
                }
                await Task.yield()
            }
        }
        try reportCosts("put_on_crown", putOn)
        try reportCosts("take_off_crown", takeOff)

        let anchor = try XCTUnwrap(view.scene.anchors.first)
        let room = try XCTUnwrap(anchor.findEntity(named: "office:lakeside"))
        let shell = try XCTUnwrap(room.findEntity(named: "shell"))
        XCTAssertFalse(shell.children.isEmpty)
        for panel in shell.children {
            let model = try XCTUnwrap(panel.components[ModelComponent.self])
            let material = try XCTUnwrap(model.materials.first as? PhysicallyBasedMaterial)
            let maps = [material.baseColor.texture, material.normal.texture, material.roughness.texture]
            for map in maps {
                let texture = try XCTUnwrap(map?.resource)
                XCTAssertGreaterThan(texture.width, 0)
                XCTAssertGreaterThan(texture.height, 0)
            }
        }
    }

    static func animateCopy(in view: ARView) throws {
        let root = try XCTUnwrap(view.scene.anchors.first)
        let copy = try figure(in: root).clone(recursive: true)
        XCTAssertNil(copy.scene)
        let acting = VisitActing()
        acting.bind(copy)
        let dt: Float = 1.0 / 60
        for _ in 0..<30 { acting.tick(dt: dt) }

        let before = copy.scale.y
        let ticks = 24
        var costs = [Double]()
        for _ in 0..<30 {
            let start = nowMS()
            for _ in 0..<ticks { acting.tick(dt: dt) }
            costs.append((nowMS() - start) / Double(ticks))
        }
        XCTAssertNotEqual(copy.scale.y, before)
        let elapsed = try XCTUnwrap(VisitSamples(costs))
        report("acting", "ticks_per_sample=\(ticks) \(elapsed.summary)")
    }

    static func reportCosts(_ phase: String, _ costs: [Double]) throws {
        let first = try XCTUnwrap(costs.first)
        let warm = try XCTUnwrap(VisitSamples(Array(costs.dropFirst())))
        report(phase, "first_ms=\(first) warm_\(warm.summary)")
    }

    // Observe real scene callbacks and the companion's breathing. Neither clock measures GPU presentation.
    private static func updates(_ view: ARView, figure: Entity) async {
        struct Update {
            let timeMS: Double
            let deltaMS: Double
            let scaleY: Float
        }
        let warmup = 30, intervals = 180, target = warmup + 1 + intervals
        let done = XCTestExpectation(description: "Visit scene updates")
        var samples = [Update]()
        samples.reserveCapacity(target)
        let start = nowMS()
        let token = view.scene.subscribe(to: SceneEvents.Update.self) { event in
            guard samples.count < target else { return }
            samples.append(Update(timeMS: nowMS(), deltaMS: event.deltaTime * 1_000, scaleY: figure.scale.y))
            if samples.count == target { done.fulfill() }
        }
        let result = await XCTWaiter.fulfillment(of: [done], timeout: 45)
        token.cancel()
        guard result == .completed, samples.count == target else {
            XCTFail("Received \(samples.count)/\(target) SceneEvents.Update callbacks. No pacing result.")
            return
        }

        let active = samples.dropFirst(warmup)
        guard Set(active.map(\.scaleY)).count > 1 else {
            XCTFail("The scene updated but the companion did not breathe")
            return
        }
        let gaps = zip(active, active.dropFirst()).map { $1.timeMS - $0.timeMS }
        guard let wall = VisitSamples(gaps), let scene = VisitSamples(active.dropFirst().map(\.deltaMS)) else {
            XCTFail("Invalid scene update intervals")
            return
        }
        report("updates", "callbacks=\(samples.count) warmup=\(warmup) subscribe_to_first_ms=\(samples[0].timeMS - start)")
        for (source, values) in [("callback_wall", wall), ("scene_delta", scene)] {
            report(source, "\(values.summary) per_second=\(values.perSecond) over_60hz_budget=\(values.overBudget) over_2x_60hz_budget=\(values.overTwoBudgets)")
        }
    }
}
#endif
