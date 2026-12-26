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
        root.addChild(RealityParts.entity(built.shell.parts.filter { $0.kind != "dome" }, name: "shell"))
        for piece in built.pieces {
            let node = RealityParts.entity(piece.parts, name: piece.id)
            node.position = SIMD3(piece.x, piece.y, piece.z)
            node.orientation = simd_quatf(angle: piece.yaw, axis: SIMD3(0, 1, 0))
            node.scale = SIMD3(repeating: piece.scale)
            root.addChild(node)
        }
        for live in built.shell.live where live.kind == "lamp" {
            root.addChild(pendant(at: SIMD3(live.x ?? 0, live.y ?? 2.7, live.z ?? 0), night: night))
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
        root.addChild(pendant(at: SIMD3(0, 2.7, -1), night: night))
        root.addChild(window(night: night, view: plan.view))
        return root
    }

    /// Thin stem and a modest frosted shade near the ceiling. The Mac dome shade is left out.
    private static func pendant(at: SIMD3<Float>, night: Bool) -> Entity {
        let group = Entity()
        group.name = "pendant"
        let stem = ModelEntity(mesh: RealityMesh.cylinder(height: 0.42, radius: 0.008), materials: [VisitShaders.material(color: OfficeColor(0x4A5563), finish: .anodized)])
        stem.position = SIMD3(at.x, 3.18, at.z)
        let shade = ModelEntity(mesh: .generateSphere(radius: 0.11), materials: [VisitShaders.material(color: night ? OfficeColor(0xE8D2B0) : OfficeColor(0xF3E6D0), finish: .glass)])
        shade.position = SIMD3(at.x, 2.92, at.z)
        shade.scale = SIMD3(1.15, 0.72, 1.15)
        let light = PointLight()
        light.light.intensity = night ? 1800 : 2600
        light.light.color = UIColor(red: 1, green: 0.90, blue: 0.78, alpha: 1)
        light.light.attenuationRadius = 5
        light.position = SIMD3(at.x, 2.86, at.z)
        group.addChild(stem)
        group.addChild(shade)
        group.addChild(light)
        return group
    }

    /// Soft daylight pane, thin anodized mullions and a sill. Never a blown-out white box.
    private static func window(night: Bool, view: String) -> Entity {
        let group = Entity()
        group.name = "window:" + view
        let sky = ModelEntity(
            mesh: .generatePlane(width: 8.8, height: 1.78),
            materials: [UnlitMaterial(color: OfficeColor(css: night ? "#2A3C58" : "#B9D4E8").platformColor)]
        )
        sky.position = SIMD3(-0.35, 1.76, -4.78)
        let horizon = ModelEntity(
            mesh: .generatePlane(width: 8.8, height: 0.42),
            materials: [UnlitMaterial(color: OfficeColor(css: night ? "#3A4A62" : "#E4EEF4").platformColor)]
        )
        horizon.position = SIMD3(-0.35, 1.18, -4.76)
        let pane = RealityParts.box(SIMD3(8.6, 1.72, 0.018), color: night ? OfficeColor(0x8AA4C4) : OfficeColor(0xC5DCEC), finish: .glass)
        pane.position = SIMD3(-0.35, 1.76, -4.62)
        group.addChild(sky)
        group.addChild(horizon)
        group.addChild(pane)
        let metal = OfficeColor(0x6A7380)
        for x: Float in [-4.4, -2.2, 0, 2.2, 4.4] {
            let mullion = RealityParts.box(SIMD3(0.035, 1.78, 0.04), color: metal, finish: .anodized)
            mullion.position = SIMD3(-0.35 + x, 1.76, -4.58)
            group.addChild(mullion)
        }
        let rail = RealityParts.box(SIMD3(8.7, 0.035, 0.04), color: metal, finish: .anodized)
        rail.position = SIMD3(-0.35, 1.76, -4.58)
        group.addChild(rail)
        let sill = RealityParts.box(SIMD3(8.9, 0.06, 0.16), color: OfficeColor(0xD8D2C8), finish: .ceramic)
        sill.position = SIMD3(-0.35, 0.90, -4.52)
        group.addChild(sill)
        let head = RealityParts.box(SIMD3(8.9, 0.05, 0.08), color: metal, finish: .anodized)
        head.position = SIMD3(-0.35, 2.64, -4.56)
        group.addChild(head)
        return group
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
