#if canImport(RealityKit)
import AppKit
import Combine
import HeronAvatar
import HeronPlaces
import HeronVisit
import RealityKit
import SwiftUI

/// The same RealityKit companion the iPhone visit stage draws.
struct MacVisitStage: NSViewRepresentable {
    let visit: VisitPlace
    let wardrobe: StageWardrobe
    let still: Bool
    @Environment(\.scenePhase) private var phase
    var feedTick = 0
    var treat: VisitTreat?
    var weather: String? = nil
    var speechLevel: () -> Float = { 0 }
    var onProp: (OfficePropAction) -> Void = { _ in }

    private var sampledSpeech: () -> Float {
        if still || phase == .background { return { 0 } }
        return speechLevel
    }

    func makeNSView(context: Context) -> MacVisitCanvas {
        let canvas = MacVisitCanvas(visit: visit, wardrobe: wardrobe, still: still, weather: weather, initialFeed: feedTick)
        canvas.onProp = onProp
        canvas.speechLevel = sampledSpeech
        return canvas
    }

    func updateNSView(_ view: MacVisitCanvas, context: Context) {
        view.onProp = onProp
        view.speechLevel = sampledSpeech
        view.show(visit: visit, wardrobe: wardrobe, still: still, weather: weather)
        view.serve(treat: treat, tick: feedTick)
    }
}

final class MacVisitCanvas: NSView {
    private let view = ARView(frame: .zero)
    private var visit = VisitPlace.lake
    private var wardrobe = StageWardrobe()
    private var still = false
    var onProp: (OfficePropAction) -> Void = { _ in }
    var speechLevel: () -> Float = { 0 }
    private let root = AnchorEntity(world: .zero)
    private var figure = Entity()
    private var camera = Entity()
    private var closeUp = false
    private let acting = VisitActing()
    private var update: Cancellable?
    private var fedTick = 0
    private var props = VisitProps()
    private var motes: [ModelEntity] = []
    private var air = PlaceAtmosphere.goldenFallback
    /// The outdoor floor's node and the real place behind it, where there is one.
    private var outside: (holder: Entity, match: MacVisitPlace.Match)?

    init(visit: VisitPlace, wardrobe: StageWardrobe, still: Bool, weather: String? = nil, initialFeed: Int = 0) {
        super.init(frame: .zero)
        fedTick = initialFeed
        (self.visit, self.wardrobe, self.still) = (visit, wardrobe, still)
        air = PlaceAtmosphere.live(weather: weather)
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        view.scene.addAnchor(root)
        VisitShaders.prepare()
        rebuild()
        update = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            self?.tick(Float(event.deltaTime))
        }
    }

    deinit {
        update?.cancel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("MacVisitCanvas is made in code") }

    func show(visit: VisitPlace, wardrobe: StageWardrobe, still: Bool, weather: String? = nil) {
        let next = PlaceAtmosphere.live(weather: weather)
        let dressed = wardrobe != self.wardrobe
        let sceneChanged = visit != self.visit || next != air
        let motionChanged = still != self.still
        (self.visit, self.wardrobe, self.still, air) = (visit, wardrobe, still, next)
        acting.reduceMotion(still)
        if sceneChanged {
            rebuild()
        } else if dressed {
            replaceFigure()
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

    /// The ARView fills this canvas, so clicks must land here before prop hit-testing can run.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === view ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        let point = view.convert(event.locationInWindow, from: nil)
        if visit.kind == .office, let action = RealityOffice.propAction(in: view.scene, along: view.ray(through: point)) {
            onProp(action)
            return
        }
        let selected = acting.isFigure(view.entity(at: point))
        if selected || closeUp {
            closeUp = selected && !closeUp
            aimCamera()
            if selected, !still { acting.celebrate() }
            return
        }
        super.mouseDown(with: event)
    }

    func serve(treat: VisitTreat?, tick: Int) {
        guard tick > fedTick, let treat else { return }
        fedTick = tick
        props.serve(treat, at: figure.position, in: root, still: still)
        guard !still else { return }
        acting.eatTreat()
        acting.lookCurious()
    }

    func tick(_ deltaTime: Float) {
        let dt = props.advance(deltaTime, still: still)
        acting.tick(dt: dt, voice: speechLevel())
        if !still { driftMotes(dt) }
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
        acting.reduceMotion(still)
    }

    private func rebuild() {
        motes.removeAll()
        root.children.removeAll()
        VisitLighting.present(view, air: air)
        outside = nil
        let rig = VisitLighting.rig(air)
        root.addChild(rig)
        switch visit.kind {
        case .lake:
            break
        case .office:
            root.addChild(RealityOffice.interactiveRoom(style: visit.id, night: air.isNight))
        case .outdoor:
            if let floor = VisitCatalog.outdoor(visit.id) { goOutside(floor, rig: rig) }
        }
        props = VisitProps(in: root)
        replaceFigure()
        camera = PerspectiveCamera()
        root.addChild(camera)
        closeUp = false
        aimCamera()
        addMotes()
    }

    private func aimCamera() {
        let shot = VisitLighting.camera(visit: visit.usesReality ? visit : VisitPlace(kind: .office, id: "lakeside"), typing: false, sheet: false, closeUp: closeUp)
        if let lens = camera as? PerspectiveCamera { lens.camera.fieldOfViewInDegrees = shot.fov }
        camera.look(at: shot.aim, from: shot.eye, relativeTo: nil)
        showPlace(eye: shot.eye, aim: shot.aim, fov: shot.fov)
    }

    /// The floor, with a real 3D place round it or behind it. Where the place can't be drawn, the floor is as it was.
    private func goOutside(_ floor: OutdoorFloor, rig: Entity) {
        let shot = VisitLighting.camera(visit: visit, typing: false, sheet: false, closeUp: false)
        let hour = MacVisitPlace.hour(air)
        guard let match = MacVisitPlace.match(floor.id),
              MacVisitPlace.picture(match.scene, hour: hour, eye: shot.eye, aim: shot.aim, fov: shot.fov) != nil else {
            root.addChild(RealityOutdoors.floor(floor, night: air.isNight))
            return
        }
        let holder: Entity
        if match.standsOnIt {
            holder = Entity()
            holder.name = "outdoor:" + floor.id
        } else {
            holder = RealityOutdoors.floor(floor, night: air.isNight)
            // The painted sky and hills would hide the place.
            let painted = ["sky", "high-cloud", "sun", "moon", "ridge-0", "ridge-1", "ridge-2", "shore-grove", "shore-frost"]
            for part in Array(holder.children) where painted.contains(part.name) { part.removeFromParent() }
        }
        root.addChild(holder)
        outside = (holder, match)
        // Heron takes the colour of the place's sun and sky, so the two are one picture.
        if let light = PlaceScenery.light(match.scene, hour: hour, colors: MacVisitPlace.colors(match.scene, hour: hour)) {
            let lamps = rig.children.compactMap { $0 as? DirectionalLight }
            lamps.first?.light.color = light.sun
            lamps.last?.light.color = light.rim
        }
    }

    /// The picture belongs to one shot, so the close-up gets its own.
    private func showPlace(eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) {
        guard let outside,
              let image = MacVisitPlace.picture(outside.match.scene, hour: MacVisitPlace.hour(air), eye: eye, aim: aim, fov: fov),
              let plate = MacVisitPlace.plate(image, eye: eye, aim: aim, fov: fov,
                                              dull: air.weather == .overcast || air.weather == .rain) else { return }
        let name = "place:" + outside.match.scene
        outside.holder.findEntity(named: name)?.removeFromParent()
        plate.name = name
        outside.holder.addChild(plate)
    }

    private func addMotes() {
        guard !still, air.particles != .none else { return }
        let rain = air.particles == .rain
        for i in 0..<(rain ? 28 : 16) {
            let mote = ModelEntity(
                mesh: rain ? .generateBox(size: SIMD3(0.006, 0.05, 0.006)) : VisitParticles.mote,
                materials: [UnlitMaterial(color: rain ? VisitPaint.rgb(0.72, 0.80, 0.90) : VisitPaint.rgb(1, 0.9, 0.55))]
            )
            mote.position = SIMD3(Float(i % 6) * 0.35 - 0.8, 0.4 + Float(i) * 0.08, 1.2 + Float(i % 4) * 0.2)
            mote.name = rain ? "rain" : "mote"
            root.addChild(mote)
            motes.append(mote)
        }
    }

    private func driftMotes(_ dt: Float) {
        let rain = air.particles == .rain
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
#endif
