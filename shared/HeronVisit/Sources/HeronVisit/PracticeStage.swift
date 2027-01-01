#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import Combine
import RealityKit
import SwiftUI

@MainActor
public struct PracticeStage {
    let wardrobe: StageWardrobe
    let still: Bool
    let voice: () -> Float

    public init(wardrobe: StageWardrobe, still: Bool, voice: @escaping () -> Float) {
        self.wardrobe = wardrobe
        self.still = still
        self.voice = voice
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    public final class Coordinator {
        let root = AnchorEntity(world: .zero)
        private let camera = PerspectiveCamera()
        private let acting = VisitActing()
        private var update: Cancellable?
        private var wardrobe: StageWardrobe?
        private var figure: Entity?

        init() {
            VisitShaders.prepare()
            root.addChild(VisitLighting.rig(hour: 10))
            root.addChild(RealityOffice.rehearsal())
            root.addChild(camera)
        }

        func attach(_ view: ARView, to stage: PracticeStage) {
            view.environment.background = .color(VisitPaint.rgb(0.098, 0.216, 0.263))
            view.scene.addAnchor(root)
            show(stage)
        }

        func show(_ stage: PracticeStage) {
            acting.practiceVoice = stage.voice
            acting.still = stage.still
            if stage.still {
                update?.cancel()
                update = nil
            } else if update == nil {
                update = root.scene?.subscribe(to: SceneEvents.Update.self) { [weak acting] event in
                    acting?.tick(dt: Float(event.deltaTime))
                }
            }
            guard wardrobe != stage.wardrobe else { return }
            wardrobe = stage.wardrobe
            figure?.removeFromParent()
            let speaker = RealityFigure.make(stage.wardrobe)
            root.addChild(speaker)
            figure = speaker
            acting.bind(speaker)
            if let shot = acting.practiceCamera {
                camera.look(at: shot.aim, from: shot.eye, relativeTo: root)
                camera.camera.fieldOfViewInDegrees = shot.fov
            }
        }

        deinit { update?.cancel() }
    }
}

#if os(iOS)
extension PracticeStage: UIViewRepresentable {
    public func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        context.coordinator.attach(view, to: self)
        return view
    }

    public func updateUIView(_ view: ARView, context: Context) { context.coordinator.show(self) }
}
#else
extension PracticeStage: NSViewRepresentable {
    public func makeNSView(context: Context) -> ARView {
        let view = ARView(frame: .zero)
        context.coordinator.attach(view, to: self)
        return view
    }

    public func updateNSView(_ view: ARView, context: Context) { context.coordinator.show(self) }
}
#endif
#endif
