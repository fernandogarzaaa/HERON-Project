#if os(iOS)
import os
import SceneKit
import SwiftUI

/// The lake on the screen: the painted part, and the 3D part on it. Taps on someone or on the water come back.
struct LakeStage: View {
    /// Nil until the characters are made, a moment after the screen shows.
    let world: LakeWorld?
    let sky: LakeSky
    let still: Bool
    let tapped: (String?) -> Void

    var body: some View {
        ZStack {
            LakeBackdrop(sky: sky, still: still, pan: { world?.pan ?? 0 }, moves: { world?.pace.isMoving ?? false })
            if let world { LakeCanvasHost(world: world, still: still, tapped: tapped).accessibilityHidden(true) }
        }
        .ignoresSafeArea()
        .ignoresSafeArea(.keyboard)
    }
}

/// Views that hang on the characters, like names. They are placed again for every picture while the camera moves, and half as often otherwise.
struct LakePaced<Content: View>: View {
    let world: LakeWorld?
    let still: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        TimelineView(.animation(minimumInterval: still ? 0.5 : world?.pace.isMoving == true ? 1.0 / 60 : 1.0 / 30)) { _ in content() }
    }
}

private struct LakeCanvasHost: UIViewRepresentable {
    let world: LakeWorld
    let still: Bool
    let tapped: (String?) -> Void

    func makeUIView(context: Context) -> LakeCanvas { LakeCanvas(world) }

    func updateUIView(_ view: LakeCanvas, context: Context) {
        view.tapped = tapped
        world.still = still
        world.isStale = true
    }

    static func dismantleUIView(_ view: LakeCanvas, coordinator: ()) { view.stop() }
}

/// Holds the SceneKit view and moves the world on while it can be seen.
final class LakeCanvas: UIView {
    private let world: LakeWorld
    private let picture = SCNView(frame: .zero, options: nil)
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private let drawn = DrawnCount()
    /// Pictures asked for since the last look at how many were drawn.
    private var asked = 0
    private var isEased = false
    var tapped: (String?) -> Void = { _ in }

    init(_ world: LakeWorld) {
        self.world = world
        super.init(frame: .zero)
        backgroundColor = .clear
        picture.scene = world.scene
        picture.pointOfView = world.camera
        picture.backgroundColor = .clear
        picture.antialiasingMode = .multisampling4X
        picture.autoenablesDefaultLighting = false
        picture.rendersContinuously = false
        picture.isUserInteractionEnabled = false
        picture.delegate = drawn
        addSubview(picture)
        world.warm = { [weak picture] node in picture?.prepare([node], completionHandler: nil) }
        world.warm?(world.scene.rootNode)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(seen(_:)), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("LakeCanvas is made in code") }

    override func layoutSubviews() {
        super.layoutSubviews()
        picture.frame = bounds
        world.fit(bounds.size)
        world.isStale = true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { start() } else { stop() }
    }

    @objc private func seen(_ note: Notification) {
        if window != nil, note.name != UIApplication.didEnterBackgroundNotification { start() } else { stop() }
    }

    private func start() {
        guard link == nil else { return }
        last = 0
        asked = 0
        _ = drawn.take()
        let new = CADisplayLink(target: self, selector: #selector(tick(_:)))
        new.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        new.add(to: .main, forMode: .common)
        link = new
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        if world.still, !world.isStale { return }
        let passed = last == 0 ? 1.0 / 60 : link.timestamp - last
        // Half the pictures save the battery when the phone asks for that.
        if ProcessInfo.processInfo.isLowPowerModeEnabled, last != 0, passed < 0.03 { return }
        last = link.timestamp
        world.step(Float(max(0, min(0.05, passed))), at: link.targetTimestamp)
        world.isStale = false
        keepPace()
    }

    /// Fewer points and a coarser shadow on a phone that can't draw every picture in time. The first seconds don't count:
    /// characters are still being made then.
    private func keepPace() {
        guard !isEased, !world.still, world.time > 6 else {
            asked = 0
            return
        }
        if asked == 0 { _ = drawn.take() }
        asked += 1
        guard asked > 180 else { return }
        let done = drawn.take()
        if done < asked * 85 / 100 {
            isEased = true
            picture.contentScaleFactor = min(2, picture.contentScaleFactor)
            world.easeShadow()
            Logger(subsystem: "app.heron.phone", category: "lake").notice("Drew \(done) of \(self.asked) pictures, so the lake is drawn lighter")
        }
        asked = 0
    }

    @objc private func tap(_ touch: UITapGestureRecognizer) {
        let point = touch.location(in: self)
        if let who = world.who(at: point) { return tapped(who) }
        if world.tapWater(point) { Buzz.water() }
        tapped(nil)
    }
}

/// Counts the pictures that were really drawn. SceneKit draws on a thread of its own.
private final class DrawnCount: NSObject, SCNSceneRendererDelegate, Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)

    func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) { count.withLock { $0 += 1 } }

    /// How many since the last time.
    func take() -> Int {
        count.withLock { n in
            defer { n = 0 }
            return n
        }
    }
}

/// Small knocks in the hand. The switch for them is in Settings on the lake.
@MainActor
enum Buzz {
    static let key = "haptics"
    private static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    // Kept, because making one takes a moment in the middle of an animation.
    private static let soft = UIImpactFeedbackGenerator(style: .soft), light = UIImpactFeedbackGenerator(style: .light)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy), news = UINotificationFeedbackGenerator()

    static func water() { if isOn { soft.impactOccurred(intensity: 0.5) } }
    static func tap() { if isOn { light.impactOccurred() } }
    static func splash() { if isOn { heavy.impactOccurred() } }
    static func joy() { if isOn { news.notificationOccurred(.success) } }
}
#endif
