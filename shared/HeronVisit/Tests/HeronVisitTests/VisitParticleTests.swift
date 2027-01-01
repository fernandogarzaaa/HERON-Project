#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronVisit
import RealityKit
import simd
import XCTest

final class VisitParticleTests: XCTestCase {
    @MainActor
    func testParticlesReuseSmallOutwardFacingSpheres() throws {
        try check(VisitParticles.mote, radius: 0.008)
        try check(VisitParticles.sparkle, radius: 0.014)
        try check(VisitParticles.puff, radius: 0.02)
    }

    @MainActor
    private func check(_ resource: @autoclosure () -> MeshResource, radius: Float) throws {
        let mesh = resource()
        XCTAssertTrue(mesh === resource())
        for axis in 0..<3 {
            XCTAssertEqual(mesh.bounds.min[axis], -radius, accuracy: 0.000001)
            XCTAssertEqual(mesh.bounds.max[axis], radius, accuracy: 0.000001)
        }

        let contents = mesh.contents
        var triangles = 0
        var volume: Float = 0
        for model in contents.models {
            let copies = max(1, contents.instances.filter { $0.model == model.id }.count)
            for part in model.parts {
                let points = part.positions.map { $0 / radius }
                let normals = try XCTUnwrap(part.normals)
                XCTAssertEqual(points.count, normals.count)
                for (point, normal) in zip(points, normals) {
                    XCTAssertEqual(simd_length(point), 1, accuracy: 0.001)
                    XCTAssertLessThan(simd_distance(point, normal), 0.001)
                }
                let indices = part.triangleIndices?.map { Int($0) } ?? Array(points.indices)
                guard indices.count.isMultiple(of: 3), indices.allSatisfy(points.indices.contains)
                else { return XCTFail("Invalid particle triangle indices") }
                triangles += copies * (indices.count / 3)
                for i in stride(from: 0, to: indices.count, by: 3) {
                    let a = points[indices[i]], b = points[indices[i + 1]], c = points[indices[i + 2]]
                    let signed = simd_dot(simd_cross(b - a, c - a), a)
                    XCTAssertGreaterThan(signed, 0, "Inverted or collapsed triangle at index \(i)")
                    volume += signed / 6
                }
            }
        }
        XCTAssertLessThanOrEqual(triangles, 160)
        XCTAssertGreaterThan(volume, 0.85 * (4 * Float.pi / 3))
    }
}
#endif
