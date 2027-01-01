#if os(macOS)
import AppKit
import Darwin
import HeronCore
import SwiftUI
import XCTest
@testable import HeronUI

struct MacUsage {
    private var counter = rusage_info_v6()
    private var clock = mach_timebase_info_data_t()
    private let stamp = mach_absolute_time()

    init() throws {
        let result = withUnsafeMutablePointer(to: &counter) { value in
            value.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        guard result == 0, mach_timebase_info(&clock) == KERN_SUCCESS else {
            throw XCTSkip("Process counters unavailable on this Mac")
        }
    }

    func report(_ label: String) throws {
        let end = try MacUsage()
        let later = end.counter
        let wall = Double(end.stamp - stamp)
        let seconds = wall * Double(clock.numer) / Double(clock.denom) / 1e9
        let cpu = Double(later.ri_user_time - counter.ri_user_time + later.ri_system_time - counter.ri_system_time)
        let energy = Double(later.ri_energy_nj) - Double(counter.ri_energy_nj)
        let power = later.ri_energy_nj == 0 ? "unavailable" : String(format: "%.4f", energy / seconds / 1e6)
        let time = String(format: "elapsed_s=%.4f cpu_percent=%.4f", seconds, 100 * cpu / wall)
        let memory = "start_bytes=\(counter.ri_phys_footprint) end_bytes=\(later.ri_phys_footprint) resident=\(later.ri_resident_size)"
        let io = "read_bytes=\(later.ri_diskio_bytesread - counter.ri_diskio_bytesread) write_bytes=\(later.ri_diskio_byteswritten - counter.ri_diskio_byteswritten)"
        let state = "low_power=\(ProcessInfo.processInfo.isLowPowerModeEnabled) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)"
        print("MAC_USAGE phase=\(label) \(time) mw=\(power) interrupts=\(later.ri_interrupt_wkups - counter.ri_interrupt_wkups) \(memory) \(io) \(state)")
    }
}

final class MacUsageTests: XCTestCase {
    @MainActor
    func testChatPaint() async throws {
        try VisitMeasurement.requireOptIn()
        let home = try XCTUnwrap(ProcessInfo.processInfo.environment["HERON_HOME"])
        let output = URL(fileURLWithPath: home, isDirectory: true)
        _ = NSApplication.shared
        let clock = VisitMeasurement.nowMS
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "fixture", backgroundOwner: true, version: "test"))
        try await client.acceptRiskNotice(version: 3)
        defer { TestDefaults.removeAll() }
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.selection = .chat
        let host = NSHostingView(rootView: ChatView(model: model))
        let bounds = NSRect(x: 0, y: 0, width: 960, height: 720)
        let panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.ignoresMouseEvents = true
        panel.contentView = host
        defer { panel.contentView = nil; panel.close() }
        host.frame = bounds
        func draw() throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: bounds))
            host.cacheDisplay(in: bounds, to: image)
            return image
        }
        _ = try draw()
        var arrivals: [Double] = []
        var frames: [Double] = []
        var reloads: [Double] = []
        let usage = try MacUsage()
        let chat = model.chat
        var stream = client.events(since: nil).makeAsyncIterator()
        for trial in 0...16 {
            chat.startNewConversation()
            _ = try draw()
            let start = clock()
            await chat.send("What is on today?")
            let session = try XCTUnwrap(chat.currentSessionID)
            let run = try XCTUnwrap(chat.currentRunID)
            var first = false
            var complete = false
            while let event = await stream.next() {
                chat.handle(event)
                guard event.runID == run else { continue }
                if case .text = event.kind, !first {
                    first = true
                    let arrived = clock() - start
                    let message = try XCTUnwrap(chat.messages.last)
                    XCTAssertEqual(message.role, .assistant)
                    XCTAssertTrue(message.shownText.contains("Northwind"))
                    XCTAssertFalse(message.finished)
                    let image = try draw()
                    let drawn = clock() - start
                    if trial == 0 {
                        let png = try XCTUnwrap(image.representation(using:.png, properties:[:]))
                        try png.write(to: output.appendingPathComponent("chat-first.png"), options:.withoutOverwriting)
                    } else {
                        arrivals.append(arrived)
                        frames.append(drawn)
                    }
                }
                if case .runEnd = event.kind { complete = true; break }
            }
            XCTAssertTrue(first && complete)
            XCTAssertTrue(try XCTUnwrap(chat.messages.last).finished)
            chat.startNewConversation()
            let began = clock()
            await chat.open(id: session)
            _ = try draw()
            let elapsed = clock() - began
            XCTAssertTrue(try XCTUnwrap(chat.messages.last).shownText.contains("Northwind"))
            if trial > 0 { reloads.append(elapsed) }
        }
        try usage.report("chat")
        VisitMeasurement.report("first_chat_text", try XCTUnwrap(VisitSamples(arrivals)).summary)
        VisitMeasurement.report("first_chat_draw", try XCTUnwrap(VisitSamples(frames)).summary)
        VisitMeasurement.report("reload_chat_draw", try XCTUnwrap(VisitSamples(reloads)).summary)
    }

    @MainActor
    func testHiddenAvatar() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["HERON_TEST_ISOLATION"] == "1" && env["HERON_MEASURE_AVATAR"] != nil,
                          "Optional hidden avatar measurement")
        let style = try XCTUnwrap(AvatarStyle(rawValue: env["HERON_MEASURE_AVATAR"] ?? ""))
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        defer {
            panel.contentView = nil
            panel.close()
        }
        panel.contentView = NSHostingView(rootView: AvatarView(style: style, state: .idle, name: "Milo", size: 64))
        panel.orderBack(nil)
        panel.displayIfNeeded()
        try await Task.sleep(for: .seconds(1))
        panel.orderOut(nil)
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(panel.isVisible)
        let usage = try MacUsage()
        try await Task.sleep(for: .seconds(12))
        try usage.report("hidden_\(style.rawValue)")
        XCTAssertFalse(panel.occlusionState.contains(.visible))
    }
}
#endif
