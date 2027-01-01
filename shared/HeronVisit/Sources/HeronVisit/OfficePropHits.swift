#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronPlaces
import RealityKit

extension RealityOffice {
    private static let propGroup = CollisionGroup(rawValue: 1 << 1)

    public static func interactiveRoom(style: String, night: Bool) -> Entity {
        let room = Self.room(style: style, night: night)

        for group in room.children where group.name == "hero-desk" || group.name == "dressing" {
            for prop in group.children {
                let parts: [Entity]
                switch (group.name, prop.name) {
                case ("hero-desk", "walnut-desk"):
                    parts = Array(prop.children)
                case ("hero-desk", "paper_airplane"):
                    parts = prop.children.filter { $0.name != "airplane-halo" }
                case ("hero-desk", "macbook"), ("hero-desk", "coffee_mug"),
                     ("hero-desk", "lamp"), ("dressing", "task-card"):
                    parts = [prop]
                default:
                    continue
                }
                let boxes = parts.compactMap { part -> ShapeResource? in
                    let bounds = part.visualBounds(relativeTo: prop)
                    let size = bounds.extents
                    guard size.x > 0, size.y > 0, size.z > 0 else { return nil }
                    return ShapeResource.generateBox(size: size).offsetBy(translation: bounds.center)
                }
                guard !boxes.isEmpty else { continue }
                prop.components.set(CollisionComponent(
                    shapes: boxes, mode: .default, filter: CollisionFilter(group: propGroup, mask: propGroup)
                ))
            }
        }
        return room
    }

    public static func propAction(
        in scene: Scene, along ray: (origin: SIMD3<Float>, direction: SIMD3<Float>)?
    ) -> OfficePropAction? {
        guard let ray else { return nil }
        let hit = scene.raycast(origin: ray.origin, direction: ray.direction, query: .nearest, mask: propGroup).first
        return OfficePropShortcut.action(for: hit?.entity.name)
    }
}
#endif
