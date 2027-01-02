import AppKit
import Darwin
import HeronAvatar
import HeronCore
import HeronPlaces
import Metal
import SceneKit
import SwiftUI
import XCTest
@testable import HeronUI
@testable import HeronVisit

/// Measures how smoothly the Mac's moving scenes run. Nothing here passes or fails on speed: it prints `FRAMES` lines to
/// compare two versions by. Only with `HERON_FRAME_TIMES=1`, and in a release build for numbers worth anything:
/// `swift test -c release -Xswiftc -enable-testing --filter FrameTimesTests`.
/// `HERON_FRAME_WINDOW=1` also shows each scene in a window for a few seconds, which is the only way to see how evenly
/// pictures reach a real screen.
@MainActor
final class FrameTimesTests: XCTestCase {
    private func optIn(_ name: String = "HERON_FRAME_TIMES") throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env[name] == "1", "\(name) is not set")
        try XCTSkipUnless(env["HERON_TEST_ISOLATION"] == "1", "needs HERON_TEST_ISOLATION=1")
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "no graphics chip to draw with")
    }

    // MARK: Numbers

    private static func clock() -> Double { CACurrentMediaTime() * 1000 }

    private static func at(_ part: Double, of values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * part))]
    }

    private static func say(_ what: String, _ values: [Double]) {
        let middle = at(0.5, of: values), slow = at(0.95, of: values), worst = values.max() ?? 0
        print("FRAMES \(what) n=\(values.count) median=\(String(format: "%.2f", middle)) p95=\(String(format: "%.2f", slow)) max=\(String(format: "%.2f", worst))")
    }

    /// Processor time of this process so far, in milliseconds.
    private static func processor() -> Double {
        var use = rusage()
        getrusage(RUSAGE_SELF, &use)
        func ms(_ t: timeval) -> Double { Double(t.tv_sec) * 1000 + Double(t.tv_usec) / 1000 }
        return ms(use.ru_utime) + ms(use.ru_stime)
    }

    /// Runs the main thread for a while and gives the longest times it was too busy to answer.
    private static func stalls(seconds: Double, while opening: () -> Void) async -> [Double] {
        var gaps: [Double] = [], last = clock()
        opening()
        let end = clock() + seconds * 1000
        while clock() < end {
            try? await Task.sleep(nanoseconds: 1_000_000)
            let now = clock()
            gaps.append(now - last)
            last = now
        }
        return Array(gaps.sorted().suffix(4).reversed())
    }

    // MARK: The scenes

    private static let window = CGSize(width: 1600, height: 1000)

    private func office() async throws -> OfficeNow {
        let looks = ["heron", "robot", "person", "cat", "fox", "bear"], states = ["talking", "waiting", "working", "idle", "thinking", "idle"]
        let agents = zip(looks, states).enumerated().map { i, one in
            #"{"id":"a\#(i)","name":"Agent \#(i)","look":{"body":"\#(one.0)","color":"slate","outfit":"clay"},"saved":true,"state":"\#(one.1)","session_id":"t1","tool":null,"detail":null,"team":false,"outside":false}"#
        }
        let answer = Data(#"{"agents":[\#(agents.joined(separator: ","))],"board":null}"#.utf8)
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptOffice { request in request == .now ? answer : Data("{}".utf8) }
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.office.load()
        return model.office.now
    }

    private func call() -> some View {
        let hour = "day", colors = PlaceBook.shared.scenes[HeronPlace.lake]?.colors[hour] ?? []
        return AvatarFigure(look: AgentLook(), mood: .speaking, framing: .call, scenery: AvatarScenery(scene: HeronPlace.lake, hour: hour, colors: colors))
    }

    private func lake() -> some View { LakeView(scene: LakeScene(), hour: 13, waiting: false, day: LakeDay(season: "summer", weather: "clear")) }

    private static func scene(in view: NSView) -> SCNView? {
        if let found = view as? SCNView { return found }
        for child in view.subviews { if let found = scene(in: child) { return found } }
        return nil
    }

    // MARK: Away from the screen

    /// How long the main thread stands still while a page with a scene opens, the first time and the second.
    func test_opening() async throws {
        try optIn()
        _ = NSApplication.shared
        let now = try await office()
        let pages: [(String, () -> NSView)] = [
            ("lake", { NSHostingView(rootView: self.lake()) }),
            ("call", { NSHostingView(rootView: self.call()) }),
            ("office", {
                let canvas = OfficeCanvas(night: false, still: false)
                canvas.show(now, picked: nil, cardWidth: 0, theme: HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false), still: false)
                return canvas
            }),
        ]
        for (name, make) in pages {
            for round in ["first", "again"] {
                var page: NSView?
                let gaps = await Self.stalls(seconds: 4) {
                    let made = make()
                    made.frame = CGRect(origin: .zero, size: name == "lake" ? CGSize(width: 1300, height: 205) : Self.window)
                    made.layoutSubtreeIfNeeded()
                    page = made
                }
                print("FRAMES opening \(name) \(round) longest=\(gaps.map { String(format: "%.0f", $0) }.joined(separator: ","))")
                withExtendedLifetime(page) {}
                page = nil
            }
        }
    }

    /// What one step costs the processor, and one picture the processor and the graphics chip.
    func test_costOfAStep() async throws {
        try optIn()
        _ = NSApplication.shared
        let now = try await office()
        let lake = LakeStage3D(framing: .banner, shown: .init(look: AgentLook(), hour: 13, day: LakeDay(season: "summer", weather: "clear")), now: true)
        let wide = CGSize(width: 1300, height: 205)
        lake.fit(wide)
        try cost("lake", lake.scene, lake.camera, wide) { lake.step(1 / 60, still: false) }

        let room = OfficeStage(night: false, still: false, drawsAtOnce: true)
        room.update(now)
        room.resize(Self.window)
        try cost("office", room.scene, room.camera, Self.window) { room.frame(1 / 60) }

        let page = NSHostingView(rootView: call())
        page.frame = CGRect(origin: .zero, size: Self.window)
        page.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let view = try XCTUnwrap(Self.scene(in: page)), scene = try XCTUnwrap(view.scene), eye = try XCTUnwrap(view.pointOfView)
        try cost("call", scene, eye, Self.window) {}
    }

    private func cost(_ name: String, _ scene: SCNScene, _ eye: SCNNode, _ size: CGSize, step: () -> Void) throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice()), queue = try XCTUnwrap(device.makeCommandQueue())
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = eye
        renderer.autoenablesDefaultLighting = false
        func texture(_ format: MTLPixelFormat, samples: Int) throws -> MTLTexture {
            let about = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: Int(size.width), height: Int(size.height), mipmapped: false)
            about.usage = [.renderTarget, .shaderRead]
            about.storageMode = .private
            if samples > 1 { (about.textureType, about.sampleCount) = (.type2DMultisample, samples) }
            return try XCTUnwrap(device.makeTexture(descriptor: about))
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = try texture(.bgra8Unorm_srgb, samples: 4)
        pass.colorAttachments[0].resolveTexture = try texture(.bgra8Unorm_srgb, samples: 1)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = try texture(.depth32Float, samples: 4)
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        var steps: [Double] = [], encodes: [Double] = [], chip: [Double] = []
        for i in 0..<150 {
            let start = Self.clock()
            step()
            let stepped = Self.clock()
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            renderer.render(atTime: Double(i) / 60, viewport: CGRect(origin: .zero, size: size), commandBuffer: buffer, passDescriptor: pass)
            let drawn = Self.clock()
            buffer.commit()
            buffer.waitUntilCompleted()
            if i == 0 { print("FRAMES cost \(name) firstPicture=\(String(format: "%.0f", Self.clock() - stepped))") }
            guard i >= 30 else { continue }
            steps.append(stepped - start)
            encodes.append(drawn - stepped)
            chip.append((buffer.gpuEndTime - buffer.gpuStartTime) * 1000)
        }
        Self.say("step \(name)", steps)
        Self.say("encode \(name)", encodes)
        Self.say("graphics \(name)", chip)
    }

    // MARK: On the screen

    private final class Watch: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var at: [Double] = [], moved: [Double] = [], pose = 0
        func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
            let now = CACurrentMediaTime() * 1000
            // A view may draw the same pose again and again. What the eye follows is when something has moved.
            var hash = Hasher()
            scene.rootNode.enumerateHierarchy { node, _ in
                let m = node.simdTransform
                hash.combine(m.columns.0)
                hash.combine(m.columns.1)
                hash.combine(m.columns.3)
            }
            let new = hash.finalize()
            lock.withLock {
                at.append(now)
                if new != pose { moved.append(now) }
                pose = new
            }
        }
        var times: [Double] { lock.withLock { at } }
        var moves: [Double] { lock.withLock { moved } }
    }

    /// Lets time pass as in a running app, where the window server's messages are read: a window only learns that it can be
    /// seen from one, and a scene draws nothing until then.
    private static func live(_ seconds: Double, _ app: NSApplication) async throws {
        let end = clock() + seconds * 1000
        while clock() < end {
            while let event = app.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) { app.sendEvent(event) }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// The share of one processor core this process uses for a while.
    private func busy(_ seconds: Double, _ app: NSApplication) async throws -> Double {
        let before = Self.processor(), start = Self.clock()
        try await Self.live(seconds, app)
        return (Self.processor() - before) / (Self.clock() - start) * 100
    }

    /// How often a scene is drawn in a real window, how evenly it moves, and what that costs, for ten seconds each.
    func test_evennessOnTheScreen() async throws {
        try optIn()
        try optIn("HERON_FRAME_WINDOW")
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let now = try await office()
        let canvas = OfficeCanvas(night: false, still: false)
        let stage = LakeStage3D(framing: .banner, shown: .init(look: AgentLook(), hour: 13, day: LakeDay(season: "summer", weather: "clear")))
        let scenes: [(String, CGSize, NSView)] = [
            ("lake", CGSize(width: 1300, height: 205), LakeCanvas(stage: stage, framing: .banner)),
            ("call", CGSize(width: 1200, height: 800), NSHostingView(rootView: call())),
            ("office", CGSize(width: 1200, height: 800), canvas),
            ("portrait", CGSize(width: 96, height: 96), NSHostingView(rootView: AvatarFigure(look: AgentLook(), mood: .thinking))),
        ]
        for (name, size, view) in scenes {
            let panel = NSPanel(contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            view.frame = CGRect(origin: .zero, size: size)
            panel.contentView = view
            panel.orderFrontRegardless()
            if name == "office" { canvas.show(now, picked: nil, cardWidth: 0, theme: HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false), still: false) }
            try await Self.live(2.5, app)
            let picture = try XCTUnwrap(Self.scene(in: view), name)
            // First as the app runs, with nobody watching the view: a watcher may itself make it draw more often.
            let alone = try await busy(2.5, app)
            let watch = Watch()
            picture.delegate = watch
            try await Self.live(2.5, app)
            picture.delegate = nil
            // And once held to half the screen's pictures, to see what drawing the same pose again costs.
            let usualPace = picture.preferredFramesPerSecond
            picture.preferredFramesPerSecond = (panel.screen?.maximumFramesPerSecond ?? 60) / 2
            try await Self.live(0.5, app)
            let halved = try await busy(2, app)
            picture.preferredFramesPerSecond = usualPace
            let times = watch.times, gaps = zip(times.dropFirst(), times).map { $0 - $1 }
            let moves = watch.moves, steps = zip(moves.dropFirst(), moves).map { $0 - $1 }, step = Self.at(0.5, of: steps)
            Self.say("drawn \(name) hz=\(panel.screen?.maximumFramesPerSecond ?? 0) visible=\(panel.occlusionState.contains(.visible))", gaps)
            Self.say("moves \(name) uneven=\(steps.filter { abs($0 - step) > 4 }.count * 100 / max(1, steps.count))%", steps)
            print("FRAMES busy \(name) alone=\(String(format: "%.1f", alone))% halved=\(String(format: "%.1f", halved))%")
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
    }

    // MARK: Words arriving in a chat

    /// What each new piece of an answer costs the main thread, in a conversation that is already long.
    func test_wordsArriving() async throws {
        try optIn()
        _ = NSApplication.shared
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        try await client.acceptRiskNotice(version: 3)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.selection = .chat
        let host = NSHostingView(rootView: MainView(model: model))
        host.frame = CGRect(origin: .zero, size: CGSize(width: 1400, height: 900))
        host.layoutSubtreeIfNeeded()
        model.chat.composer = "Tell me about herons"
        await model.chat.send()
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let session = model.chat.currentSessionID ?? "frames"
        model.chat.handle(CoreEvent(sessionID: session, runID: "frames", kind: .session(id: session, runID: "frames")))
        var costs: [Double] = []
        for i in 0..<400 {
            let start = Self.clock()
            model.chat.handle(CoreEvent(sessionID: session, runID: "frames", kind: .text("the grey heron waits \(i) ")))
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            CATransaction.flush()
            costs.append(Self.clock() - start)
        }
        print("FRAMES words length=\(model.chat.messages.last?.text.count ?? 0)")
        Self.say("words early", Array(costs.prefix(100)))
        Self.say("words late", Array(costs.suffix(100)))
    }

    /// A long answer that arrives a hundred pieces a second for four seconds, as in the app: how long the main thread is
    /// away from everything that moves.
    func test_wordsStreaming() async throws {
        try optIn()
        _ = NSApplication.shared
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        try await client.acceptRiskNotice(version: 3)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.startEvents()
        defer { model.stopEvents() }
        model.selection = .chat
        let host = NSHostingView(rootView: MainView(model: model))
        host.frame = CGRect(origin: .zero, size: CGSize(width: 1400, height: 900))
        host.layoutSubtreeIfNeeded()
        model.chat.composer = "Tell me about herons"
        await model.chat.send()
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let session = model.chat.currentSessionID ?? "frames"
        model.route(CoreEvent(sessionID: session, runID: "frames", kind: .session(id: session, runID: "frames")))
        model.route(CoreEvent(sessionID: session, runID: "frames", kind: .text(String(repeating: "the grey heron waits ", count: 400))))
        let words = Task { @MainActor in
            let begun = Self.clock()
            for i in 0..<400 {
                model.route(CoreEvent(sessionID: session, runID: "frames", kind: .text("and waits \(i) ")))
                let wait = begun + Double(i + 1) * 10 - Self.clock()
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000)) } else { await Task.yield() }
            }
        }
        var away: [Double] = []
        let before = Self.processor(), start = Self.clock()
        while Self.clock() - start < 4000 {
            let asked = Self.clock()
            host.layoutSubtreeIfNeeded()
            CATransaction.flush()
            away.append(Self.clock() - asked)
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        let used = (Self.processor() - before) / (Self.clock() - start) * 100
        await words.value
        let busy = away.reduce(0, +) / 40
        print("FRAMES streaming processor=\(String(format: "%.0f", used))% laying out=\(String(format: "%.0f", busy))% times over 5 ms=\(away.filter { $0 > 5 }.count) length=\(model.chat.messages.last?.text.count ?? 0)")
    }
}
