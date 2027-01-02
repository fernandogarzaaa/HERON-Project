#if os(iOS)
import HeronGlance
import HeronPlaces
import Metal
import os
import SceneKit
import SwiftUI

/// The lake on the screen: the painted part, and the 3D part on it. Taps on someone or on the water come back.
struct LakeStage: View {
    /// Nil until the characters are made, a moment after the screen shows.
    let world: LakeWorld?
    let sky: LakeSky
    let place: HeronPlace
    let still: Bool
    var visit: VisitPlace = .lake
    var meter: StageIntervals? = nil
    let tapped: (String?) -> Void

    var body: some View {
        if visit.usesReality {
            Color.clear.ignoresSafeArea().allowsHitTesting(false)
        } else {
            lake
        }
    }

    private var lake: some View {
        // What is painted changes together with what stands in 3D, which can be a moment after it was asked for.
        let place = world?.pace.place ?? self.place, sky = world?.pace.sky ?? self.sky
        return ZStack {
            Group {
                // A place that stands in 3D fills the whole picture itself.
                if LakeScenery.fits(place), visit == .lake { Color.black } else if place.isPlainLake { LakeBackdrop(sky: sky, still: still, pan: { world?.pan ?? 0 }, moves: { world?.pace.isMoving ?? false }) } else {
                    PlaceBackdrop(place: place, sky: sky, still: still, pan: { world?.pan ?? 0 }, moves: { world?.pace.isMoving ?? false })
                }
            }
            // The next place comes up through the last one.
            .id(place).transition(.opacity)
            if let world { LakeCanvasHost(world: world, still: still, meter: meter, tapped: tapped).accessibilityHidden(true) }
            PlaceAir(place.air, still: still)
        }
        .animation(still ? nil : .easeInOut(duration: 0.45), value: place)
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
        if let world {
            let interval = still ? 0.5 : world.pace.isMoving ? 1.0 / 60 : 1.0 / 30
            TimelineView(.animation(minimumInterval: interval)) { _ in content() }
        } else {
            content()
        }
    }
}

private struct LakeCanvasHost: UIViewRepresentable {
    let world: LakeWorld
    let still: Bool
    let meter: StageIntervals?
    let tapped: (String?) -> Void

    func makeUIView(context: Context) -> LakeCanvas { LakeCanvas(world, meter: meter) }

    func updateUIView(_ view: LakeCanvas, context: Context) {
        view.tapped = tapped
        view.meter = meter
        world.still = still
        world.isStale = true
    }

    static func dismantleUIView(_ view: LakeCanvas, coordinator: ()) { view.stop() }
}

/// Moves the world on for each picture while it can be seen, and has it drawn.
final class LakeCanvas: UIView {
    private let world: LakeWorld
    var meter: StageIntervals?
    private var screen: LakeScreen?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    /// Points for each point of the screen's own. Fewer when the graphics chip can't keep up.
    private var sharpness: CGFloat = 3
    var tapped: (String?) -> Void = { _ in }
    /// A long press on someone was recognized, so the tap when the finger lifts is left out.
    private var held = false

    override class var layerClass: AnyClass { CAMetalLayer.self }

    init(_ world: LakeWorld, meter: StageIntervals? = nil) {
        self.world = world
        self.meter = meter
        super.init(frame: .zero)
        backgroundColor = .clear
        if let layer = layer as? CAMetalLayer {
            screen = LakeScreen(world.scene, camera: world.camera, on: layer) { [weak self] in Task { @MainActor in self?.drawCoarser() } }
        }
        world.warm = { [weak screen] node in screen?.warm(node) }
        world.warm?(world.scene.rootNode)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(hold(_:))))
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(seen(_:)), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("LakeCanvas is made in code") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        held = false
        super.touchesBegan(touches, with: event)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fit()
        world.fit(bounds.size)
        world.isStale = true
    }

    private func fit() {
        let scale = min(sharpness, traitCollection.displayScale)
        (layer as? CAMetalLayer)?.drawableSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    }

    private func drawCoarser() {
        guard sharpness > 1.5 else { return }
        sharpness = min(sharpness, traitCollection.displayScale) - 0.5
        fit()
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
        world.isStale = true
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
        if world.still || world.isCovered, !world.isStale { return }
        // The scene is locked while it is drawn. Whoever changes it then waits, and everything on the screen with them.
        guard let screen, !screen.isBusy, bounds.width > 0 else { return }
        let passed = last == 0 ? 1.0 / 60 : link.timestamp - last
        // Half the pictures save the battery when the phone asks for that.
        if ProcessInfo.processInfo.isLowPowerModeEnabled, last != 0, passed < 0.03 { return }
        last = link.timestamp
        world.step(Float(max(0, min(0.05, passed))), at: link.targetTimestamp)
        world.isStale = world.still && world.isServing
        screen.draw(at: link.targetTimestamp, meter: meter)
    }

    @objc private func tap(_ touch: UITapGestureRecognizer) {
        let point = touch.location(in: self)
        // The finger lifting after a long press is not a tap as well.
        if held { held = false; return }
        if let who = world.who(at: point) {
            world.poke(who)
            return tapped(who)
        }
        if world.tapWater(point) { Buzz.water() }
        tapped(nil)
    }

    /// Dragging across the lake makes everyone look toward the finger and lean a little that way.
    @objc private func pan(_ drag: UIPanGestureRecognizer) {
        switch drag.state {
        case .began, .changed: world.follow(drag.location(in: self))
        default: world.follow(nil)
        }
    }

    /// A long press on someone tickles them.
    @objc private func hold(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began else {
            if press.state == .cancelled || press.state == .failed { held = false }
            return
        }
        guard let who = world.who(at: press.location(in: self)) else { return }
        // With Reduce Motion nobody reacts, and the tap that follows still counts.
        held = world.tickle(who)
        Buzz.tap()
    }
}

/// Draws the scene away from the main thread, right after it was moved on. `SCNView` draws at moments of its own: it can show
/// one step twice and miss the next, and it holds the scene's lock just when the main thread wants to go on.
final class LakeScreen: @unchecked Sendable {
    private struct State {
        var isBusy = false
        /// Seconds the graphics chip took for the last pictures.
        var took: [Double] = []
    }

    private let layer: CAMetalLayer, device: any MTLDevice, commands: any MTLCommandQueue, renderer: SCNRenderer
    private let queue = DispatchQueue(label: "app.heron.lake", qos: .userInteractive)
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let onSlow: @Sendable () -> Void
    // Only for `queue`.
    private var smooth: (any MTLTexture)?, depth: (any MTLTexture)?

    /// `onSlow` is called when the graphics chip needs too long for a picture.
    @MainActor
    init?(_ scene: SCNScene, camera: SCNNode, on layer: CAMetalLayer, onSlow: @escaping @Sendable () -> Void) {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else { return nil }
        (self.layer, self.device, self.commands, self.onSlow) = (layer, device, commands, onSlow)
        layer.device = device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.isOpaque = false
        renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        renderer.autoenablesDefaultLighting = false
    }

    var isBusy: Bool { state.withLock { $0.isBusy } }

    /// Sends the shapes and pictures of someone new to the graphics chip before they are seen.
    @MainActor
    func warm(_ node: SCNNode) { renderer.prepare([node], completionHandler: nil) }

    func draw(at time: CFTimeInterval, meter: StageIntervals?) {
        state.withLock { $0.isBusy = true }
        queue.async { [self] in
            autoreleasepool { paint(time, meter: meter) }
            state.withLock { $0.isBusy = false }
        }
    }

    private func paint(_ time: CFTimeInterval, meter: StageIntervals?) {
        guard let drawable = layer.nextDrawable(), let buffer = commands.makeCommandBuffer() else { return }
        let picture = drawable.texture
        if smooth?.width != picture.width || smooth?.height != picture.height {
            smooth = canvas(.bgra8Unorm_srgb, like: picture)
            depth = canvas(.depth32Float, like: picture)
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = smooth
        pass.colorAttachments[0].resolveTexture = picture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        renderer.render(atTime: time, viewport: CGRect(x: 0, y: 0, width: picture.width, height: picture.height), commandBuffer: buffer, passDescriptor: pass)
        #if !targetEnvironment(simulator)
        if let meter {
            drawable.addPresentedHandler { shown in
                if shown.presentedTime > 0 { meter.frame(at: shown.presentedTime) }
            }
        }
        #endif
        buffer.present(drawable)
        buffer.addCompletedHandler { [weak self] in self?.note($0.gpuEndTime - $0.gpuStartTime) }
        buffer.commit()
    }

    private func canvas(_ format: MTLPixelFormat, like picture: any MTLTexture) -> (any MTLTexture)? {
        let wish = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: picture.width, height: picture.height, mipmapped: false)
        wish.textureType = .type2DMultisample
        wish.sampleCount = 4
        wish.usage = .renderTarget
        #if targetEnvironment(simulator)
        wish.storageMode = .private
        #else
        wish.storageMode = .memoryless
        #endif
        return device.makeTexture(descriptor: wish)
    }

    /// A phone has 16 ms for a picture, and the rest of the screen needs some of them. The middle one of thirty counts, so one
    /// slow picture changes nothing.
    private func note(_ seconds: Double) {
        let isSlow = state.withLock { state in
            state.took.append(seconds)
            guard state.took.count == 30 else { return false }
            defer { state.took = [] }
            return state.took.sorted()[15] > 0.010
        }
        if isSlow { onSlow() }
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
