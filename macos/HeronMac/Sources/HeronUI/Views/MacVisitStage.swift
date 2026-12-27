#if canImport(RealityKit)
import AppKit
import Combine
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
    var practiceVoice: (() -> Float)? = nil

    func makeNSView(context: Context) -> MacVisitCanvas {
        MacVisitCanvas(visit: visit, wardrobe: wardrobe, still: still, practiceVoice: practiceVoice)
    }

    func updateNSView(_ view: MacVisitCanvas, context: Context) {
        view.show(visit: visit, wardrobe: wardrobe, still: still, practiceVoice: practiceVoice)
        view.serve(treat: treat, tick: feedTick)
    }
}

final class MacVisitCanvas: NSView {
    private let view = ARView(frame: .zero)
    private var visit = VisitPlace.lake
    private var wardrobe = StageWardrobe()
    private var still = false
    private let root = AnchorEntity(world: .zero)
    private var figure = Entity()
    private var camera = Entity()
    private let acting = VisitActing()
    private var update: Cancellable?
    private var fedTick = 0
    private var snack: Entity?
    private var sparkles: [(entity: ModelEntity, age: Float)] = []
    private var snackAge: Float = 0

    init(visit: VisitPlace, wardrobe: StageWardrobe, still: Bool, practiceVoice: (() -> Float)? = nil) {
        super.init(frame: .zero)
        acting.practiceVoice = practiceVoice
        (self.visit, self.wardrobe, self.still) = (visit, wardrobe, still)
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        view.environment.background = .color(VisitPaint.rgb(0.62, 0.78, 0.92))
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

    func show(visit: VisitPlace, wardrobe: StageWardrobe, still: Bool, practiceVoice: (() -> Float)? = nil) {
        let changed = visit != self.visit || wardrobe != self.wardrobe
            || (practiceVoice == nil) != (acting.practiceVoice == nil)
        acting.practiceVoice = practiceVoice
        (self.visit, self.wardrobe, self.still) = (visit, wardrobe, still)
        acting.still = still
        if changed { rebuild() }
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
    }

    private func rebuild() {
        sparkles.removeAll()
        snack = nil
        root.children.removeAll()
        root.addChild(VisitLighting.rig())
        switch visit.kind {
        case .lake:
            break
        case .office:
            if acting.practiceVoice != nil {
                root.addChild(RealityOffice.rehearsal())
            } else {
                root.addChild(RealityOffice.room(style: visit.id, night: false))
            }
        case .outdoor:
            if let floor = VisitCatalog.outdoor(visit.id) { root.addChild(RealityOutdoors.floor(floor, night: false)) }
        }
        figure = RealityFigure.make(wardrobe)
        figure.position = visit.kind == .office ? SIMD3(0.02, 0.10, 1.28) : SIMD3(0, 0, 0.35)
        root.addChild(figure)
        acting.bind(figure)
        acting.still = still
        camera = PerspectiveCamera()
        root.addChild(camera)
        let shot = acting.practiceCamera ?? VisitLighting.camera(
            visit: visit.usesReality ? visit : VisitPlace(kind: .office, id: "lakeside"),
            typing: false, sheet: false, closeUp: false
        )
        camera.look(at: shot.aim, from: shot.eye, relativeTo: nil)
        if let portrait = acting.practiceCamera, let lens = camera as? PerspectiveCamera {
            lens.camera.fieldOfViewInDegrees = portrait.fov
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
