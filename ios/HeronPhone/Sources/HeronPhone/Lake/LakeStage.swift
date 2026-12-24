#if os(iOS)
import HeronGlance
import SceneKit
import SwiftUI

/// The lake on the screen: the painted part, and the 3D part on it. Taps on someone or on the water come back.
struct LakeStage: View {
    /// Nil until the characters are made, a moment after the screen shows.
    let world: LakeWorld?
    let sky: LakeSky
    let still: Bool
    /// Any change of it draws a new picture, also when everything stands still.
    let version: Int
    let tapped: (String?) -> Void

    var body: some View {
        ZStack {
            LakeBackdrop(sky: sky, still: still) { world?.pan ?? 0 }
            if let world { LakeCanvasHost(world: world, still: still, version: version, tapped: tapped).accessibilityHidden(true) }
        }
        .ignoresSafeArea()
        .ignoresSafeArea(.keyboard)
    }
}

private struct LakeCanvasHost: UIViewRepresentable {
    let world: LakeWorld
    let still: Bool
    let version: Int
    let tapped: (String?) -> Void

    func makeUIView(context: Context) -> LakeCanvas { LakeCanvas(world) }

    func updateUIView(_ view: LakeCanvas, context: Context) {
        view.tapped = tapped
        world.still = still
        view.isStale = true
    }

    static func dismantleUIView(_ view: LakeCanvas, coordinator: ()) { view.stop() }
}

/// Holds the SceneKit view and moves the world on while it can be seen.
final class LakeCanvas: UIView {
    private let world: LakeWorld
    private let picture = SCNView(frame: .zero, options: nil)
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    var isStale = true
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
        addSubview(picture)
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
        isStale = true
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
        if world.still, !isStale { return }
        let passed = last == 0 ? 1.0 / 60 : link.timestamp - last
        // Half the pictures save the battery when the phone asks for that.
        if ProcessInfo.processInfo.isLowPowerModeEnabled, last != 0, passed < 0.03 { return }
        last = link.timestamp
        world.step(Float(max(0, min(0.05, passed))), at: link.targetTimestamp)
        isStale = false
    }

    @objc private func tap(_ touch: UITapGestureRecognizer) {
        let point = touch.location(in: self)
        if let who = world.who(at: point) { return tapped(who) }
        if world.tapWater(point) { Buzz.water() }
        tapped(nil)
    }
}

/// Small knocks in the hand. The switch for them is in Settings on the lake.
@MainActor
enum Buzz {
    static let key = "haptics"
    private static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static func water() { if isOn { UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.5) } }
    static func tap() { if isOn { UIImpactFeedbackGenerator(style: .light).impactOccurred() } }
    static func splash() { if isOn { UIImpactFeedbackGenerator(style: .heavy).impactOccurred() } }
    static func joy() { if isOn { UINotificationFeedbackGenerator().notificationOccurred(.success) } }
}
#endif
