import Foundation

extension CompanionBody {
    public var fit: CompanionFit { self == .heron ? .fledge : .cocoa }
}

public struct CompanionFit: Sendable {
    public let lensRadius, lensYaw, lensPitch, temple: Float
    public let lensL, lensR: SIMD3<Float>
    public let hatRadii, collarRadii: SIMD2<Float>
    public let nose: SIMD3<Float>
    let sections: [(y: Float, z: Float, radius: Float, front: Float)]

    public func front(at point: SIMD2<Float>) -> Float {
        let index = sections.firstIndex { $0.y >= point.y } ?? sections.count - 1
        let a = sections[max(0, index - 1)], b = sections[index]
        let t = b.y > a.y ? min(1, max(0, (point.y - a.y) / (b.y - a.y))) : 0
        let center = a.z + t * (b.z - a.z)
        let radius = a.radius + t * (b.radius - a.radius)
        let depth = a.front + t * (b.front - a.front) - center
        let u = point.x / radius
        return center + depth * sqrt(max(0, 1 - u * u))
    }

    fileprivate static let fledge = CompanionFit(
        lensRadius: 0.053, lensYaw: 0.3411, lensPitch: -0.1598, temple: 0.209,
        lensL: [-0.080, 0.731, 0.394], lensR: [0.080, 0.731, 0.394],
        hatRadii: [0.156, 0.130], collarRadii: [0.162, 0.142],
        nose: [0, 0.686, 0.414],
        sections: [
            (0.18, 0.137, 0.166, 0.295), (0.25, 0.150, 0.191, 0.349),
             (0.34, 0.168, 0.220, 0.381), (0.42, 0.179, 0.217, 0.386),
             (0.48, 0.197, 0.194, 0.377), (0.528, 0.218, 0.162, 0.360),
             (0.57, 0.225, 0.147, 0.340), (0.61, 0.220, 0.170, 0.347),
             (0.66, 0.218, 0.214, 0.384), (0.73, 0.218, 0.209, 0.395),
             (0.81, 0.221, 0.193, 0.382), (0.859, 0.222, 0.156, 0.344),
             (0.89, 0.224, 0.109, 0.315), (0.914, 0.224, 0.025, 0.258)
        ]
    )

    fileprivate static let cocoa = CompanionFit(
        lensRadius: 0.049, lensYaw: 0.2786, lensPitch: -0.3528, temple: 0.264,
        lensL: [-0.061, 0.811, 0.267], lensR: [0.0832, 0.8164, 0.270],
        hatRadii: [0.191, 0.130], collarRadii: [0.186, 0.138],
        nose: [0.020, 0.759, 0.300],
        sections: [
            (0.16, 0.028, 0.219, 0.197), (0.24, 0.026, 0.265, 0.243),
             (0.33, 0.026, 0.279, 0.238), (0.40, 0.023, 0.267, 0.222),
             (0.47, 0.017, 0.239, 0.190), (0.52, 0.014, 0.207, 0.162),
             (0.554, 0.014, 0.186, 0.152), (0.60, 0.015, 0.173, 0.153),
             (0.64, 0.036, 0.207, 0.251), (0.70, 0.046, 0.263, 0.272),
             (0.76, 0.046, 0.278, 0.279), (0.817, 0.046, 0.263, 0.244),
             (0.88, 0.055, 0.230, 0.222), (0.947, 0.062, 0.191, 0.184),
             (0.98, 0.062, 0.123, 0.142), (1.00, 0.063, 0.025, 0.082)
        ]
    )
}
