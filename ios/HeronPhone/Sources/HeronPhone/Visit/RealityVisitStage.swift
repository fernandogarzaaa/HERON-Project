#if os(iOS) && canImport(RealityKit)
import Combine
import HeronAvatar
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
    var tapped: () -> Void = {}

    func makeUIView(context: Context) -> RealityVisitCanvas {
        RealityVisitCanvas(visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing, sheet: sheet, tapped: tapped)
    }

    func updateUIView(_ view: RealityVisitCanvas, context: Context) {
        view.show(visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing, sheet: sheet)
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
        view.environment.background = .color(UIColor(red: 0.62, green: 0.78, blue: 0.92, alpha: 1))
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

    func show(visit: VisitPlace, wardrobe: StageWardrobe, night: Bool, still: Bool, typing: Bool, sheet: Bool) {
        let changed = visit != self.visit || wardrobe != self.wardrobe || night != self.night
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

    private func rebuild() {
        root.children.removeAll()
        motes.removeAll()
        root.addChild(VisitLighting.rig())
        switch visit.kind {
        case .lake:
            break
        case .office:
            root.addChild(RealityOffice.room(style: visit.id, night: night))
        case .outdoor:
            if let floor = VisitCatalog.outdoor(visit.id) { root.addChild(RealityOutdoors.floor(floor, night: night)) }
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
        snapCamera()
    }

    private func tick(_ dt: Float) {
        acting.tick(dt: dt)
        let target = VisitLighting.camera(visit: visit, typing: typing, sheet: sheet, closeUp: closeUp)
        let k = min(1, dt * 4.2)
        eye += (target.eye - eye) * k
        aim += (target.aim - aim) * k
        camera.look(at: aim, from: eye, relativeTo: nil)
        if let lens = camera as? PerspectiveCamera { lens.camera.fieldOfViewInDegrees = target.fov }
        for (i, mote) in motes.enumerated() {
            mote.position.y += dt * (0.04 + Float(i % 5) * 0.01)
            if mote.position.y > 2.4 { mote.position.y = 0.3 }
        }
        if let plane = root.findEntity(named: "paper_airplane") {
            plane.position.y = 1.12 + sin(Float(Date().timeIntervalSinceReferenceDate) * 1.6) * 0.035
            plane.orientation = simd_quatf(angle: sin(Float(Date().timeIntervalSinceReferenceDate)) * 0.12, axis: SIMD3(0, 1, 0))
        }
        visitSteam(root, dt: dt)
    }

    private func visitSteam(_ entity: Entity, dt: Float) {
        if entity.name == "steam" {
            entity.position.y += dt * 0.035
            if entity.position.y > 0.95 { entity.position.y = 0.86 }
        }
        for child in entity.children { visitSteam(child, dt: dt) }
    }

    private func snapCamera() {
        let target = VisitLighting.camera(visit: visit, typing: typing, sheet: sheet, closeUp: closeUp)
        (eye, aim) = (target.eye, target.aim)
        camera.look(at: aim, from: eye, relativeTo: nil)
    }

    private func addMotes() {
        for i in 0..<18 {
            let mote = ModelEntity(
                mesh: .generateSphere(radius: 0.008),
                materials: [UnlitMaterial(color: UIColor(red: 1, green: 0.9, blue: 0.55, alpha: 0.55))]
            )
            mote.position = SIMD3(Float(i % 6) * 0.35 - 0.8, 0.4 + Float(i) * 0.08, 1.2 + Float(i % 4) * 0.2)
            root.addChild(mote)
            motes.append(mote)
        }
    }

    private func burst() {
        for i in 0..<8 {
            let puff = ModelEntity(mesh: .generateSphere(radius: 0.02), materials: [UnlitMaterial(color: UIColor(red: 1, green: 0.86, blue: 0.45, alpha: 0.8))])
            puff.position = figure.position + SIMD3(Float(i) * 0.04 - 0.14, 0.2, 0.1)
            root.addChild(puff)
        }
    }

    @objc private func onTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: view)
        let nx = Float(point.x / max(view.bounds.width, 1) * 2 - 1)
        let ny = Float(1 - point.y / max(view.bounds.height, 1) * 2)
        acting.lookToward(SIMD2(nx, ny))
        if let hit = view.entity(at: point), hit.name.contains("heron") || hit.parent?.name.contains("heron") == true {
            closeUp = true
            acting.celebrate()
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
