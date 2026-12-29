#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import Foundation
import RealityKit
import simd

/// A room owns its props. Changing the visitor's outfit keeps the same room and clock.
@MainActor
public struct VisitProps {
    private let plane: (entity: Entity, height: Float)?
    private let steam: [(entity: Entity, height: Float)]
    private var elapsed = 0.0
    private var snack: (entity: Entity, expires: Double)?
    private var sparkles: [(entity: ModelEntity, age: Float)] = []

    public init(in root: Entity? = nil) {
        plane = root?.findEntity(named: "paper_airplane").map { ($0, $0.position.y) }
        steam = root?.findEntity(named: "mug-steam")?.children.compactMap {
            $0.name == "steam" ? ($0, $0.position.y) : nil
        } ?? []
    }

    public mutating func serve(_ treat: VisitTreat, at position: SIMD3<Float>, in root: Entity, still: Bool) {
        snack?.entity.removeFromParent()
        let color: VisitTint = switch treat {
        case .goldenFish: VisitPaint.rgb(0.94, 0.76, 0.28)
        case .espressoBean: VisitPaint.rgb(0.32, 0.20, 0.12)
        case .berryTart: VisitPaint.rgb(0.72, 0.22, 0.34)
        case .warmCroissant: VisitPaint.rgb(0.86, 0.64, 0.32)
        }
        let mesh: MeshResource = treat == .espressoBean
            ? .generateSphere(radius: 0.035) : .generateBox(size: SIMD3(0.10, 0.04, 0.06))
        let prop = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: color)])
        prop.name = "treat:" + treat.rawValue
        prop.position = position + SIMD3(0.02, 0.42, 0.38)
        root.addChild(prop)
        snack = (prop, elapsed + 1.4)
        guard !still else { return }
        for i in 0..<10 {
            let offset = SIMD3<Float>(Float(i) * 0.035 - 0.16, 0.55 + Float(i % 3) * 0.04, 0.22)
            sparkle(VisitParticles.sparkle, at: position + offset, in: root)
        }
    }

    public mutating func celebrateOutfit(at position: SIMD3<Float>, in root: Entity) {
        for i in 0..<8 {
            let offset = SIMD3<Float>(Float(i) * 0.04 - 0.14, 0.2, 0.1)
            sparkle(VisitParticles.puff, at: position + offset, in: root)
        }
    }

    public mutating func clearSparkles() {
        for puff in sparkles { puff.entity.removeFromParent() }
        sparkles.removeAll()
    }

    private mutating func sparkle(_ mesh: MeshResource, at position: SIMD3<Float>, in root: Entity) {
        let puff = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: VisitPaint.rgb(1, 0.86, 0.45, 0.9))])
        puff.name = "sparkle"
        puff.position = position
        root.addChild(puff)
        sparkles.append((puff, 0))
    }

    /// Use the same bounded step for the rest of the scene when rendering resumes after a pause.
    public mutating func advance(_ deltaTime: Float, still: Bool) -> Float {
        let dt = min(max(0, deltaTime), 0.05)
        guard dt > 0 else { return 0 }
        elapsed += Double(dt)
        if let snack {
            if elapsed >= snack.expires {
                snack.entity.removeFromParent()
                self.snack = nil
            } else if !still {
                snack.entity.position.y += dt * 0.01
            }
        }
        guard !still else { return dt }
        if let plane {
            plane.entity.position.y = plane.height + Float(sin(elapsed * 1.6)) * 0.035
            plane.entity.orientation = simd_quatf(angle: Float(sin(elapsed)) * 0.12, axis: SIMD3(0, 1, 0))
        }
        let rise = Float((elapsed * 0.035).truncatingRemainder(dividingBy: 0.09))
        for wisp in steam {
            let height = wisp.height + rise
            wisp.entity.position.y = height >= 0.95 ? height - 0.09 : height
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
        return dt
    }
}
#endif
