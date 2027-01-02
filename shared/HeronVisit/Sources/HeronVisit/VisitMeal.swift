#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd

extension VisitTreat {
    public var model: AvatarTreat {
        switch self {
        case .goldenFish: .goldenFish
        case .espressoBean: .espressoBean
        case .berryTart: .berryTart
        case .warmCroissant: .warmCroissant
        }
    }
}

/// A treat in a room, in front of the one who eats it. It stands in the room and not on the figure, so a new outfit in the
/// middle of a meal changes nothing about it.
@MainActor
final class VisitMeal {
    private(set) var act: FeedingAct
    private let plate = Entity()
    private let stages: [Entity]
    private let crumbs: [ModelEntity]
    private static var kept: [AvatarTreat: Entity] = [:]

    init?(_ treat: VisitTreat, after last: VisitMeal?, in root: Entity) {
        guard let model = Self.model(treat.model)?.clone(recursive: true) else { return nil }
        let stages = (0..<3).compactMap { model.findEntity(named: "bite\($0)") }
        guard stages.count == 3 else { return nil }
        self.stages = stages
        act = FeedingAct(treat.model, after: last?.act)
        last?.clear()
        let paint = SimpleMaterial(color: OfficeColor(treat.model.crumb).platformColor, roughness: 0.8, isMetallic: false)
        let ball = MeshResource.generateSphere(radius: 1)
        crumbs = (0..<FeedingAct.crumbs).map { _ in ModelEntity(mesh: ball, materials: [paint]) }
        plate.name = "treat:" + treat.rawValue
        plate.addChild(model)
        root.addChild(plate)
        for crumb in crumbs {
            crumb.name = "crumb"
            crumb.isEnabled = false
            root.addChild(crumb)
        }
    }

    /// The room it stood in may be gone.
    var isServed: Bool { plate.parent != nil && !act.isOver }

    func clear() {
        plate.removeFromParent()
        for crumb in crumbs { crumb.removeFromParent() }
    }

    /// Moves on. True at the moment the last of it goes down.
    func step(_ dt: Float) -> Bool { act.step(dt) }

    /// `mouth` is where it is eaten, with the size of the one who eats.
    func show(at mouth: simd_float4x4, still: Bool) {
        let food = act.food(still: still)
        plate.isEnabled = food != nil
        for (i, stage) in stages.enumerated() { stage.isEnabled = i == food?.stage }
        if let food {
            var place = simd_float4x4(food.turn) * simd_float4x4(diagonal: SIMD4(SIMD3(repeating: food.scale), 1))
            place.columns.3 = SIMD4(food.place, 1)
            plate.transform = Transform(matrix: mouth * place)
        }
        let falling = still ? [] : act.falling
        for (i, crumb) in crumbs.enumerated() {
            crumb.isEnabled = i < falling.count
            guard i < falling.count else { continue }
            let at = mouth * SIMD4(falling[i].place, 1)
            crumb.position = SIMD3(at.x, at.y, at.z)
            crumb.scale = SIMD3(repeating: max(0.0001, falling[i].size) * simd_length(mouth.columns.0))
        }
    }

    private static func model(_ treat: AvatarTreat) -> Entity? {
        if let known = kept[treat] { return known }
        guard let url = treat.url, let read = try? Entity.load(contentsOf: url) else { return nil }
        kept[treat] = read
        return read
    }
}
#endif
