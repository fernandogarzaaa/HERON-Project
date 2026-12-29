#if os(iOS)
import Combine
import MetricKit
import UIKit

@MainActor
final class DeviceMemoryReports: ObservableObject {
    @Published private(set) var latest: MemoryExitReport?
    private let app: ReportBuild

    init(app: ReportBuild) {
        self.app = app
    }

    private static var supported: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    func observe() async {
        guard Self.supported, !Task.isCancelled, app.version != nil, app.build != nil else { return }
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            let manager = MetricManager()
            for await report in manager.metricReports {
                guard !Task.isCancelled else { return }
                guard let environment = report.environment,
                      environment.bundleIdentifier == Bundle.main.bundleIdentifier,
                      !report.intervalEntries.isEmpty else { continue }
                let day: MetricReport.IntervalEntry? = report.intervalEntries.fullDayEntry
                guard let day else { continue }
                for case let .foregroundTermination(metric) in day.values {
                    accept(MemoryExitReport(app: app, version: environment.latestApplicationVersion,
                                            build: environment.applicationBuildVersion,
                                            mixed: environment.includesMultipleApplicationVersions,
                                            start: report.timeRange.start, end: report.timeRange.end,
                                            foregroundExits: metric.memoryLimitTerminationCount))
                }
            }
            return
        }
        #endif
        let manager = MXMetricManager.shared
        let (reports, sink) = AsyncStream<MemoryExitReport>.makeStream()
        let subscriber = DailyMemorySubscriber(app: app, sink: sink)
        manager.add(subscriber)
        defer {
            manager.remove(subscriber)
            sink.finish()
        }
        subscriber.didReceive(manager.pastPayloads)
        await receive(reports)
    }

    func receive(_ reports: AsyncStream<MemoryExitReport>) async {
        for await report in reports {
            guard !Task.isCancelled else { return }
            accept(report)
        }
    }

    func accept(_ report: MemoryExitReport?) {
        guard let report, report.end > (latest?.end ?? .distantPast) else { return }
        latest = report
    }
}

private final class DailyMemorySubscriber: NSObject, MXMetricManagerSubscriber {
    private let app: ReportBuild
    private let sink: AsyncStream<MemoryExitReport>.Continuation

    init(app: ReportBuild, sink: AsyncStream<MemoryExitReport>.Continuation) {
        self.app = app
        self.sink = sink
    }

    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        let recent = payloads.compactMap { payload in
            let count = payload.applicationExitMetrics?.foregroundExitData.cumulativeMemoryResourceLimitExitCount
            return MemoryExitReport(app: app, version: payload.latestApplicationVersion,
                                    build: payload.metaData?.applicationBuildVersion,
                                    mixed: payload.includesMultipleApplicationVersions,
                                    start: payload.timeStampBegin, end: payload.timeStampEnd,
                                    foregroundExits: count.flatMap { Int(exactly: $0) })
        }.max { $0.end < $1.end }
        if let recent { sink.yield(recent) }
    }
}
#endif
