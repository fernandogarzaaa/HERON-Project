import Foundation
import HeronGlance

extension PhoneModel {
    /// What the widgets and the Watch may know of the chosen computer. Nil for the demo, and until the computer said it.
    public var glance: Glance? {
        guard let chosen, !isDemo, !workers.isEmpty, let heardAt else { return nil }
        let asking = Set(needs.map { asker($0)?.id ?? "heron" })
        let all = workers.map { worker in
            let works = [.working, .talking, .thinking, .listening].contains(worker.state)
            return Glance.Agent(id: worker.id, name: worker.name, state: asking.contains(worker.id) ? .waiting : works ? .working : .resting)
        }
        let agents = [Glance.State.waiting, .working, .resting].flatMap { state in all.filter { $0.state == state } }
        return Glance(computer: chosen, at: heardAt, waiting: needs.count, working: all.filter { $0.state == .working }.count, finished: finished.total,
                      agents: Array(agents.prefix(12)), asks: needs.prefix(12).map { Glance.Ask(id: $0.id, agent: asker($0)?.id ?? "heron", words: $0.title(who: who($0))) })
    }
}

#if os(iOS)
import BackgroundTasks
import HeronAvatar
import HeronPlaces
import Observation
import UIKit
import WatchConnectivity
import WidgetKit

/// Keeps the widgets and the Watch up to date with what the app knows.
@MainActor
@Observable
public final class GlanceKeeper: NSObject, WCSessionDelegate {
    /// The background task that asks the computer how things are. Info.plist names it too.
    public nonisolated static let task = (Bundle.main.bundleIdentifier ?? "app.heron.phone") + ".glance"

    /// The question the owner chose on the Watch, until the app shows it.
    private(set) var asked: GlanceWire.Question?
    @ObservationIgnored private var onlyComputer: String?
    @ObservationIgnored private var last: Glance?
    @ObservationIgnored private var reloadedAt = Date.distantPast
    @ObservationIgnored private var drawing: Task<Void, Never>?
    /// What the pictures are for, by their names, as last said.
    @ObservationIgnored private var sketches: [String: Sketch] = [:]
    @ObservationIgnored private var toDraw: Glance?
    /// Pictures that could not be drawn. A name changes with the look, which is then tried afresh.
    @ObservationIgnored private var failed: Set<String> = []
    /// Pictures the Watch asked for before they were drawn.
    @ObservationIgnored private var wanted: Set<String> = []
    private nonisolated let store = GlanceStore()
    @ObservationIgnored private let talk: WatchTalk

    /// Made as the app starts, also when it starts out of sight, so nothing the Watch sends is missed.
    public init(stage: Stage) {
        talk = WatchTalk(stage.model, isOnCall: { stage.call.isOn || stage.call.isConnecting || stage.model.isPracticing }, onChange: { stage.isTalkingOnWatch = $0 })
        super.init()
        last = store?.read()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: Writing it down

    /// Another computer was chosen, or one is gone.
    func follow(chosen: String?, paired: [String]) {
        onlyComputer = paired.count == 1 ? paired.first : nil
        guard store?.follow(chosen: chosen, paired: paired) == true else { return }
        drawing?.cancel()
        (drawing, toDraw) = (nil, nil)
        last = nil
        reload()
        send(news: true)
    }

    func keep(_ model: PhoneModel) {
        guard let store, var glance = model.glance else { return }
        var sketches: [String: Sketch] = [:]
        func name(_ sketch: Sketch) -> String {
            sketches[sketch.name] = sketch
            return sketch.name
        }
        for i in glance.agents.indices {
            let look = model.look(of: glance.agents[i].id)
            glance.agents[i].face = name(Sketch(look: look, mood: .idle, framing: .portrait))
            if glance.agents[i].state == .waiting { glance.agents[i].figure = name(Sketch(look: look, mood: .waiting, framing: .full)) }
        }
        let heron = model.look(of: "heron")
        glance.heron = .init(waving: name(Sketch(look: heron, mood: .waiting, framing: .full)), fishing: name(Sketch(look: heron, mood: .fishing, framing: .full)),
                             sleeping: name(Sketch(look: heron, mood: .sleeping, framing: .full)), resting: name(Sketch(look: heron, mood: .idle, framing: .full)))
        // Who the lake widget and the Watch show is also drawn standing by the water, once for each hour, because they
        // change their sky while the app sleeps.
        for figure in glance.scenicFigures {
            guard let plain = sketches[figure] else { continue }
            for sky in LakeSky.allCases {
                var one = plain
                one.sky = sky
                sketches[Glance.scenic(figure, sky)] = one
            }
        }
        // A notification may have changed it since.
        let before = store.read(), news = before.map { !$0.says(glance) } ?? true
        // While a job runs the same is said many times a minute.
        if !news, let before, glance.at.timeIntervalSince(before.at) < 60 { return }
        guard store.write(glance) else { return }
        last = glance
        if news || reloadedAt.timeIntervalSinceNow < -600 { reload() }
        send(news: news)
        draw(sketches, for: glance)
    }

    /// Any widget, on this phone. The Watch sees to its own.
    private func reload() {
        reloadedAt = .now
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// One picture to draw. Its name changes with the look.
    private struct Sketch {
        let look: AgentLook, mood: AvatarMood, framing: AvatarFraming
        /// Set when it is drawn standing by the lake at this hour.
        var sky: LakeSky?

        @MainActor var name: String {
            var look = look
            look.desk = ""
            return GlanceStore.name(for: "1|\(look)|\(mood.rawValue)|\(framing.rawValue)")
        }
    }

    /// Starts drawing what is missing, or tells the drawing already under way what is wanted now. What is finished stays.
    private func draw(_ sketches: [String: Sketch], for glance: Glance) {
        (self.sketches, toDraw) = (sketches, glance)
        guard let store, drawing == nil, nextPicture(in: store) != nil else { return }
        drawing = Task { await drawMissing(into: store) }
    }

    /// The cut-outs first, then the lake at this hour, beginning with who the widget shows now, then the other hours. One
    /// hour and look after another, so the place is built once for them.
    private func nextPicture(in store: GlanceStore) -> String? {
        guard let glance = toDraw else { return nil }
        let now = LakeSky.now
        let shown: String? = glance.figure().map { Glance.scenic($0, now) }
        func turn(_ name: String) -> (Int, String, String) {
            guard let sketch = sketches[name], let sky = sketch.sky else { return (0, "", name) }
            let rank: Int = sky != now ? 3 : name == shown ? 1 : 2
            return (rank, sky.rawValue, "\(sketch.look)")
        }
        let left: [String] = store.missing(glance).filter { sketches[$0] != nil && !failed.contains($0) }
        return left.min { turn($0) < turn($1) }
    }

    private func drawMissing(into store: GlanceStore) async {
        // A drawing that was called off has already been cleared away, and another may have taken its place.
        defer {
            if !Task.isCancelled { drawing = nil }
            PlacePicture.rest()
        }
        // The lake is on screen and goes first.
        try? await Task.sleep(for: .seconds(2))
        while !Task.isCancelled, let name = nextPicture(in: store), let sketch = sketches[name] {
            // Each takes a moment on the main thread; the screen gets a turn between two.
            if sketch.sky == nil { await Task.yield() } else { try? await Task.sleep(for: .milliseconds(200)) }
            // iOS lets no app draw in 3D out of sight. The next time it opens will do.
            guard !Task.isCancelled, UIApplication.running?.applicationState == .active else { return }
            let drawn: CGImage?
            if let sky = sketch.sky {
                drawn = await PlacePicture.standing(look: sketch.look, mood: sketch.mood, in: Self.lake(sky), pixels: 512)
            } else {
                drawn = await AvatarPicture.load(look: sketch.look, mood: sketch.mood, framing: sketch.framing, pixels: sketch.framing == .portrait ? 160 : 360)
            }
            guard !Task.isCancelled else { return }
            if let drawn, let data = UIImage(cgImage: drawn).pngData(), store.add(data, named: name) {
                sendWanted()
            } else {
                // Leaving the screen in the middle is no fault of the picture.
                guard UIApplication.running?.applicationState == .active else { return }
                failed.insert(name)
            }
        }
        guard !Task.isCancelled, let glance = toDraw else { return }
        store.tidy(glance)
        reload()
    }

    /// The lake the widgets show, in its own colours for that hour.
    private static func lake(_ sky: LakeSky) -> AvatarScenery {
        let all = PlaceBook.shared.scenes[HeronPlace.lake]?.colors
        return AvatarScenery(scene: HeronPlace.lake, hour: sky.rawValue, colors: all?[sky.rawValue] ?? all?["day"] ?? [])
    }

    // MARK: Out of sight

    /// Ask iOS for a moment later on. It decides when, or whether.
    func plan(_ model: PhoneModel) {
        guard !model.computers.isEmpty, !model.isDemo else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.task)
        request.earliestBeginDate = .now.addingTimeInterval(20 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// That moment has come.
    public func ask(_ stage: Stage) async {
        let model = stage.model
        plan(model)
        await model.refresh()
        keep(model)
        // The app may have been opened meanwhile, and then goes on listening.
        stage.rest()
    }

    // MARK: The Watch

    /// The Watch's reply may be given from any thread.
    private struct Reply: @unchecked Sendable { let send: (Data) -> Void }

    /// The question to show first, once, unless the owner tapped it long ago.
    func takeAsked() -> GlanceWire.Question? {
        defer { asked = nil }
        return asked
    }

    private func send(news: Bool) {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let packed = GlanceWire.pack(.glance(last))
        try? session.updateApplicationContext(packed)
        // The watch face hears of real news at once. iOS allows some of these a day.
        if news, session.isComplicationEnabled, session.remainingComplicationUserInfoTransfers > 0 { session.transferCurrentComplicationUserInfo(packed) }
    }

    /// What the Watch still waits for and is drawn now. What nothing shows any more is not drawn, so it is let go.
    private func sendWanted() {
        guard let store else { return }
        wanted.formIntersection(last?.pictures ?? [])
        for name in wanted {
            guard let file = store.picture(name) else { continue }
            wanted.remove(name)
            WCSession.default.transferFile(file, metadata: ["name": name])
        }
    }

    private nonisolated func hear(_ packed: [String: Any]) {
        switch GlanceWire.open(packed) {
        case .want(let names):
            Task { @MainActor in
                wanted.formUnion(names.prefix(40))
                sendWanted()
            }
        case .question(let question): Task { @MainActor in asked = question }
        case .show(let need):
            Task { @MainActor in
                guard let onlyComputer, let last, last.computer == onlyComputer,
                      last.asks.contains(where: { $0.id == need }) else { return }
                asked = .init(need: need, computer: onlyComputer)
            }
        case .glance, nil: break
        }
    }

    public nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) { Task { @MainActor in send(news: false) } }
    public nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in send(news: false) } }
    public nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    /// Another Watch is on the wrist.
    public nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    public nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { hear(message) }
    public nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        let reply = Reply(send: replyHandler)
        Task { @MainActor in talk.hear(data) { reply.send($0) } }
    }
    public nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) { hear(info) }
}
#endif
