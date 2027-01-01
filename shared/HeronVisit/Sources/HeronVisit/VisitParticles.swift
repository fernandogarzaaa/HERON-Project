#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
import simd

@MainActor
public enum VisitParticles {
    public static let mote = sphere(radius: 0.008)
    public static let sparkle = sphere(radius: 0.014)
    public static let puff = sphere(radius: 0.02)

    private static func sphere(radius: Float) -> MeshResource {
        let segments: UInt32 = 12
        let bands = 6
        let north: UInt32 = 0, south: UInt32 = 1
        var normals: [SIMD3<Float>] = [[0, 1, 0], [0, -1, 0]]
        var indices: [UInt32] = []

        for band in 1..<bands {
            let angle = Float.pi * Float(band) / Float(bands)
            let width = sin(angle), height = cos(angle)
            let start = UInt32(normals.count)
            for segment in 0..<segments {
                let azimuth = 2 * Float.pi * Float(segment) / Float(segments)
                normals.append(SIMD3(width * sin(azimuth), height, width * cos(azimuth)))
                let a = start + segment, b = start + (segment + 1) % segments
                if band == 1 {
                    indices += [north, a, b]
                } else {
                    indices += [a - segments, a, b - segments, b - segments, a, b]
                }
                if band == bands - 1 {
                    indices += [south, b, a]
                }
            }
        }

        var descriptor = MeshDescriptor(name: "particle")
        descriptor.positions = MeshBuffers.Positions(normals.map { $0 * radius })
        descriptor.normals = MeshBuffers.Normals(normals)
        descriptor.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [descriptor])) ?? .generateSphere(radius: radius)
    }
}
#endif
