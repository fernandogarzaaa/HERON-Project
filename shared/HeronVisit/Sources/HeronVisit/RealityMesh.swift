#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
import simd

/// Meshes that iOS 17 can build. `generateCylinder` arrived in iOS 18.
@MainActor
enum RealityMesh {
    static func roundedBox(size: SIMD3<Float>, cornerRadius: Float) -> MeshResource {
        let radius = min(cornerRadius, min(size.x, size.y, size.z) / 2)
        guard radius > 0 else { return .generateBox(size: size) }
        let inset = size / 2 - SIMD3<Float>(repeating: radius)
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var uv: [SIMD2<Float>] = []
        var indices: [UInt32] = []

        func samples(_ length: Float) -> [(base: Float, slope: Float, uv: Float)] {
            let edge = length / 2 - radius, margin = radius / length
            var points: [(Float, Float, Float)] = [(-edge, -1, 0), (-edge, -0.5, margin / 2), (-edge, 0, margin)]
            if edge > 0 { points.append((edge, 0, 1 - margin)) }
            points += [(edge, 0.5, 1 - margin / 2), (edge, 1, 1)]
            return points
        }

        let x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1)
        for (u, v) in [(x, y), (x, -z), (-x, y), (x, z), (-z, y), (z, y)] {
            let face = simd_cross(u, v)
            let columns = samples(abs(simd_dot(u, size)))
            let rows = samples(abs(simd_dot(v, size)))
            for (j, b) in rows.enumerated() {
                for (i, a) in columns.enumerated() {
                    let normal = simd_normalize(face + u * a.slope + v * b.slope)
                    let base = face * inset + u * a.base + v * b.base
                    positions.append(base + normal * radius)
                    normals.append(normal)
                    uv.append(SIMD2(a.uv, b.uv))
                    if i > 0 && j > 0 {
                        let end = UInt32(positions.count - 1), start = end - UInt32(columns.count) - 1
                        indices += [start, start + 1, end, start, end, end - 1]
                    }
                }
            }
        }

        var descriptor = MeshDescriptor(name: "rounded-box")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(normals)
        descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(uv)
        descriptor.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [descriptor])) ?? .generateBox(size: size)
    }

    static func cylinder(height: Float, radius: Float, sides: Int = 20) -> MeshResource {
        let radius = max(radius, 0.005), height = max(height, 0.005), sides = max(sides, 8)
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        let half = height / 2

        for i in 0...sides {
            let a = Float(i) / Float(sides) * 2 * .pi
            let n = SIMD3(sin(a), 0, cos(a))
            positions.append(SIMD3(radius * sin(a), half, radius * cos(a)))
            normals.append(n)
            positions.append(SIMD3(radius * sin(a), -half, radius * cos(a)))
            normals.append(n)
        }
        for i in 0..<sides {
            let a = UInt32(i * 2)
            indices += [a, a + 1, a + 2, a + 1, a + 3, a + 2]
        }

        let top = UInt32(positions.count)
        positions.append(SIMD3(0, half, 0))
        normals.append(SIMD3(0, 1, 0))
        let bottom = UInt32(positions.count)
        positions.append(SIMD3(0, -half, 0))
        normals.append(SIMD3(0, -1, 0))
        for i in 0..<sides {
            let a = Float(i) / Float(sides) * 2 * .pi
            let b = Float(i + 1) / Float(sides) * 2 * .pi
            let t0 = UInt32(positions.count)
            positions.append(SIMD3(radius * sin(a), half, radius * cos(a)))
            normals.append(SIMD3(0, 1, 0))
            positions.append(SIMD3(radius * sin(b), half, radius * cos(b)))
            normals.append(SIMD3(0, 1, 0))
            indices += [top, t0, t0 + 1]
            let b0 = UInt32(positions.count)
            positions.append(SIMD3(radius * sin(a), -half, radius * cos(a)))
            normals.append(SIMD3(0, -1, 0))
            positions.append(SIMD3(radius * sin(b), -half, radius * cos(b)))
            normals.append(SIMD3(0, -1, 0))
            indices += [bottom, b0 + 1, b0]
        }

        var descriptor = MeshDescriptor(name: "cylinder")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(normals)
        descriptor.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [descriptor])) ?? .generateBox(size: SIMD3(radius * 2, height, radius * 2))
    }

    /// A cone standing on Y, tip at +height/2. iOS 17 has no generateCone.
    static func cone(height: Float, radius: Float, sides: Int = 16) -> MeshResource {
        let radius = max(radius, 0.005), height = max(height, 0.005), sides = max(sides, 8)
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        let half = height / 2
        let slope = simd_normalize(SIMD3(height, radius, 0))

        let tip = UInt32(0)
        positions.append(SIMD3(0, half, 0))
        normals.append(SIMD3(0, 1, 0))
        for i in 0...sides {
            let a = Float(i) / Float(sides) * 2 * .pi
            positions.append(SIMD3(radius * sin(a), -half, radius * cos(a)))
            normals.append(simd_normalize(SIMD3(slope.x * sin(a), slope.y, slope.x * cos(a))))
        }
        for i in 0..<sides {
            indices += [tip, UInt32(i + 1), UInt32(i + 2)]
        }

        let bottom = UInt32(positions.count)
        positions.append(SIMD3(0, -half, 0))
        normals.append(SIMD3(0, -1, 0))
        for i in 0..<sides {
            let a = Float(i) / Float(sides) * 2 * .pi
            let b = Float(i + 1) / Float(sides) * 2 * .pi
            let b0 = UInt32(positions.count)
            positions.append(SIMD3(radius * sin(a), -half, radius * cos(a)))
            normals.append(SIMD3(0, -1, 0))
            positions.append(SIMD3(radius * sin(b), -half, radius * cos(b)))
            normals.append(SIMD3(0, -1, 0))
            indices += [bottom, b0 + 1, b0]
        }

        var descriptor = MeshDescriptor(name: "cone")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(normals)
        descriptor.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [descriptor])) ?? .generateBox(size: SIMD3(radius * 2, height, radius * 2))
    }
}
#endif
