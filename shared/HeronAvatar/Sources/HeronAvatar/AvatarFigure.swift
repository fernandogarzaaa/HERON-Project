import SwiftUI
import SceneKit
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// A character that moves while it can be seen (`ScenePace`: a round portrait calmly, a large one smoothly), not while it
/// can't, and with Reduce Motion only when something changed. It is decoration, so say its state in words beside it.
public struct AvatarFigure: View {
    let look: AgentLook
    let mood: AvatarMood
    let framing: AvatarFraming
    let voice: (any AvatarVoice)?
    let scenery: AvatarScenery?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenesRest) private var rests

    /// With a `voice`, the mouth follows the sound it plays. With `scenery`, the character stands in that place, which fills the view.
    public init(look: AgentLook, mood: AvatarMood = .idle, framing: AvatarFraming = .portrait, voice: (any AvatarVoice)? = nil, scenery: AvatarScenery? = nil) {
        self.look = look
        self.mood = mood
        self.framing = framing
        self.voice = voice
        self.scenery = scenery
    }

    public var body: some View {
        FigureHost(look: look, mood: mood, framing: framing, voice: voice, scenery: scenery, still: reduceMotion, rests: rests)
            .accessibilityHidden(true)
    }
}

private struct FigureHost {
    let look: AgentLook
    let mood: AvatarMood
    let framing: AvatarFraming
    let voice: (any AvatarVoice)?
    let scenery: AvatarScenery?
    let still: Bool
    let rests: Bool

    @MainActor func make() -> FigureCanvas {
        let canvas = FigureCanvas(look: look, mood: mood, framing: framing, voice: voice, still: still)
        canvas.surround(scenery)
        canvas.rests = rests
        return canvas
    }
    @MainActor func apply(to view: FigureCanvas) {
        view.show(look: look, mood: mood, framing: framing, voice: voice, still: still)
        view.surround(scenery)
        view.rests = rests
    }
}

#if canImport(AppKit)
extension FigureHost: NSViewRepresentable {
    func makeNSView(context: Context) -> FigureCanvas { make() }
    func updateNSView(_ view: FigureCanvas, context: Context) { apply(to: view) }
    static func dismantleNSView(_ view: FigureCanvas, coordinator: ()) { view.stop() }
}
#else
extension FigureHost: UIViewRepresentable {
    func makeUIView(context: Context) -> FigureCanvas { make() }
    func updateUIView(_ view: FigureCanvas, context: Context) { apply(to: view) }
    static func dismantleUIView(_ view: FigureCanvas, coordinator: ()) { view.stop() }
}
#endif

/// Holds the SceneKit view and moves its stage on. Clicks and touches go through to what is behind it.
@MainActor
final class FigureCanvas: PlatformView {
    private var stage: AvatarStage
    private let picture = SCNView(frame: .zero, options: nil)
    private var framing: AvatarFraming
    private var still: Bool
    private var stale = true
    /// Covered by something else: it holds still until it can be seen again.
    var rests = false
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0

    init(look: AgentLook, mood: AvatarMood, framing: AvatarFraming, voice: (any AvatarVoice)?, still: Bool, prepared: AvatarStage? = nil) {
        stage = prepared ?? AvatarStage(look: look, mood: mood, framing: framing, light: framing == .portrait)
        self.framing = framing
        stage.voice = voice
        self.still = still
        super.init(frame: .zero)
        picture.scene = stage.scene
        picture.pointOfView = stage.camera
        picture.backgroundColor = PlatformColor.clear
        picture.antialiasingMode = .multisampling4X
        picture.allowsCameraControl = false
        picture.autoenablesDefaultLighting = false
        picture.rendersContinuously = false
        picture.isPlaying = false
        addSubview(picture)
        stage.step(1, still: true)
        stage.onReady = { [weak self] in self?.stale = true }
        listen()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("FigureCanvas is made in code") }

    func show(look: AgentLook, mood: AvatarMood, framing: AvatarFraming, voice: (any AvatarVoice)?, still: Bool) {
        stage.voice = voice
        if stage.show(look: look, mood: mood) { stale = true }
        if framing != self.framing {
            self.framing = framing
            stage.frame(framing)
            stale = true
        }
        if still != self.still {
            self.still = still
            stale = true
        }
    }

    func surround(_ scenery: AvatarScenery?) {
        if stage.surround(scenery, soon: true) { stale = true }
    }

    func displayStudio(_ next: AvatarStage, angle: Float, detail: Bool, still: Bool) {
        if stage !== next {
            stage = next
            framing = .full
            picture.scene = stage.scene
            picture.pointOfView = stage.camera
            stage.fit(bounds.size)
        }
        stage.studioAngle(angle)
        show(look: next.look, mood: .idle, framing: detail ? .portrait : .full, voice: nil, still: still)
        stage.step(0, still: still)
        stale = true
    }

    // MARK: Time
    private func start() {
        guard link == nil else { return }
        last = 0
        #if canImport(AppKit)
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        #else
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        #endif
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let passed: CFTimeInterval = last == 0 ? 1.0 / 30 : link.timestamp - last
        // Lips that follow a voice always move smoothly.
        let pace: ScenePace = stage.voice == nil && framing == .portrait ? .calm : .smooth
        if still || rests ? !stale : !pace.isDue(passed: passed, refresh: link.refresh, sparing: stage.voice == nil && ScenePace.isSparing) { return }
        guard isInView else { return }
        last = link.timestamp
        stage.step(Float(min(0.1, passed)), still: still, at: link.targetTimestamp)
        stale = false
    }

    private func place() {
        guard bounds.width >= 1, bounds.height >= 1 else { return }
        picture.frame = bounds
        stage.fit(bounds.size)
        stale = true
    }

    // MARK: Being seen

    #if canImport(AppKit)
    private func listen() {
        picture.setAccessibilityElement(false)
        NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    }

    /// Not scrolled away.
    private var isInView: Bool { !visibleRect.isEmpty }

    @objc private func visibilityChanged() {
        if let window, window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor { start() } else { stop() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        visibilityChanged()
    }

    override func viewDidHide() {
        super.viewDidHide()
        visibilityChanged()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        visibilityChanged()
    }

    override func layout() {
        super.layout()
        place()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #else
    private func listen() {
        isUserInteractionEnabled = false
        backgroundColor = .clear
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged(_:)), name: name, object: nil)
        }
    }

    /// Not scrolled away.
    private var isInView: Bool {
        guard let window, !isHidden else { return false }
        return convert(bounds, to: window).intersects(window.bounds)
    }

    @objc private func visibilityChanged(_ note: Notification) {
        if window != nil, note.name != UIApplication.didEnterBackgroundNotification { start() } else { stop() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { start() } else { stop() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }
    #endif
}
