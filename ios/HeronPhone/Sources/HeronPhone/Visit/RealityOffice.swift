#if os(iOS) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd
import UIKit

/// Builds one of the seven Mac office styles as RealityKit entities with PBR materials.
@MainActor
enum RealityOffice {
    static func room(style: String, night: Bool) -> Entity {
        let planner = OfficePlanner.shared
        let plan = planner.style(planner.first, VisitCatalog.office(style) == nil ? "lakeside" : style, furniture: true)
        let root = Entity()
        root.name = "office:" + plan.style
        guard let built = planner.build(plan, rows: 2, night: night) else { return fallback(plan, night: night) }
        root.addChild(RealityParts.entity(built.shell.parts, name: "shell"))
        for piece in built.pieces {
            let node = RealityParts.entity(piece.parts, name: piece.id)
            node.position = SIMD3(piece.x, piece.y, piece.z)
            node.orientation = simd_quatf(angle: piece.yaw, axis: SIMD3(0, 1, 0))
            node.scale = SIMD3(repeating: piece.scale)
            root.addChild(node)
        }
        for live in built.shell.live where live.kind == "lamp" {
            root.addChild(lamp(at: SIMD3(live.x ?? 0, live.y ?? 0, live.z ?? 0)))
        }
        root.addChild(window(night: night, view: plan.view))
        return root
    }

    /// When the planner cannot build, a furnished room of the same style still stands.
    private static func fallback(_ plan: OfficePlan, night: Bool) -> Entity {
        let root = Entity()
        let floor = RealityParts.box(SIMD3(12, 0.08, 10), color: OfficeColor(css: plan.floorColor.hasPrefix("#") ? plan.floorColor : "#DDBE95"), finish: .wood)
        floor.position.y = -0.04
        let wall = RealityParts.box(SIMD3(12, 2.9, 0.12), color: OfficeColor(css: plan.wallColor), finish: .ceramic)
        wall.position = SIMD3(0, 1.45, -4.6)
        root.addChild(floor)
        root.addChild(wall)
        root.addChild(lamp(at: SIMD3(0, 2.6, -1)))
        _ = night
        return root
    }

    private static func lamp(at: SIMD3<Float>) -> Entity {
        let light = PointLight()
        light.light.intensity = 8000
        light.light.color = UIColor(red: 1, green: 0.86, blue: 0.68, alpha: 1)
        light.light.attenuationRadius = 6
        light.position = at
        return light
    }

    private static func window(night: Bool, view: String) -> Entity {
        let pane = RealityParts.box(SIMD3(4.6, 1.7, 0.04), color: night ? OfficeColor(0x8FB0D8) : OfficeColor(0xD7EEF8), finish: .glass)
        pane.position = SIMD3(-0.3, 1.75, -4.58)
        pane.name = "window:" + view
        return pane
    }
}

/// Turns `room.js` parts into RealityKit meshes.
@MainActor
enum RealityParts {
    static func entity(_ parts: [OfficePart], name: String) -> Entity {
        let root = Entity()
        root.name = name
        for part in parts { if let node = solid(part) { root.addChild(node) } }
        return root
    }

    static func box(_ size: SIMD3<Float>, color: OfficeColor, finish: PBRFinish) -> ModelEntity {
        let mesh = MeshResource.generateBox(size: size, cornerRadius: min(0.04, min(size.x, size.y, size.z) / 4))
        return ModelEntity(mesh: mesh, materials: [VisitShaders.material(color: color, finish: finish)])
    }

    private static func solid(_ part: OfficePart) -> ModelEntity? {
        let n = part.numbers, finish = PBRFinish.inferred(kind: part.kind, color: part.color)
        let material = VisitShaders.material(color: part.color, finish: finish)
        let node: ModelEntity
        switch (part.kind, n.count) {
        case ("box", 10):
            node = ModelEntity(mesh: .generateBox(size: SIMD3(n[0], n[1], n[2]), cornerRadius: min(n[6], min(n[0], n[1], n[2]) / 4)), materials: [material])
            node.position = SIMD3(n[3], n[4], n[5])
            node.orientation = turn(n[7], n[8], n[9])
        case ("cyl", 10):
            let radius = max(n[0], n[1], 0.01)
            node = ModelEntity(mesh: RealityMesh.cylinder(height: n[2], radius: radius), materials: [material])
            node.position = SIMD3(n[3], n[4], n[5])
            node.orientation = turn(n[6], n[7], n[8])
        case ("ball", 7):
            node = ModelEntity(mesh: .generateSphere(radius: n[0]), materials: [material])
            node.position = SIMD3(n[1], n[2], n[3])
            node.scale = SIMD3(n[4], n[5], n[6])
        case ("egg", 10):
            node = ModelEntity(mesh: .generateSphere(radius: n[0]), materials: [material])
            node.position = SIMD3(n[1], n[2], n[3])
            node.orientation = turn(n[4], n[5], n[6])
            node.scale = SIMD3(n[7], n[8], n[9])
        case ("pill", 8):
            node = ModelEntity(mesh: RealityMesh.cylinder(height: n[1], radius: n[0]), materials: [material])
            node.position = SIMD3(n[2], n[3], n[4])
            node.orientation = turn(n[5], 0, n[7])
        case ("cone", 8):
            node = ModelEntity(mesh: RealityMesh.cylinder(height: n[1], radius: max(n[0], 0.01)), materials: [material])
            node.position = SIMD3(n[2], n[3], n[4])
            node.orientation = turn(n[5], n[6], n[7])
        case ("ring", 8):
            node = ModelEntity(mesh: RealityMesh.cylinder(height: max(n[1] * 2, 0.02), radius: n[0]), materials: [material])
            node.position = SIMD3(n[2], n[3], n[4])
            node.orientation = turn(n[5], n[6], n[7])
        case ("dome", 5):
            node = ModelEntity(mesh: .generateSphere(radius: n[0]), materials: [material])
            node.position = SIMD3(n[1], n[2], n[3])
            node.scale = SIMD3(1, n[4], 1)
        case ("flag", 5):
            node = ModelEntity(mesh: .generatePlane(width: n[0], depth: n[1]), materials: [material])
            node.position = SIMD3(n[2], n[3], n[4])
        default:
            return nil
        }
        return node
    }

    private static func turn(_ x: Float, _ y: Float, _ z: Float) -> simd_quatf {
        simd_quatf(angle: x, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: y, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: z, axis: SIMD3(0, 0, 1))
    }
}
#endif
