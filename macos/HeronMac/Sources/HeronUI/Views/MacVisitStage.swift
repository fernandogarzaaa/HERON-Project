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
    var feedTick = 0
    var treat: VisitTreat?
    var weather: String? = nil
    var speechLevel: () -> Float = { 0 }
    var onProp: (OfficePropAction) -> Void = { _ in }

    func makeNSView(context: Context) -> MacVisitCanvas {
        let canvas = MacVisitCanvas(visit: visit, wardrobe: wardrobe, still: still)
        canvas.onProp = onProp
        canvas.speechLevel = speechLevel
        return canvas
    }

    func updateNSView(_ view: MacVisitCanvas, context: Context) {
        view.onProp = onProp
        view.speechLevel = speechLevel
        view.show(visit: visit, wardrobe: wardrobe, still: still, weather: weather)
        view.serve(treat: treat, tick: feedTick)
    }
}

final class MacVisitCanvas: NSView {
    private let view = ARView(frame: .zero)
    private var visit = VisitPlace.lake
    private var wardrobe = StageWardrobe()
    private var still = false
    private var weather: String?
    private var smoother = LipSyncSmoother()
    var onProp: (OfficePropAction) -> Void = { _ in }
    var speechLevel: () -> Float = { 0 }
    private let root = AnchorEntity(world: .zero)
    private var figure = Entity()
    private var camera = Entity()
    private let acting = VisitActing()
    private var update: Cancellable?
    private var fedTick = 0
    private var snack: Entity?
    private var sparkles: [(entity: ModelEntity, age: Float)] = []
    private var snackAge: Float = 0
    private var motes: [ModelEntity] = []
    private var air = PlaceAtmosphere.goldenFallback

    init(visit: VisitPlace, wardrobe: StageWardrobe, still: Bool) {
        super.init(frame: .zero)
        (self.visit, self.wardrobe, self.still) = (visit, wardrobe, still)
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

    func show(visit: VisitPlace, wardrobe: StageWardrobe, still: Bool, weather: String?) {
        let next = PlaceAtmosphere.live(weather: weather)
        let changed = visit != self.visit || wardrobe != self.wardrobe || next != air || still != self.still
        (self.visit, self.wardrobe, self.still, self.weather) = (visit, wardrobe, still, weather)
        acting.still = still
        if changed { rebuild() }
    }

    /// The ARView fills this canvas, so clicks must land here before prop hit-testing can run.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === view ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        let point = view.convert(event.locationInWindow, from: nil)
        if let hit = view.entity(at: point) {
            var names: [String] = []
            var node: Entity? = hit
            while let here = node {
                names.append(here.name)
                node = here.parent
            }
            if let action = OfficePropShortcut.action(along: names) {
                onProp(action)
                return
            }
        }
        super.mouseDown(with: event)
    }

    func serve(treat: VisitTreat?, tick: Int) {
        guard tick != fedTick, let treat else { return }
        fedTick = tick
        snack?.removeFromParent()
        let color: VisitTint = switch treat {
        case .goldenFish: VisitPaint.rgb(0.94, 0.76, 0.28)
        case .espressoBean: VisitPaint.rgb(0.32, 0.20, 0.12)
        case .berryTart: VisitPaint.rgb(0.72, 0.22, 0.34)
        case .warmCroissant: VisitPaint.rgb(0.86, 0.64, 0.32)
        }
        let mesh: MeshResource = treat == .espressoBean ? .generateSphere(radius: 0.035) : .generateBox(size: SIMD3(0.10, 0.04, 0.06))
        let prop = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: color)])
        prop.position = figure.position + SIMD3(0.02, 0.42, 0.38)
        root.addChild(prop)
        snack = prop
        snackAge = 0
        acting.eatTreat()
        if !still { sparkle() }
        acting.lookCurious()
    }

    private func tick(_ dt: Float) {
        let dt = min(max(dt, 0), 0.05)
        smoother.step(level: speechLevel(), dt: dt)
        VisitVoice.setVoiceAmplitude(smoother.open)
        acting.tick(dt: dt)
        if let snack {
            snackAge += dt
            snack.position.y += dt * 0.01
            if snackAge > 1.4 || snack.position.y > figure.position.y + 0.72 {
                snack.removeFromParent()
                self.snack = nil
            }
        }
        for i in sparkles.indices {
            sparkles[i].age += dt
            sparkles[i].entity.position.y += dt * 0.18
            sparkles[i].entity.scale = SIMD3(repeating: max(0.05, 1 - sparkles[i].age / 0.9))
        }
        sparkles.removeAll { puff in
            guard puff.age >= 0.9 else { return false }
            puff.entity.removeFromParent()
            return true
        }
        if !still { driftMotes(dt) }
    }

    private func rebuild() {
        sparkles.removeAll()
        motes.removeAll()
        snack = nil
        root.children.removeAll()
        air = PlaceAtmosphere.live(weather: weather)
        view.environment.background = .color(VisitPaint.rgb(CGFloat(air.sky.r), CGFloat(air.sky.g), CGFloat(air.sky.b)))
        root.addChild(VisitLighting.rig())
        root.addChild(atmosphereLights(air))
        switch visit.kind {
        case .lake:
            break
        case .office:
            root.addChild(RealityOffice.room(style: visit.id, night: air.isNight))
        case .outdoor:
            if let floor = VisitCatalog.outdoor(visit.id) { root.addChild(RealityOutdoors.floor(floor, night: air.isNight)) }
        }
        figure = RealityFigure.make(wardrobe)
        figure.position = visit.kind == .office ? SIMD3(0.02, 0.10, 1.28) : SIMD3(0, 0, 0.35)
        root.addChild(figure)
        acting.bind(figure)
        acting.still = still
        camera = PerspectiveCamera()
        root.addChild(camera)
        let shot = VisitLighting.camera(visit: visit.usesReality ? visit : VisitPlace(kind: .office, id: "lakeside"), typing: false, sheet: false, closeUp: false)
        camera.look(at: shot.aim, from: shot.eye, relativeTo: nil)
        addMotes()
    }

    private func atmosphereLights(_ air: PlaceAtmosphere) -> Entity {
        let group = Entity()
        group.name = "living-lights"
        let key = DirectionalLight()
        key.light.intensity = Float(air.keyIntensity)
        key.light.color = VisitPaint.rgb(CGFloat(air.key.r), CGFloat(air.key.g), CGFloat(air.key.b))
        key.look(at: SIMD3(0, 0.8, 1.2), from: SIMD3(3.2, air.isNight ? 2.4 : 5.4, 4.6), relativeTo: nil)
        group.addChild(key)
        let fill = DirectionalLight()
        fill.light.intensity = Float(air.fillIntensity)
        fill.light.color = VisitPaint.rgb(CGFloat(air.fill.r), CGFloat(air.fill.g), CGFloat(air.fill.b))
        fill.look(at: SIMD3(0, 1, 1.4), from: SIMD3(-3.0, 2.2, 2.0), relativeTo: nil)
        group.addChild(fill)
        let rim = DirectionalLight()
        rim.light.intensity = Float(air.rimIntensity)
        rim.light.color = VisitPaint.rgb(CGFloat(air.rim.r), CGFloat(air.rim.g), CGFloat(air.rim.b))
        rim.look(at: SIMD3(0, 0.9, 1.2), from: SIMD3(-2.2, 2.6, -1.5), relativeTo: nil)
        group.addChild(rim)
        return group
    }

    private func addMotes() {
        guard !still, air.particles != .none else { return }
        let rain = air.particles == .rain
        for i in 0..<(rain ? 28 : 16) {
            let mote = ModelEntity(
                mesh: rain ? .generateBox(size: SIMD3(0.006, 0.05, 0.006)) : .generateSphere(radius: 0.008),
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

    private func sparkle() {
        for i in 0..<10 {
            let puff = ModelEntity(mesh: .generateSphere(radius: 0.014), materials: [UnlitMaterial(color: VisitPaint.rgb(1, 0.86, 0.45))])
            puff.position = figure.position + SIMD3(Float(i) * 0.035 - 0.16, 0.55, 0.22)
            puff.name = "sparkle"
            root.addChild(puff)
            sparkles.append((puff, 0))
        }
    }
}
#endif
