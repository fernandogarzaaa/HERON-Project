#if os(iOS) || os(macOS)
import Foundation
import Observation
import os
import QuartzCore

enum TimedStage: String, CaseIterable, Codable, Sendable {
    case practice, office, outdoors, lake

    var title: String {
        switch self {
        case .practice: "Practice Room"
        case .office: "Office at rest"
        case .outdoors: "Outdoors at rest"
        case .lake: "Lake at rest"
        }
    }

    var source: String {
        switch self {
        case .practice: "SceneKit render callbacks for studio partners"
        case .outdoors: "RealityKit postprocessing callbacks"
        case .office, .lake: "Metal presentation timestamps"
        }
    }
}

struct StageSummary: Codable, Equatable, Sendable {
    var visibleSeconds: TimeInterval = 0
    var intervals = 0
    var longGaps = 0
    var longest: TimeInterval = 0

    mutating func add(_ reading: Self) {
        visibleSeconds += reading.visibleSeconds
        intervals += reading.intervals
        longGaps += reading.longGaps
        longest = max(longest, reading.longest)
    }

    var gapCount: String {
        intervals == 0 ? "Unavailable" : "\(longGaps) of \(intervals)"
    }
}

@MainActor @Observable
final class StageReport {
    static let shared = StageReport()
    private(set) var readings: [TimedStage: StageSummary] = [:]
    private var session: UUID?

    var isEnabled: Bool {
        get { session != nil }
        set {
            guard newValue != isEnabled else { return }
            session = newValue ? UUID() : nil
            readings.removeAll()
        }
    }

    func visibility(_ scene: TimedStage?, active: Bool, visible: Bool, reduceMotion: Bool) -> StageIntervals.Visibility? {
        guard let session, let scene, active, visible else { return nil }
        return .init(session: session, scene: scene, animating: !reduceMotion)
    }

    fileprivate func add(_ reading: StageSummary, for visibility: StageIntervals.Visibility) {
        guard session == visibility.session else { return }
        readings[visibility.scene, default: StageSummary()].add(reading)
    }

    func reset() {
        if isEnabled { session = UUID() }
        readings.removeAll()
    }
}

final class StageIntervals: Sendable {
    struct Visibility: Equatable, Sendable {
        let session: UUID
        let scene: TimedStage
        let animating: Bool
    }

    private struct Window: Sendable {
        let visibility: Visibility
        let start: TimeInterval
        var previous: TimeInterval?
        var reading = StageSummary()
    }

    private let current = OSAllocatedUnfairLock<Window?>(initialState: nil)

    @MainActor
    func show(_ visibility: Visibility?, at time: TimeInterval = CACurrentMediaTime(), in report: StageReport) {
        guard time.isFinite, time >= 0 else { return }
        let closed: Window? = current.withLock { window in
            guard window?.visibility != visibility else { return nil }
            let previous = window
            window = visibility.map { Window(visibility: $0, start: time) }
            return previous
        }
        guard var closed, time > closed.start else { return }
        closed.reading.visibleSeconds = time - closed.start
        report.add(closed.reading, for: closed.visibility)
    }

    func frame(at time: TimeInterval = CACurrentMediaTime()) {
        guard time.isFinite else { return }
        current.withLock { window in
            guard let windowState = window, windowState.visibility.animating, time >= windowState.start else { return }
            if let previous = windowState.previous {
                let gap = time - previous
                guard gap > 0 else { return }
                window?.reading.intervals += 1
                if gap > 0.05 { window?.reading.longGaps += 1 }
                window?.reading.longest = max(windowState.reading.longest, gap)
            }
            window?.previous = time
        }
    }
}

struct ReportBuild: Codable, Equatable, Sendable {
    let device: String
    let system: String
    let version: String?
    let build: String?

    var title: String {
        guard let version, let build else { return "App version unavailable" }
        return "Version \(version) · Build \(build)"
    }
}

struct MemoryExitReport: Equatable, Sendable {
    let start: Date
    let end: Date
    let foregroundExits: Int

    init?(app: ReportBuild, version: String, build: String?, mixed: Bool,
          start: Date, end: Date, foregroundExits: Int?) {
        guard !mixed, !version.isEmpty, version == app.version,
              let build, !build.isEmpty, build == app.build,
              start < end, let foregroundExits, foregroundExits >= 0 else { return nil }
        self.start = start
        self.end = end
        self.foregroundExits = foregroundExits
    }
}
#endif
