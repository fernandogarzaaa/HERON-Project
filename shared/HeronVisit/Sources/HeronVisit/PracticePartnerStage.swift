#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import SceneKit
import SwiftUI

@MainActor
public struct PracticePartnerStage: View {
    private let standard: PracticeStage
    private let onRender: (@Sendable () -> Void)?

    public init(wardrobe: StageWardrobe, still: Bool, onRender: (@Sendable () -> Void)? = nil,
                voice: @escaping () -> Float) {
        self.onRender = onRender
        standard = PracticeStage(wardrobe: wardrobe, still: still, voice: voice)
    }

    var usesStudio: Bool { StudioPartner(standard.wardrobe.look) != nil }

    public var body: some View {
        if usesStudio {
            StudioRehearsal(fallback: standard, onRender: onRender)
                .id(standard.wardrobe.look.body)
        } else {
            standard
        }
    }
}

@MainActor
private struct StudioRehearsal: View {
    let fallback: PracticeStage
    let onRender: (@Sendable () -> Void)?
    @StateObject private var cast: StudioCast
    @Environment(\.scenePhase) private var phase
    @State private var inViewport = true

    init(fallback: PracticeStage, onRender: (@Sendable () -> Void)?) {
        self.onRender = onRender
        self.fallback = fallback
        _cast = StateObject(wrappedValue: StudioCast(look: fallback.wardrobe.look, size: .zero, immediate: false))
    }

    private var loading: some View {
        VStack(spacing: 12) {
            if let picture = PracticePartnerStage.portrait(for: fallback.wardrobe.look) {
                picture.resizable().scaledToFill().frame(width: 104, height: 104).clipShape(Circle())
            }
            ProgressView("Loading practice partner…").controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    var body: some View {
        switch cast.presentation {
        case .loading:
            loading
        case .fallback:
            fallback
        case .ready:
            let stopped = fallback.still || phase != .active || !inViewport
            Rehearsal(cast: cast, motion: stopped ? .rest : .play(fallback.voice), onRender: onRender)
                .overlay { if !cast.hasFrame { loading } }
                .allowsHitTesting(false)
                .onGeometryChange(for: Bool.self) { geometry in
                    guard let viewport = geometry.bounds(of: .scrollView) else { return true }
                    return viewport.intersects(CGRect(origin: .zero, size: geometry.size))
                } action: { inViewport = $0 }
        }
    }
}

@MainActor
struct Rehearsal {
    enum Motion {
        case play(() -> Float)
        case hold
        case rest
    }

    let cast: StudioCast
    let motion: Motion
    var onRender: (@Sendable () -> Void)? = nil
}

#if os(macOS)
extension Rehearsal: NSViewRepresentable {
    func makeNSView(context: Context) -> PracticeCanvas { PracticeCanvas() }
    func updateNSView(_ view: PracticeCanvas, context: Context) { view.show(self) }
    static func dismantleNSView(_ view: PracticeCanvas, coordinator: ()) { view.dismantle() }
}
#else
extension Rehearsal: UIViewRepresentable {
    func makeUIView(context: Context) -> PracticeCanvas { PracticeCanvas() }
    func updateUIView(_ view: PracticeCanvas, context: Context) { view.show(self) }
    static func dismantleUIView(_ view: PracticeCanvas, coordinator: ()) { view.dismantle() }
}
#endif

// The display link retains its target. Keep the canvas and the link out of that target.
@MainActor
final class PracticePlayback: NSObject {
    let cast: StudioCast
    private var last: CFTimeInterval?
    private var motion = Rehearsal.Motion.rest

    init(_ cast: StudioCast) {
        self.cast = cast
    }

    func play(_ voice: @escaping () -> Float) {
        motion = .play(voice)
    }

    func pause(holding: Bool = false) {
        if case .rest = motion { return }
        motion = holding ? .hold : .rest
        last = nil
        if !holding { cast.step(0, still: true, level: 0) }
    }

    @objc func tick(_ link: CADisplayLink) {
        advance(at: link.targetTimestamp)
    }

    func advance(at time: CFTimeInterval) {
        guard case .play(let voice) = motion else { return }
        let elapsed = last.map { time - $0 } ?? 1.0 / 60
        last = time
        cast.step(Float(elapsed), still: false, level: voice())
    }
}

private final class PracticeFrames: NSObject, SCNSceneRendererDelegate {
    let sceneID: ObjectIdentifier
    let record: @Sendable () -> Void

    init(scene: SCNScene, record: @escaping @Sendable () -> Void) {
        sceneID = ObjectIdentifier(scene)
        self.record = record
    }

    func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        if ObjectIdentifier(scene) == sceneID { record() }
    }
}

@MainActor
final class PracticeCanvas: SCNView, SCNSceneRendererDelegate {
    private var frames: PracticeFrames?
    private(set) var playback: PracticePlayback?
    private var stageLink: CADisplayLink?
    private var motion = Rehearsal.Motion.rest

    init() {
        super.init(frame: .zero, options: nil)
        autoenablesDefaultLighting = false
        allowsCameraControl = false
        antialiasingMode = .multisampling4X
        rendersContinuously = false
        isPlaying = false
        #if os(macOS)
        setAccessibilityElement(false)
        NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged(_:)),
                                               name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        #else
        isUserInteractionEnabled = false
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("PracticeCanvas is made in code") }

    deinit { stageLink?.invalidate() }

    func show(_ rehearsal: Rehearsal) {
        motion = rehearsal.motion
        frames = rehearsal.onRender.map { PracticeFrames(scene: rehearsal.cast.scene, record: $0) }
        if rehearsal.cast !== playback?.cast {
            stop()
            playback = PracticePlayback(rehearsal.cast)
            rehearsal.cast.fit(bounds.size)
            delegate = rehearsal.cast.hasFrame ? nil : self
            scene = rehearsal.cast.scene
            pointOfView = rehearsal.cast.camera
        }
        visibilityChanged()
    }

    nonisolated func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        let rendered = ObjectIdentifier(scene)
        Task { @MainActor [weak self] in
            guard let self, let cast = self.playback?.cast, ObjectIdentifier(cast.scene) == rendered else { return }
            self.delegate = self.stageLink == nil ? nil : self.frames
            cast.didRender()
        }
    }

    func dismantle() {
        stop()
        delegate = nil
        frames = nil
        motion = .rest
        playback = nil
        pointOfView = nil
        scene = nil
    }

    private func visibilityChanged() {
        if case .hold = motion { return stop(holding: true) }
        guard case .play(let voice) = motion, let playback,
              let window, !isHidden, !bounds.isEmpty else { return stop() }
        #if os(macOS)
        guard window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else { return stop() }
        #else
        guard convert(bounds, to: window).intersects(window.bounds) else { return stop() }
        #endif
        playback.play(voice)
        if playback.cast.hasFrame { delegate = frames }
        guard stageLink == nil else { return }
        #if os(macOS)
        let link = displayLink(target: playback, selector: #selector(PracticePlayback.tick(_:)))
        #else
        let link = CADisplayLink(target: playback, selector: #selector(PracticePlayback.tick(_:)))
        #endif
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        stageLink = link
    }

    private func stop(holding: Bool = false) {
        stageLink?.invalidate()
        stageLink = nil
        if playback?.cast.hasFrame == true { delegate = nil }
        playback?.pause(holding: holding)
    }

    #if os(macOS)
    @objc private func occlusionChanged(_ notification: Notification) {
        if notification.object as? NSWindow === window { visibilityChanged() }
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
        guard bounds.width >= 1, bounds.height >= 1 else { return }
        playback?.cast.fit(bounds.size)
        visibilityChanged()
    }
    #else
    override var isHidden: Bool {
        didSet { visibilityChanged() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        visibilityChanged()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width >= 1, bounds.height >= 1 else { return }
        playback?.cast.fit(bounds.size)
        visibilityChanged()
    }
    #endif
}
#endif
