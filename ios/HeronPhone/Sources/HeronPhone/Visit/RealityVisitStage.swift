#if os(iOS) && canImport(RealityKit)
import HeronAvatar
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

    func makeUIView(context: Context) -> RealityVisitCanvas {
        RealityVisitCanvas(visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing)
    }

    func updateUIView(_ view: RealityVisitCanvas, context: Context) {
        view.show(visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing)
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
    private let root = AnchorEntity(world: .zero)
    private var figure = Entity()
    private var camera = Entity()

    init(visit: VisitPlace, wardrobe: StageWardrobe, night: Bool, still: Bool, typing: Bool) {
        super.init(frame: .zero)
        (self.visit, self.wardrobe, self.night, self.still, self.typing) = (visit, wardrobe, night, still, typing)
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        view.environment.background = .color(.clear)
        view.scene.addAnchor(root)
        VisitShaders.prepare()
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("RealityVisitCanvas is made in code") }

    func show(visit: VisitPlace, wardrobe: StageWardrobe, night: Bool, still: Bool, typing: Bool) {
        let changed = visit != self.visit || wardrobe != self.wardrobe || night != self.night
        let typed = typing != self.typing
        (self.visit, self.wardrobe, self.night, self.still, self.typing) = (visit, wardrobe, night, still, typing)
        if changed { rebuild() } else if typed { frameCamera() }
        figure.components[BreathingComponent.self] = still ? nil : BreathingComponent()
    }

    private func rebuild() {
        root.children.removeAll()
        root.addChild(RealityLights.studio(night: night))
        switch visit.kind {
        case .lake:
            break
        case .office:
            root.addChild(RealityOffice.room(style: visit.id, night: night))
        case .outdoor:
            if let floor = VisitCatalog.outdoor(visit.id) { root.addChild(RealityOutdoors.floor(floor, night: night)) }
        }
        figure = RealityFigure.make(wardrobe)
        figure.position = visit.kind == .office ? SIMD3(0.2, 0, 1.6) : SIMD3(0, 0, 0.4)
        root.addChild(figure)
        camera = RealityLights.camera(for: visit, typing: typing)
        root.addChild(camera)
        if !still { figure.components.set(BreathingComponent()) }
    }

    private func frameCamera() {
        camera.removeFromParent()
        camera = RealityLights.camera(for: visit, typing: typing)
        root.addChild(camera)
    }
}

/// A small idle breath so the figure is not frozen. Reduce Motion leaves it still.
struct BreathingComponent: Component {}

enum RealityLights {
    static func studio(night: Bool) -> Entity {
        let group = Entity()
        let key = DirectionalLight()
        key.light.intensity = night ? 1800 : 4200
        key.light.color = UIColor(white: night ? 0.82 : 1, alpha: 1)
        key.shadow = DirectionalLightComponent.Shadow(maximumDistance: 18, depthBias: 1.2)
        key.look(at: .zero, from: SIMD3(4.2, 7.4, 6.2), relativeTo: nil)
        group.addChild(key)

        let fill = DirectionalLight()
        fill.light.intensity = night ? 600 : 1400
        fill.light.color = UIColor(red: 0.75, green: 0.84, blue: 1, alpha: 1)
        fill.look(at: .zero, from: SIMD3(-3.4, 3.2, -2.2), relativeTo: nil)
        group.addChild(fill)

        return group
    }

    static func camera(for visit: VisitPlace, typing: Bool) -> Entity {
        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = visit.kind == .office ? 42 : 36
        let eye: SIMD3<Float> = if typing {
            visit.kind == .office ? SIMD3(0.25, 1.72, 5.4) : SIMD3(0.08, 1.48, 4.1)
        } else {
            visit.kind == .office ? SIMD3(0.4, 2.15, 7.4) : SIMD3(0.15, 1.85, 5.6)
        }
        camera.look(at: SIMD3(0, typing ? 1.15 : 0.85, 0.4), from: eye, relativeTo: nil)
        return camera
    }
}
#endif
