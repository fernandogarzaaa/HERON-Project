#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import Foundation
import RealityKit
import simd

struct OutdoorMesh {
    private var vertices: [SIMD3<Float>] = []
    private var uv: [SIMD2<Float>] = []
    private var indices: [UInt32] = []

    mutating func grid(_ columns: Int, _ rows: Int,
                       sample: (Float, Float) -> (SIMD3<Float>, SIMD2<Float>)) {
        let start = UInt32(vertices.count)
        for j in 0...rows {
            for i in 0...columns {
                let (position, texel) = sample(Float(i) / Float(columns), Float(j) / Float(rows))
                vertices.append(position)
                uv.append(texel)
            }
        }
        for j in 0..<rows {
            for i in 0..<columns {
                let a = start + UInt32(j * (columns + 1) + i), b = a + UInt32(columns + 1)
                indices += [a, a + 1, b, b, a + 1, b + 1]
            }
        }
    }

    mutating func turned(_ center: SIMD3<Float>, radius: Float, height: Float,
                         profile: [(Float, Float)], sides: Int = 14, depth: Float = 1,
                         drift: SIMD2<Float> = .zero, lobes: Float = 0) {
        let start = UInt32(vertices.count)
        let count = UInt32(sides)
        for (row, ring) in profile.enumerated() {
            let (y, width) = ring
            let first = start + UInt32(row) * count
            for i in 0..<sides {
                let angle = Float(i) * 2 * .pi / Float(sides)
                let fold = sin(5 * angle + center.x) + 0.55 * sin(3 * angle + y)
                let r = width * radius * (1 + lobes * fold)
                let x = drift.x * y * y + sin(angle) * r
                let z = drift.y * y * y + cos(angle) * r * depth
                vertices.append(center + SIMD3(x, y * height, z))
                uv.append(SIMD2(y, Float(i) / Float(sides)))
                if row > 0 {
                    let a = first + UInt32(i), b = first + UInt32((i + 1) % sides)
                    indices += [a - count, b - count, a, a, b - count, b]
                }
            }
        }
        let last = start + UInt32(profile.count - 1) * count
        for end in [start, last] {
            let cap = UInt32(vertices.count)
            let top = end == last
            vertices.append(top ? center + SIMD3(drift.x, height, drift.y) : center)
            uv.append(SIMD2(0.5, 0.5))
            for i in 0..<count {
                let angle = Float(i) * 2 * .pi / Float(sides)
                vertices.append(vertices[Int(end + i)])
                uv.append(SIMD2(0.5 + 0.5 * sin(angle), 0.5 + 0.5 * cos(angle)))
                let a = cap + 1 + i, b = cap + 1 + (i + 1) % count
                indices += top ? [cap, a, b] : [cap, b, a]
            }
        }
    }

    mutating func mound(_ foot: SIMD3<Float>, radius: Float, height: Float,
                        depth: Float = 1, sides: Int = 14, lobes: Float = 0.05) {
        turned(foot, radius: radius, height: height,
               profile: [(0, 0.41), (0.12, 0.79), (0.32, 0.98), (0.57, 1),
                         (0.79, 0.83), (0.94, 0.51), (1, 0.15)],
               sides: sides, depth: depth, lobes: lobes)
    }

    mutating func sprig(_ foot: SIMD3<Float>, length: Float, angle: Float, reach: Float) {
        let axis = SIMD3<Float>(sin(angle), 0, cos(angle))
        let side = SIMD3<Float>(axis.z, 0, -axis.x)
        grid(2, 3) { u, v in
            let taper = 0.04 + sin(v * .pi)
            let rise = SIMD3<Float>(0, length * v * (1.45 - 0.45 * v), 0)
            let bend = axis * (reach * v * v + abs(2 * u - 1) * length * 0.07 * taper)
            return (foot + rise + bend + side * ((u - 0.5) * length * 0.32 * taper), SIMD2(u, v))
        }
    }

    @MainActor
    func place(_ name: String, in parent: Entity, material: any Material, at position: SIMD3<Float> = .zero) {
        guard !indices.isEmpty else { return }
        var normals = Array(repeating: SIMD3<Float>.zero, count: vertices.count)
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            let normal = simd_cross(vertices[b] - vertices[a], vertices[c] - vertices[a])
            normals[a] += normal
            normals[b] += normal
            normals[c] += normal
        }
        var mesh = MeshDescriptor(name: name)
        mesh.positions = MeshBuffers.Positions(vertices)
        mesh.normals = MeshBuffers.Normals(normals.map { simd_normalize($0) })
        mesh.textureCoordinates = MeshBuffers.TextureCoordinates(uv)
        mesh.primitives = .triangles(indices)
        guard let resource = try? MeshResource.generate(from: [mesh]) else { return }
        let node = ModelEntity(mesh: resource, materials: [material])
        node.name = name
        node.position = position
        parent.addChild(node)
    }
}
#endif
