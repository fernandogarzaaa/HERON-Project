#if os(iOS) || os(macOS)
import Combine
import HeronAvatar
import ImageIO
import SceneKit
import simd

enum StudioPartner: String, Sendable {
    case vesper = "Vesper"
    case maple = "Maple"
    case quill = "Quill"
    case basil = "Basil"
    case iris = "Iris"
    case ember = "Ember"

    init?(_ look: AgentLook) {
        switch look.body {
        case "fox": self = .vesper
        case "bear": self = .maple
        case "owl": self = .quill
        case "frog": self = .basil
        case "person": self = .iris
        case "dragon": self = .ember
        default: return nil
        }
    }
}

private struct StudioAssets {
    let partner: StudioPartner
    let model: SCNScene
    let backdrop: CGImage

    init?(partner: StudioPartner, resource: (String) -> URL?) {
        guard let file = resource("\(partner.rawValue).usdz"), let study = resource("PracticeStudy.png"),
              let source = CGImageSourceCreateWithURL(study as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let scene = try? SCNScene(url: file, options: [.convertToYUp: true]) else { return nil }
        self.partner = partner
        model = scene
        backdrop = image
    }
}

@MainActor
final class StudioCast: ObservableObject {
    enum Presentation {
        case loading
        case ready(StudioPuppet)
        case fallback
    }

    @Published private(set) var presentation = Presentation.loading
    @Published private(set) var hasFrame = false
    private(set) var node = SCNNode()
    let scene = SCNScene()
    let camera = SCNNode()
    private let lens = SCNCamera()
    private let study = SCNNode()
    private var backdropRatio: Float = 1
    private(set) var height: Float = 0
    private var width: Float = 0
    private(set) var front: Float = 0
    private var performance = PracticePerformance()
    var preview: CastPreview?
    private var loadTask: Task<Void, Never>?

    init(look: AgentLook, size: CGSize, immediate: Bool,
         resource: @escaping @Sendable (String) -> URL? = { VisitAssets.url($0) }) {
        guard let partner = StudioPartner(look) else {
            presentation = .fallback
            return
        }
        if immediate {
            install(StudioAssets(partner: partner, resource: resource), size: size)
        } else {
            let loaded: @MainActor @Sendable (sending StudioAssets?) -> Void = { [weak self] assets in
                self?.install(assets, size: size)
            }
            loadTask = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return }
                let assets = StudioAssets(partner: partner, resource: resource)
                guard !Task.isCancelled else { return }
                await loaded(assets)
            }
        }
    }

    deinit { loadTask?.cancel() }

    private func install(_ assets: StudioAssets?, size: CGSize) {
        guard let assets, let puppet = StudioPuppet(scene: assets.model, partner: assets.partner) else {
            presentation = .fallback
            return
        }
        node = puppet.node
        node.enumerateChildNodes { part, _ in
            guard let box = part.geometry?.boundingBox else { return }
            for x in [box.min.x, box.max.x] {
                for y in [box.min.y, box.max.y] {
                    for z in [box.min.z, box.max.z] {
                        let corner = part.simdConvertPosition([Float(x), Float(y), Float(z)], to: nil)
                        self.height = max(self.height, corner.y)
                        self.width = max(self.width, 2 * abs(corner.x))
                        self.front = max(self.front, corner.z)
                    }
                }
            }
        }
        guard height > 0 else {
            presentation = .fallback
            return
        }
        width = max(width, height * 0.62)
        scene.rootNode.addChildNode(node)
        scene.rootNode.addChildNode(camera)
        camera.camera = lens
        lens.projectionDirection = .vertical
        lens.fieldOfView = 23
        lens.zNear = 0.15
        lens.zFar = 25
        setStudy(assets.backdrop)
        light()
        fit(size)
        presentation = .ready(puppet)
    }

    func didRender() {
        if !hasFrame { hasFrame = true }
    }

    func step(_ dt: Float, still: Bool, level: Float) {
        guard case let .ready(puppet) = presentation else { return }
        let pose = preview?.advance(dt, still: still) ?? performance.step(dt, still: still, level: level)
        puppet.apply(pose)
    }

    func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let aspect = Float(size.width / size.height)
        let slope = tan(Float(lens.fieldOfView) * .pi / 360)
        let portraitCenter = 0.778 * height
        var aim = SIMD3<Float>(0, portraitCenter, 0)
        let span = max(height * 0.495, width * 1.17 / aspect)
        let nearExtent = max(height - aim.y, width / (2 * aspect))
        let muzzleClearance = front + nearExtent * 1.05 / slope
        let distance = max(span / (2 * slope) + height * 0.12, muzzleClearance)
        // The highest point in front stays a tenth of the picture below its top edge, so ears, horns and
        // a frog's eyes are not cut when the head moves. The camera looks a little higher; it does not step back.
        aim.y += max(0, height - aim.y - slope * (distance - front) * 0.8)
        let lift: Float = 0.045
        camera.simdPosition = aim + SIMD3(0, sin(lift), cos(lift)) * distance
        camera.simdLook(at: aim)

        let fill = max(1, aspect / backdropRatio)
        let overscan = 2 * slope * 14 * fill * 1.005
        study.simdScale = [overscan * backdropRatio, overscan, 1]
        study.simdPosition = [0, 0, -14]
    }

    private func setStudy(_ image: CGImage) {
        scene.background.contents = OfficeColor(0xBEA894).platformColor
        backdropRatio = Float(image.width) / Float(image.height)
        let canvas = SCNPlane(width: 1, height: 1)
        let paint = SCNMaterial()
        paint.lightingModel = .constant
        paint.diffuse.contents = image
        paint.diffuse.intensity = 0.88
        paint.diffuse.mipFilter = .linear
        canvas.materials = [paint]
        study.geometry = canvas
        study.castsShadow = false
        camera.addChildNode(study)
    }

    private func light() {
        AvatarCharacter.light(scene)
        scene.lightingEnvironment.intensity *= 0.78
        func lamp(_ position: SIMD3<Float>, _ color: UInt32, _ power: CGFloat, key: Bool = false) {
            let light = SCNLight()
            light.type = .directional
            light.color = OfficeColor(color).platformColor
            light.intensity = power
            if key {
                light.castsShadow = true
                light.shadowMode = .forward
                light.shadowMapSize = CGSize(width: 1024, height: 1024)
                light.shadowSampleCount = 12
                light.shadowRadius = 5
                light.shadowBias = 1.5
                light.shadowColor = OfficeColor(0x372220).platformColor
                light.automaticallyAdjustsShadowProjection = false
                light.orthographicScale = 1.9
                light.zNear = 1
                light.zFar = 10
            }
            let node = SCNNode()
            node.light = light
            node.simdPosition = position
            node.simdLook(at: [0, 0.6, 0])
            scene.rootNode.addChildNode(node)
        }
        lamp([-3.8, 4.0, 3.55], 0xFFF0DB, 835, key: true)
        lamp([3.8, 1.9, 3.2], 0xD7E8FF, 235)
        lamp([-2.6, 3.1, -3.6], 0xFFE4B7, 440)
    }
}
#endif
