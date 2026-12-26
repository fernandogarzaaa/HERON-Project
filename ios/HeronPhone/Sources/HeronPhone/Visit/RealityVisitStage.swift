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
    var sheet = false

    func makeUIView(context: Context) -> RealityVisitCanvas {
        RealityVisitCanvas(visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing, sheet: sheet)
    }

    func updateUIView(_ view: RealityVisitCanvas, context: Context) {
        view.show(visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing, sheet: sheet)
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
    private let root = AnchorEntity(world: .zero)
    private var figure = Entity()
    private var camera = Entity()

    init(visit: VisitPlace, wardrobe: StageWardrobe, night: Bool, still: Bool, typing: Bool, sheet: Bool) {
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
        view.environment.background = .color(.clear)
        view.scene.addAnchor(root)
        VisitShaders.prepare()
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("RealityVisitCanvas is made in code") }

    func show(visit: VisitPlace, wardrobe: StageWardrobe, night: Bool, still: Bool, typing: Bool, sheet: Bool) {
        let changed = visit != self.visit || wardrobe != self.wardrobe || night != self.night
        let framed = typing != self.typing || sheet != self.sheet
        (self.visit, self.wardrobe, self.night, self.still, self.typing, self.sheet) = (visit, wardrobe, night, still, typing, sheet)
        if changed { rebuild() } else if framed { frameCamera() }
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
        figure.position = visit.kind == .office ? SIMD3(0.05, 0, 2.15) : SIMD3(0, 0, 0.55)
        figure.orientation = simd_quatf(angle: visit.kind == .office ? -0.42 : -0.28, axis: SIMD3(0, 1, 0))
        root.addChild(figure)
        camera = RealityLights.camera(for: visit, typing: typing, sheet: sheet)
        root.addChild(camera)
        if !still { figure.components.set(BreathingComponent()) }
    }

    private func frameCamera() {
        camera.removeFromParent()
        camera = RealityLights.camera(for: visit, typing: typing, sheet: sheet)
        root.addChild(camera)
    }
}

/// A small idle breath so the figure is not frozen. Reduce Motion leaves it still.
struct BreathingComponent: Component {}

enum RealityLights {
    static func studio(night: Bool) -> Entity {
        let group = Entity()
        let key = DirectionalLight()
        key.light.intensity = night ? 1600 : 3400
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

    static func camera(for visit: VisitPlace, typing: Bool, sheet: Bool) -> Entity {
        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = visit.kind == .office ? 40 : 36
        let stand = visit.kind == .office ? SIMD3<Float>(0.05, 0, 2.15) : SIMD3<Float>(0, 0, 0.55)
        let eye: SIMD3<Float> = if typing {
            visit.kind == .office ? SIMD3(1.15, 1.62, 5.15) : SIMD3(0.85, 1.42, 3.9)
        } else if sheet {
            visit.kind == .office ? SIMD3(1.55, 1.72, 5.55) : SIMD3(1.05, 1.52, 4.35)
        } else {
            visit.kind == .office ? SIMD3(1.85, 1.68, 6.15) : SIMD3(1.15, 1.58, 4.85)
        }
        let aimY: Float = typing ? 1.22 : sheet ? 0.42 : 0.92
        camera.look(at: SIMD3(stand.x, aimY, stand.z), from: eye, relativeTo: nil)
        return camera
    }
}
#endif
