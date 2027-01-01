import SceneKit
import simd

/// A treat in SceneKit, in front of the one who eats it. It lives in the space of the sculpture, which is 1 high.
@MainActor
final class SceneMeal {
    private(set) var act: FeedingAct
    private let node = SCNNode()
    private let plate = SCNNode()
    private let stages: [SCNNode]
    private let crumbs: [SCNNode]

    /// nil when the treat's model can't be read: then nothing is eaten, rather than thin air.
    init?(_ treat: AvatarTreat, after last: SceneMeal?, lamps: Int) {
        guard let stages = Self.models(treat) else { return nil }
        act = FeedingAct(treat, after: last?.act)
        self.stages = stages.map { $0.clone() }
        let ball = SCNSphere(radius: 1), paint = SCNMaterial()
        ball.segmentCount = 8
        paint.lightingModel = .physicallyBased
        paint.diffuse.contents = OfficeColor(treat.crumb).platformColor
        paint.roughness.contents = 0.8
        ball.materials = [paint]
        crumbs = (0..<FeedingAct.crumbs).map { _ in SCNNode(geometry: ball) }
        node.name = "treat:" + treat.rawValue
        for stage in self.stages { plate.addChildNode(stage) }
        node.addChildNode(plate)
        for crumb in crumbs {
            crumb.castsShadow = false
            node.addChildNode(crumb)
        }
        node.enumerateHierarchy { node, _ in node.categoryBitMask |= lamps }
    }

    /// Goes before the mouth of this one. A new look in the middle of a meal goes on eating.
    func serve(_ companion: SceneCompanion) {
        node.simdPosition = companion.body.bite
        companion.root.addChildNode(node)
    }

    func clear() { node.removeFromParentNode() }

    /// Moves on. True at the moment the last of it goes down.
    func step(_ dt: Float, still: Bool) -> Bool {
        let down = act.step(dt)
        let food = act.food(still: still)
        plate.isHidden = food == nil
        for (i, stage) in stages.enumerated() { stage.isHidden = i != food?.stage }
        if let food {
            plate.simdPosition = food.place
            plate.simdOrientation = food.turn
            plate.simdScale = SIMD3(repeating: food.scale)
        }
        let falling = still ? [] : act.falling
        for (i, crumb) in crumbs.enumerated() {
            crumb.isHidden = i >= falling.count
            guard i < falling.count else { continue }
            crumb.simdPosition = falling[i].place
            crumb.simdScale = SIMD3(repeating: max(0.0001, falling[i].size))
        }
        return down
    }

    private static var kept = [AvatarTreat: [SCNNode]]()

    private static func models(_ treat: AvatarTreat) -> [SCNNode]? {
        if let known = kept[treat] { return known }
        guard let url = treat.url, let scene = try? SCNScene(url: url, options: [.convertToYUp: true]) else { return nil }
        let stages = (0..<3).compactMap { scene.rootNode.childNode(withName: "bite\($0)", recursively: true) }
        guard stages.count == 3 else { return nil }
        kept[treat] = stages
        return stages
    }
}
