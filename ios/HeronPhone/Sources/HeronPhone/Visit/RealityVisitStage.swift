#if os(iOS) && canImport(RealityKit)
import Combine
import HeronAvatar
import HeronPlaces
import ImageIO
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
    var typing = false
    var sheet = false
    var feedTick = 0
    var treat: VisitTreat?
    var weather: String? = nil
    var speechLevel: () -> Float = { 0 }
    var tapped: () -> Void = {}
    var onProp: (OfficePropAction) -> Void = { _ in }

    func makeUIView(context: Context) -> RealityVisitCanvas {
        let canvas = RealityVisitCanvas(visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing, sheet: sheet, tapped: tapped)
        canvas.onProp = onProp
        canvas.speechLevel = speechLevel
        return canvas
    }

    func updateUIView(_ view: RealityVisitCanvas, context: Context) {
        view.onProp = onProp
        view.speechLevel = speechLevel
        view.show(visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing, sheet: sheet, weather: weather)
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
    private var weather: String?
    var speechLevel: () -> Float = { 0 }
    private var smoother = LipSyncSmoother()
    private var air = PlaceAtmosphere.goldenFallback
    private let root = AnchorEntity(world: .zero)
    private var figure = Entity()
    private var camera = Entity()
    private let post = VisitPostProcess()
    private let acting = VisitActing()
    private var update: Cancellable?
    private var eye = SIMD3<Float>(0.72, 1.78, 6.45)
    private var aim = SIMD3<Float>(0.12, 0.74, 1.40)
    private var closeUp = false
    private var motes: [ModelEntity] = []
    private var fedTick = 0
    private var snack: Entity?
    private var sparkles: [(entity: ModelEntity, age: Float)] = []
    private var paperAirplane: Entity?
    private var steam: [Entity] = []

    init(visit: VisitPlace, wardrobe: StageWardrobe, night: Bool, still: Bool, typing: Bool, sheet: Bool, tapped: @escaping () -> Void) {
        self.tapped = tapped
        super.init(frame: .zero)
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
        view.environment.background = .color(UIColor(red: CGFloat(air.sky.r), green: CGFloat(air.sky.g), blue: CGFloat(air.sky.b), alpha: 1))
        view.scene.addAnchor(root)
        VisitShaders.prepare()
        view.renderCallbacks.prepareWithDevice = { [weak self] device in self?.post.prepare(device) }
        view.renderCallbacks.postProcess = { [weak self] context in self?.post.render(context) }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(onTap(_:))))
        applyEnvironment()
        rebuild()
        update = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            self?.tick(Float(event.deltaTime))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("RealityVisitCanvas is made in code") }

    func show(visit: VisitPlace, wardrobe: StageWardrobe, night: Bool, still: Bool, typing: Bool, sheet: Bool, weather: String? = nil) {
        let next = PlaceAtmosphere.live(weather: weather)
        let changed = visit != self.visit || wardrobe != self.wardrobe || night != self.night || next != air || still != self.still
        (self.weather, self.air) = (weather, next)
        let framed = typing != self.typing || sheet != self.sheet
        let dressed = wardrobe != self.wardrobe
        (self.visit, self.wardrobe, self.night, self.still, self.typing, self.sheet) = (visit, wardrobe, night, still, typing, sheet)
        acting.typing = typing
        acting.still = still
        if changed { rebuild() }
        if dressed { acting.celebrate(); burst() }
        if framed { /* camera eases in tick */ }
        figure.components[BreathingComponent.self] = still ? nil : BreathingComponent()
    }

    func serve(treat: VisitTreat?, tick: Int) {
        guard tick != fedTick, let treat else { return }
        fedTick = tick
        snack?.removeFromParent()
        let prop = treatProp(treat)
        prop.position = figure.position + SIMD3(0.02, 0.42, 0.38)
        root.addChild(prop)
        snack = prop
        acting.eatTreat()
        if !still { sparkle() }
        acting.lookCurious()
    }

    private func rebuild() {
        root.children.removeAll()
        motes.removeAll()
        sparkles.removeAll()
        snack = nil
        paperAirplane = nil
        steam.removeAll()
        air = PlaceAtmosphere.live(weather: weather)
        view.environment.background = .color(UIColor(red: CGFloat(air.sky.r), green: CGFloat(air.sky.g), blue: CGFloat(air.sky.b), alpha: 1))
        root.addChild(VisitLighting.rig())
        root.addChild(atmosphereLights(air))
        switch visit.kind {
        case .lake:
            break
        case .office:
            root.addChild(RealityOffice.room(style: visit.id, night: night || air.isNight))
        case .outdoor:
            if let floor = VisitCatalog.outdoor(visit.id) { root.addChild(RealityOutdoors.floor(floor, night: night || air.isNight)) }
        }
        figure = RealityFigure.make(wardrobe)
        figure.position = visit.kind == .office ? SIMD3(0.02, 0.10, 1.28) : SIMD3(0, 0, 0.35)
        figure.orientation = simd_quatf(angle: visit.kind == .office ? -0.42 : -0.28, axis: SIMD3(0, 1, 0))
        root.addChild(figure)
        acting.bind(figure)
        acting.typing = typing
        acting.still = still
        camera = PerspectiveCamera()
        root.addChild(camera)
        addMotes()
        if !still { figure.components.set(BreathingComponent()) }
        paperAirplane = root.findEntity(named: "paper_airplane")
        steam = steamEntities(in: root)
        snapCamera()
    }

    private func tick(_ dt: Float) {
        let level = speechLevel()
        smoother.step(level: level, dt: dt)
        VisitVoice.setVoiceAmplitude(smoother.open)
        acting.tick(dt: dt)
        let target = VisitLighting.camera(visit: visit, typing: typing, sheet: sheet, closeUp: closeUp)
        let k = min(1, dt * 4.2)
        eye += (target.eye - eye) * k
        aim += (target.aim - aim) * k
        camera.look(at: aim, from: eye, relativeTo: nil)
        if let lens = camera as? PerspectiveCamera { lens.camera.fieldOfViewInDegrees = target.fov }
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
        if let plane = paperAirplane {
            plane.position.y = 1.12 + sin(Float(Date().timeIntervalSinceReferenceDate) * 1.6) * 0.035
            plane.orientation = simd_quatf(angle: sin(Float(Date().timeIntervalSinceReferenceDate)) * 0.12, axis: SIMD3(0, 1, 0))
        }
        for entity in steam {
            entity.position.y += dt * 0.035
            if entity.position.y > 0.95 { entity.position.y = 0.86 }
        }
        if let snack {
            snack.position.y += dt * 0.01
            if snack.position.y > figure.position.y + 0.72 { snack.removeFromParent(); self.snack = nil }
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
    }

    private func treatProp(_ treat: VisitTreat) -> ModelEntity {
        let color: UIColor = switch treat {
        case .goldenFish: UIColor(red: 0.94, green: 0.76, blue: 0.28, alpha: 1)
        case .espressoBean: UIColor(red: 0.32, green: 0.20, blue: 0.12, alpha: 1)
        case .berryTart: UIColor(red: 0.72, green: 0.22, blue: 0.34, alpha: 1)
        case .warmCroissant: UIColor(red: 0.86, green: 0.64, blue: 0.32, alpha: 1)
        }
        let mesh: MeshResource = treat == .espressoBean ? .generateSphere(radius: 0.035) : .generateBox(size: SIMD3(0.10, 0.04, 0.06))
        let prop = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: color)])
        prop.name = "treat:" + treat.rawValue
        return prop
    }

    private func sparkle() {
        for i in 0..<10 {
            let puff = ModelEntity(mesh: .generateSphere(radius: 0.014), materials: [UnlitMaterial(color: UIColor(red: 1, green: 0.86, blue: 0.45, alpha: 0.9))])
            puff.position = figure.position + SIMD3(Float(i) * 0.035 - 0.16, 0.55 + Float(i % 3) * 0.04, 0.22)
            puff.name = "sparkle"
            root.addChild(puff)
            sparkles.append((puff, 0))
        }
    }

    private func steamEntities(in entity: Entity) -> [Entity] {
        var found: [Entity] = []
        if entity.name == "steam" { found.append(entity) }
        for child in entity.children { found.append(contentsOf: steamEntities(in: child)) }
        return found
    }

    private func snapCamera() {
        let target = VisitLighting.camera(visit: visit, typing: typing, sheet: sheet, closeUp: closeUp)
        (eye, aim) = (target.eye, target.aim)
        camera.look(at: aim, from: eye, relativeTo: nil)
    }

    private func addMotes() {
        guard !still, air.particles != .none else { return }
        let rain = air.particles == .rain
        for i in 0..<(rain ? 28 : 18) {
            let mote = ModelEntity(
                mesh: rain ? .generateBox(size: SIMD3(0.006, 0.05, 0.006)) : .generateSphere(radius: 0.008),
                materials: [UnlitMaterial(color: rain ? UIColor(red: 0.72, green: 0.80, blue: 0.90, alpha: 0.7) : UIColor(red: 1, green: 0.9, blue: 0.55, alpha: 0.55))]
            )
            mote.position = SIMD3(Float(i % 6) * 0.35 - 0.8, 0.4 + Float(i) * 0.08, 1.2 + Float(i % 4) * 0.2)
            mote.name = rain ? "rain" : "mote"
            root.addChild(mote)
            motes.append(mote)
        }
    }

    private func atmosphereLights(_ air: PlaceAtmosphere) -> Entity {
        let group = Entity()
        group.name = "living-lights"
        let key = DirectionalLight()
        key.light.intensity = Float(air.keyIntensity)
        key.light.color = UIColor(red: CGFloat(air.key.r), green: CGFloat(air.key.g), blue: CGFloat(air.key.b), alpha: 1)
        key.look(at: SIMD3(0, 0.8, 1.2), from: SIMD3(3.2, air.isNight ? 2.4 : 5.4, 4.6), relativeTo: nil)
        group.addChild(key)
        let fill = DirectionalLight()
        fill.light.intensity = Float(air.fillIntensity)
        fill.light.color = UIColor(red: CGFloat(air.fill.r), green: CGFloat(air.fill.g), blue: CGFloat(air.fill.b), alpha: 1)
        fill.look(at: SIMD3(0, 1, 1.4), from: SIMD3(-3.0, 2.2, 2.0), relativeTo: nil)
        group.addChild(fill)
        return group
    }

    private func burst() {
        for i in 0..<8 {
            let puff = ModelEntity(mesh: .generateSphere(radius: 0.02), materials: [UnlitMaterial(color: UIColor(red: 1, green: 0.86, blue: 0.45, alpha: 0.8))])
            puff.position = figure.position + SIMD3(Float(i) * 0.04 - 0.14, 0.2, 0.1)
            puff.name = "sparkle"
            root.addChild(puff)
            sparkles.append((puff, 0))
        }
    }

    @objc private func onTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: view)
        let nx = Float(point.x / max(view.bounds.width, 1) * 2 - 1)
        let ny = Float(1 - point.y / max(view.bounds.height, 1) * 2)
        acting.lookToward(SIMD2(nx, ny))
        if let hit = view.entity(at: point) {
            var names: [String] = []
            var node: Entity? = hit
            while let here = node {
                names.append(here.name)
                node = here.parent
            }
            if let action = OfficePropShortcut.action(along: names) {
                onProp(action)
                tapped()
                return
            }
            if hit.name.contains("heron") || hit.parent?.name.contains("heron") == true {
                closeUp = true
                acting.celebrate()
            } else {
                closeUp = sheet
            }
        } else {
            closeUp = sheet
        }
        tapped()
    }

    private func applyEnvironment() {
        if #available(iOS 18.0, *) {
            Task { @MainActor in
                guard let image = Self.hdriImage() else { return }
                if let env = try? await EnvironmentResource(equirectangular: image) {
                    view.environment.lighting.resource = env
                    view.environment.background = .skybox(env)
                }
            }
        }
    }

    private static func hdriImage() -> CGImage? {
        let url = VisitAssets.url("kloofendal_48d_partly_cloudy_puresky_1k.hdr") ?? VisitAssets.url("kloofendal_48d_partly_cloudy_puresky_1k.png")
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

/// A small idle breath so the figure is not frozen. Reduce Motion leaves it still.
struct BreathingComponent: Component {}
#endif
