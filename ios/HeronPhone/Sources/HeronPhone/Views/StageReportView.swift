#if os(iOS)
import QuartzCore
import SwiftUI
import UIKit

struct MeasuredStage<Content: View>: View {
    let scene: TimedStage?
    @ViewBuilder let content: (StageIntervals?) -> Content

    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var meter: StageIntervals?
    @State private var inView = false
    @State private var mounted = false

    private var visibility: StageIntervals.Visibility? {
        StageReport.shared.visibility(scene, active: phase == .active, visible: mounted && inView, reduceMotion: reduceMotion)
    }

    var body: some View {
        content(visibility?.animating == true ? meter : nil)
            .onGeometryChange(for: Bool.self) { geometry in
                let rect = CGRect(origin: .zero, size: geometry.size)
                return !rect.isEmpty && (geometry.bounds(of: .scrollView)?.intersects(rect) ?? true)
            } action: { inView = $0 }
            .onAppear { mounted = true }
            .onChange(of: visibility, initial: true) { _, next in measure(next) }
            .onDisappear {
                mounted = false
                measure(nil)
            }
    }

    private func measure(_ next: StageIntervals.Visibility?) {
        guard meter != nil || next != nil else { return }
        let now = CACurrentMediaTime()
        meter?.show(nil, at: now, in: .shared)
        meter = next.map { visibility in
            let interval = StageIntervals()
            interval.show(visibility, at: now, in: .shared)
            return interval
        }
    }
}

extension ReportBuild {
    @MainActor static var current: Self {
        let device = UIDevice.current
        let kind: String
        switch device.userInterfaceIdiom {
        case .phone: kind = "iPhone"
        case .pad: kind = "iPad"
        default: kind = "Device"
        }
        #if targetEnvironment(simulator)
        let label = "\(kind) Simulator"
        #else
        let label = kind
        #endif
        let info = Bundle.main.infoDictionary
        return Self(device: label, system: "\(device.systemName) \(device.systemVersion)",
                    version: info?["CFBundleShortVersionString"] as? String,
                    build: info?["CFBundleVersion"] as? String)
    }
}

struct SavedStageReport: Codable, Equatable {
    let app: ReportBuild
    let readings: [TimedStage: StageSummary]

    private static var url: URL {
        URL.cachesDirectory.appending(path: "animation-comparison.json")
    }

    static func load() throws -> Self? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func save() throws {
        try JSONEncoder().encode(self).write(to: Self.url, options: [.atomic, .completeFileProtection])
    }

    static func discard() throws { try FileManager.default.removeItem(at: url) }
}

struct StageReportView: View {
    private let app = ReportBuild.current
    @Bindable private var report = StageReport.shared
    @State private var saved: SavedStageReport?
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Text(app.title)
                Text("\(app.device) · \(app.system)")
                Toggle("Measure this launch", isOn: $report.isEnabled)
                    .accessibilityIdentifier("stage-report-enabled")
            } header: { Text("This launch") } footer: {
                Text("Measures visible time and frame intervals on this device. The report contains no audio or practice text. Turning this off clears unsaved totals. It starts off each launch.")
            }
            Section {
                ForEach(TimedStage.allCases, id: \.self) { stage in
                    StageReadingView(scene: stage, reading: report.readings[stage], saved: saved?.readings[stage])
                }
            } header: { Text("Gaps over 50 ms") } footer: {
                Text("Time stops when the stage leaves view. Reduce Motion keeps visible time and skips frame timing.")
                #if targetEnvironment(simulator)
                Text("Lake display timing is unavailable in Simulator. Other scenes use render callbacks, which may differ from what you see.")
                #else
                Text("A gap spans two consecutive frames. The lake uses display times. Other scenes use render callbacks, so a gap there may differ from what you saw.")
                #endif
            }
            Section {
                if report.isEnabled {
                    MemoryReadingView()
                } else {
                    Text("Turn on measurement to check for an iOS report.")
                }
            } header: { Text("Memory limit across the app") } footer: {
                Text("The daily iOS report can arrive late and include earlier use of this build. It counts foreground exits for high memory use across the app. It does not identify the scene.")
            }
            Section {
                if let saved {
                    Text(saved.app.title)
                    Text("\(saved.app.device) · \(saved.app.system)")
                    Button("Remove comparison", role: .destructive) {
                        do {
                            try SavedStageReport.discard()
                            self.saved = nil
                            error = nil
                        } catch { self.error = "Couldn’t remove the comparison." }
                    }
                } else if !report.readings.isEmpty && app.version != nil && app.build != nil {
                    Button("Save for comparison") {
                        let entry = SavedStageReport(app: app, readings: report.readings)
                        do {
                            try entry.save()
                            saved = entry
                            error = nil
                        } catch { self.error = "Couldn’t save this comparison." }
                    }
                } else if report.readings.isEmpty {
                    Text(report.isEnabled ? "Start a rehearsal or leave the home scene idle, then return here." : "Turn on measurement to collect a sample.")
                } else {
                    Text("Saving requires an app version and build number.")
                }
                if let error { Text(error).foregroundStyle(.red) }
                Button("Reset this launch") {
                    report.reset()
                }.disabled(report.readings.isEmpty)
            } header: { Text("Compare after an update") } footer: {
                Text("Only scene totals and version details are saved on this device. iOS may clear them to free space. Reset leaves saved totals and iOS reports alone.")
            }
        }
        .navigationTitle("Animation performance")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            do { saved = try SavedStageReport.load() }
            catch { self.error = "Couldn’t read the saved comparison." }
        }
    }
}

private struct MemoryReadingView: View {
    @StateObject private var memory = DeviceMemoryReports(app: .current)
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let report = memory.latest {
                LabeledContent("Foreground exits", value: "\(report.foregroundExits)")
                Text(report.start.formatted(date: .abbreviated, time: .shortened) + " to " +
                     report.end.formatted(date: .abbreviated, time: .shortened))
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                #if targetEnvironment(simulator)
                Text("Unavailable in Simulator.")
                #else
                Text("Unavailable. No daily iOS report for this version and build.")
                #endif
            }
        }
        .task(id: phase) {
            if phase == .active { await memory.observe() }
        }
    }
}

struct StageReadingView: View {
    let scene: TimedStage
    let reading: StageSummary?
    let saved: StageSummary?

    private func detail(_ reading: StageSummary?) -> String {
        guard let reading else { return "No sample yet." }
        let seconds = reading.visibleSeconds.formatted(.number.precision(.fractionLength(1)))
        guard reading.intervals > 0 else { return "\(seconds) s visible. Frame timing unavailable." }
        let peak = (reading.longest * 1000).formatted(.number.precision(.fractionLength(0)))
        return "\(seconds) s visible. \(reading.gapCount) intervals exceeded 50 ms. Longest gap \(peak) ms."
    }

    var spokenValue: String {
        var value = detail(reading)
        if let saved { value += " Saved comparison. \(detail(saved))" }
        return value + " " + scene.source + "."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(scene.title).font(.headline)
            Text(detail(reading)).monospacedDigit()
            if let saved {
                Text("Saved · \(detail(saved))").monospacedDigit().foregroundStyle(.secondary)
            }
            Text(scene.source).font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(scene.title)
        .accessibilityValue(spokenValue)
        .accessibilityIdentifier("stage-report-\(scene.rawValue)")
    }
}
#endif
