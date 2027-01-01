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
    /// The other agents, who stand around the main one.
    var guests: [VisitGuest] = []
    var onGuest: (String) -> Void = { _ in }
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
        canvas.onGuest = onGuest
        canvas.seat(guests)
        return canvas
    }

    func updateNSView(_ view: MacVisitCanvas, context: Context) {
        view.onProp = onProp
        view.speechLevel = sampledSpeech
        view.show(visit: visit, wardrobe: wardrobe, still: still, weather: weather)
        view.onGuest = onGuest
        view.seat(guests)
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
    private let mates = VisitMates()
    var onGuest: (String) -> Void = { _ in }
    private var update: Cancellable?
    private var fedTick = 0
    private var props = VisitProps()
    private var motes: [ModelEntity] = []
    private var air = PlaceAtmosphere.goldenFallback
    /// The outdoor floor's node and the real place behind it, where there is one. Until the first picture of the
    /// place is ready, `holder` is the floor as it was and `shown` is false.
    private var outside: (holder: Entity, match: MacVisitPlace.Match, id: String, rig: Entity, shown: Bool)?
    /// Makes the picture for the current shot.
    private var placing: Task<Void, Never>?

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
        placing?.cancel()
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
        mates.reduceMotion(still)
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
        let hit = view.entity(at: point)
        if let guest = mates.who(hit) { return onGuest(guest) }
        let selected = acting.isFigure(hit)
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

    /// The camera steps back once there is someone to make room for.
    func seat(_ next: [VisitGuest]) {
        let wasAlone = mates.guests.isEmpty
        mates.seat(next)
        if wasAlone != next.isEmpty { aimCamera() }
    }

    func tick(_ deltaTime: Float) {
        let dt = props.advance(deltaTime, still: still)
        mates.tick(dt)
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
        placing?.cancel()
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
        mates.move(to: root, kind: visit.kind, still: still)
        camera = PerspectiveCamera()
        root.addChild(camera)
        closeUp = false
        aimCamera()
        addMotes()
    }

    private func aimCamera() {
        let shot = VisitLighting.camera(visit: visit.usesReality ? visit : VisitPlace(kind: .office, id: "lakeside"), typing: false, sheet: false, closeUp: closeUp,
                                         crowd: mates.guests.isEmpty ? .alone : .everyone)
        if let lens = camera as? PerspectiveCamera { lens.camera.fieldOfViewInDegrees = shot.fov }
        camera.look(at: shot.aim, from: shot.eye, relativeTo: nil)
        showPlace(eye: shot.eye, aim: shot.aim, fov: shot.fov)
    }

    /// A real 3D place for the floor. The floor as it was stands until the place's picture is ready, and stays where
    /// the place can't be drawn.
    private func goOutside(_ floor: OutdoorFloor, rig: Entity) {
        let plain = RealityOutdoors.floor(floor, night: air.isNight)
        root.addChild(plain)
        guard let match = MacVisitPlace.match(floor.id),
              MacVisitPlace.canDraw(match, hour: MacVisitPlace.hour(air)) else { return }
        outside = (plain, match, floor.id, rig, false)
    }

    /// The picture belongs to one shot, so the close-up gets its own. The last one stays up while it is made.
    private func showPlace(eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) {
        placing?.cancel()
        guard let match = outside?.match else { return }
        let hour = MacVisitPlace.hour(air)
        if let ready = MacVisitPlace.known(match, hour: hour, eye: eye, aim: aim, fov: fov) {
            hang(ready, eye: eye, aim: aim, fov: fov)
            return
        }
        placing = Task { [weak self] in
            let made = await MacVisitPlace.make(match, hour: hour, eye: eye, aim: aim, fov: fov)
            // The visit may have moved on meanwhile.
            guard !Task.isCancelled, let made else { return }
            self?.hang(made, eye: eye, aim: aim, fov: fov)
        }
    }

    private func hang(_ picture: MacVisitPlace.Picture, eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) {
        guard var place = outside,
              let plate = MacVisitPlace.plate(picture, eye: eye, aim: aim, fov: fov,
                                              dull: air.weather == .overcast || air.weather == .rain) else { return }
        if !place.shown {
            let holder = Entity()
            holder.name = "outdoor:" + place.id
            place.holder.removeFromParent()
            root.addChild(holder)
            (place.holder, place.shown) = (holder, true)
            outside = place
            tint(place.rig, for: place.match)
        }
        let name = "place:" + place.match.scene
        place.holder.findEntity(named: name)?.removeFromParent()
        plate.name = name
        place.holder.addChild(plate)
    }

    /// Heron takes the colour of the place's sun and sky, so the two are one picture.
    private func tint(_ rig: Entity, for match: MacVisitPlace.Match) {
        let hour = MacVisitPlace.hour(air)
        guard let light = PlaceScenery.light(match.scene, hour: hour, colors: MacVisitPlace.colors(match.scene, hour: hour)) else { return }
        let lamps = rig.children.compactMap { $0 as? DirectionalLight }
        lamps.first?.light.color = light.sun
        lamps.last?.light.color = light.rim
    }

    /// Returns once the picture for the current shot is up, for tests.
    func placeShown() async {
        await placing?.value
    }

    private func addMotes() {
        guard !still, air.particles != .none else { return }
        let rain = air.particles == .rain
        for i in 0..<(rain ? 28 : 16) {
            let mote = ModelEntity(
                mesh: rain ? .generateBox(size: SIMD3(0.006, 0.05, 0.006)) : VisitParticles.mote,
                materials: [UnlitMaterial(color: rain ? VisitPaint.rgb(0.72, 0.80, 0.90) : VisitPaint.rgb(1, 0.9, 0.55))]
            )
            let across: Float = Float(i % 6) * Float(0.35)
            let rise: Float = Float(i) * Float(0.08)
            let depth: Float = Float(i % 4) * Float(0.2)
            let x: Float = across - Float(0.8)
            let y: Float = Float(0.4) + rise
            let z: Float = Float(1.2) + depth
            mote.position = SIMD3<Float>(x, y, z)
            mote.name = rain ? "rain" : "mote"
            root.addChild(mote)
            motes.append(mote)
        }
    }

    private func driftMotes(_ dt: Float) {
        let rain = air.particles == .rain
        for (i, mote) in motes.enumerated() {
            if rain {
                let extra: Float = Float(i % 5) * Float(0.08)
                let speed: Float = Float(0.55) + extra
                mote.position.y -= dt * speed
                if mote.position.y < 0.2 { mote.position.y = 2.3 }
            } else {
                let extra: Float = Float(i % 5) * Float(0.01)
                let speed: Float = Float(0.04) + extra
                mote.position.y += dt * speed
                if mote.position.y > 2.4 { mote.position.y = 0.3 }
            }
        }
    }
}
#endif
