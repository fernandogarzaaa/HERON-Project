#if os(iOS) && canImport(RealityKit)
import Combine
import HeronAvatar
import HeronPlaces
import RealityKit
import simd
import SwiftUI
import UIKit

/// The RealityKit stage for Mobile Office rooms and outdoor floors. The lake keeps its SceneKit world.
struct RealityVisitStage: UIViewRepresentable {
    let visit: VisitPlace
    let wardrobe: StageWardrobe
    let night: Bool
    let still: Bool
    var meter: StageIntervals? = nil
    var typing = false
    var sheet = false
    /// A call is on the whole screen: the camera frames the face above the call's card and keys.
    var call = false
    var feedTick = 0
    var treat: VisitTreat?
    var weather: String? = nil
    var speechLevel: () -> Float = { 0 }
    var tapped: () -> Void = {}
    var onProp: (OfficePropAction) -> Void = { _ in }

    func makeUIView(context: Context) -> RealityVisitCanvas {
        let canvas = RealityVisitCanvas(
            visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing,
            sheet: sheet, weather: weather, initialFeed: feedTick, meter: meter, tapped: tapped
        )
        canvas.onProp = onProp
        canvas.speechLevel = speechLevel
        canvas.inCall = call
        return canvas
    }

    func updateUIView(_ view: RealityVisitCanvas, context: Context) {
        view.onProp = onProp
        view.speechLevel = speechLevel
        view.measure(with: meter)
        view.show(visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing, sheet: sheet, weather: weather)
        view.inCall = call
        view.serve(treat: treat, tick: feedTick)
        view.tapped = tapped
    }
}

/// Holds the ARView, the studio lights and the scene that Travel rebuilds.
final class RealityVisitCanvas: UIView {
    private let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
    private var visit = VisitPlace.lake
    private var wardrobe = StageWardrobe()
    private var night = false
    private var still = false
    private var typing = false
    private var sheet = false
    var tapped: () -> Void
    var onProp: (OfficePropAction) -> Void = { _ in }
    var speechLevel: () -> Float = { 0 }
    private var smoother = LipSyncSmoother()
    private var air = PlaceAtmosphere.goldenFallback
    private let root = AnchorEntity(world: .zero)
    private var figure = Entity()
    private var camera = Entity()
    private let post = VisitPostProcess()
    private var meter: StageIntervals?
    private let acting = VisitActing()
    private var update: Cancellable?
    private var eye = SIMD3<Float>(0.72, 1.78, 6.45)
    private var aim = SIMD3<Float>(0.12, 0.74, 1.40)
    private var closeUp = false
    /// A full-screen call. The shot changes with it; under Reduce Motion at once.
    var inCall = false
    private var motes: [ModelEntity] = []
    private var fedTick = 0
    private var props = VisitProps()

    init(
        visit: VisitPlace, wardrobe: StageWardrobe, night: Bool, still: Bool, typing: Bool,
        sheet: Bool, weather: String? = nil, initialFeed: Int = 0, meter: StageIntervals? = nil, tapped: @escaping () -> Void
    ) {
        self.tapped = tapped
        super.init(frame: .zero)
        fedTick = initialFeed
        (self.visit, self.wardrobe, self.night, self.still, self.typing, self.sheet) = (visit, wardrobe, night, still, typing, sheet)
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        air = PlaceAtmosphere.live(weather: weather)
        view.scene.addAnchor(root)
        VisitShaders.prepare()
        view.renderCallbacks.prepareWithDevice = { [weak self] device in self?.post.prepare(device) }
        measure(with: meter)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(onTap(_:))))
        rebuild()
        update = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            self?.tick(Float(event.deltaTime))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("RealityVisitCanvas is made in code") }

    func measure(with meter: StageIntervals?) {
        guard self.meter !== meter || view.renderCallbacks.postProcess == nil else { return }
        self.meter = meter
        view.renderCallbacks.postProcess = { [weak self] context in
            guard let self else { return }
            self.post.render(context)
            meter?.frame()
        }
    }

    func show(visit: VisitPlace, wardrobe: StageWardrobe, night: Bool, still: Bool, typing: Bool, sheet: Bool, weather: String? = nil) {
        let next = PlaceAtmosphere.live(weather: weather)
        let sceneChanged = visit != self.visit || night != self.night || next != air
        let motionChanged = still != self.still
        air = next
        let dressed = wardrobe != self.wardrobe
        (self.visit, self.wardrobe, self.night, self.still, self.typing, self.sheet) = (visit, wardrobe, night, still, typing, sheet)
        acting.typing = typing
        acting.reduceMotion(still)
        if sceneChanged {
            rebuild()
        } else if dressed {
            replaceFigure()
        } else if motionChanged {
            updateBreathing()
        }
        if motionChanged, !sceneChanged {
            if still {
                props.clearSparkles()
                for mote in motes { mote.removeFromParent() }
                motes.removeAll()
            } else {
                addMotes()
            }
        }
        if dressed, !still, figure.isEnabled {
            acting.celebrate()
            props.celebrateOutfit(at: figure.position, in: root)
        }
    }

    func serve(treat: VisitTreat?, tick: Int) {
        guard tick > fedTick, let treat else { return }
        fedTick = tick
        props.serve(treat, at: figure.position, in: root, still: still)
        guard !still else { return }
        acting.eatTreat()
        acting.lookCurious()
    }

    private func replaceFigure() {
        let previous = figure
        figure = acting.makeFigure(wardrobe)
        if previous.parent != nil {
            figure.isEnabled = previous.isEnabled
            previous.removeFromParent()
        }
        root.addChild(figure)
        acting.place(figure, in: visit)
        acting.typing = typing
        acting.reduceMotion(still)
        updateBreathing()
    }

    private func updateBreathing() {
        if still {
            figure.components.remove(BreathingComponent.self)
        } else {
            figure.components.set(BreathingComponent())
        }
    }

    private func rebuild() {
        root.children.removeAll()
        motes.removeAll()
        VisitLighting.present(view, air: air)
        root.addChild(VisitLighting.rig(air))
        switch visit.kind {
        case .lake:
            break
        case .office:
            root.addChild(RealityOffice.interactiveRoom(style: visit.id, night: night || air.isNight))
        case .outdoor:
            if let floor = VisitCatalog.outdoor(visit.id) { root.addChild(RealityOutdoors.floor(floor, night: night || air.isNight)) }
        }
        props = VisitProps(in: root)
        replaceFigure()
        camera = PerspectiveCamera()
        root.addChild(camera)
        addMotes()
        snapCamera()
    }

    func tick(_ deltaTime: Float) {
        let dt = props.advance(deltaTime, still: still)
        let level = speechLevel()
        smoother.step(level: level, dt: dt)
        acting.tick(dt: dt, voice: smoother.open)
        let target = VisitLighting.camera(visit: visit, typing: typing, sheet: sheet, closeUp: closeUp, call: inCall)
        let k = min(1, dt * 4.2)
        let nextEye = still ? target.eye : eye + (target.eye - eye) * k
        let nextAim = still ? target.aim : aim + (target.aim - aim) * k
        if nextEye != eye || nextAim != aim {
            (eye, aim) = (nextEye, nextAim)
            camera.look(at: aim, from: eye, relativeTo: nil)
        }
        if let lens = camera as? PerspectiveCamera, lens.camera.fieldOfViewInDegrees != target.fov {
            lens.camera.fieldOfViewInDegrees = target.fov
        }
        let rain = air.particles == .rain
        if !still {
            for (i, mote) in motes.enumerated() {
                if rain {
                    mote.position.y -= dt * (0.55 + Float(i % 5) * 0.08)
                    if mote.position.y < 0.2 { mote.position.y = 2.3 }
                } else {
                    mote.position.y += dt * (0.04 + Float(i % 5) * 0.01)
                    if mote.position.y > 2.4 { mote.position.y = 0.3 }
                }
            }
        }
    }

    private func snapCamera() {
        let target = VisitLighting.camera(visit: visit, typing: typing, sheet: sheet, closeUp: closeUp, call: inCall)
        (eye, aim) = (target.eye, target.aim)
        camera.look(at: aim, from: eye, relativeTo: nil)
        if let lens = camera as? PerspectiveCamera { lens.camera.fieldOfViewInDegrees = target.fov }
    }

    private func addMotes() {
        guard !still, air.particles != .none else { return }
        let rain = air.particles == .rain
        for i in 0..<(rain ? 28 : 18) {
            let mote = ModelEntity(
                mesh: rain ? .generateBox(size: SIMD3(0.006, 0.05, 0.006)) : VisitParticles.mote,
                materials: [UnlitMaterial(color: rain ? UIColor(red: 0.72, green: 0.80, blue: 0.90, alpha: 0.7) : UIColor(red: 1, green: 0.9, blue: 0.55, alpha: 0.55))]
            )
            mote.position = SIMD3(Float(i % 6) * 0.35 - 0.8, 0.4 + Float(i) * 0.08, 1.2 + Float(i % 4) * 0.2)
            mote.name = rain ? "rain" : "mote"
            root.addChild(mote)
            motes.append(mote)
        }
    }

    @objc private func onTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: view)
        let nx = Float(point.x / max(view.bounds.width, 1) * 2 - 1)
        let ny = Float(1 - point.y / max(view.bounds.height, 1) * 2)
        acting.lookToward(SIMD2(nx, ny))
        if visit.kind == .office, let action = RealityOffice.propAction(in: view.scene, along: view.ray(through: point)) {
            onProp(action)
            return
        }
        if acting.isFigure(view.entity(at: point)) {
            closeUp.toggle()
            if !still { acting.celebrate() }
        } else {
            closeUp = false
        }
        tapped()
    }
}

/// A small idle breath so the figure is not frozen. Reduce Motion leaves it still.
struct BreathingComponent: Component {}
#endif
