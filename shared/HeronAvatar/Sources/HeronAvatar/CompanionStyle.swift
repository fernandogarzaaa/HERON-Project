import Foundation

struct CompanionStyle: Sendable {
    let body: CompanionBody
    let accessories: [CompanionAccessory]
    let accessoryTop: Float
    let accessoryRadius: Float

    var key: String {
        ([body.rawValue] + accessories.map(\.rawValue)).joined(separator: ".")
    }

    var height: Float { body == .heron ? 1.78 : 1.60 }
    var center: SIMD3<Float> { [0, 0, body == .heron ? 0.179 : 0.023] }

    func position(_ point: SIMD3<Float>) -> SIMD3<Float> { (point - center) * height }

    var fit: [String: Any] {
        let binding = body.binding, fit = body.fit
        let bird = body == .heron
        func point(_ p: SIMD3<Float>) -> [Float] {
            let q = position(p)
            return [q.x, q.y, q.z]
        }
        var taken = [String: String]()
        for piece in accessories {
            switch piece {
            case .cowboy: taken["hat"] = "none"
            case .monocle: taken["glasses"] = "none"
            case .bowtie, .scarf: taken["wear"] = "none"
            }
        }
        return [
            "head": point(binding.head), "hat": point(binding.hat), "collar": point(binding.collar),
            "chest": point(binding.chest), "lenses": [point(fit.lensL), point(fit.lensR)],
            "yaw": fit.lensYaw, "pitch": fit.lensPitch,
            "radius": height * fit.lensRadius, "height": height,
            "top": height * max(1, accessoryTop), "width": height * max(accessoryRadius, bird ? 0.256 : 0.326),
            "temple": height * fit.temple,
            "nose": point(fit.nose), "hatWidth": height * fit.hatRadii.x,
            "moustache": moustache.map(point), "chin": chin.map(point),
            "back": position([0, 0, bird ? -0.220 : -0.192]).z,
            "taken": taken,
            "sections": fit.sections.map { row in
                [row.y, row.z - center.z, row.radius, row.front - row.z].map { $0 * height }
            }
        ]
    }

    private var moustache: [SIMD3<Float>] {
        switch body {
        case .heron:
            [[0.004, 0.685, 0.413], [0.026, 0.679, 0.416], [0.052, 0.666, 0.404],
             [0.080, 0.663, 0.386], [0.096, 0.677, 0.372]]
        case .bear:
            [[0.024, 0.738, 0.297], [0.044, 0.735, 0.295], [0.069, 0.718, 0.281],
             [0.088, 0.718, 0.275], [0.100, 0.735, 0.269]]
        }
    }

    private var chin: [SIMD3<Float>] {
        switch body {
        case .heron:
            [[0, 0.616, 0.353], [0.035, 0.627, 0.361], [0.091, 0.647, 0.355], [0.142, 0.685, 0.334]]
        case .bear:
            [[0.012, 0.641, 0.245], [0.060, 0.644, 0.232], [0.105, 0.668, 0.244], [0.149, 0.704, 0.247]]
        }
    }
}
