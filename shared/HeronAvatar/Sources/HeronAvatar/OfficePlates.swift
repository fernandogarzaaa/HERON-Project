import Foundation
import simd

func v2(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2<Float>(x, y) }

/// Two points across from each other on the edges of a flat piece.
struct PlatePair {
    var one: SIMD2<Float>
    var other: SIMD2<Float>

    init(_ one: SIMD2<Float>, _ other: SIMD2<Float>) {
        self.one = one
        self.other = other
    }
}

/// Flat signs: a star on a chest, a wing.
extension OfficeShape {
    /// A flat piece 45 mm thick, between two lines of points. `k` makes it larger, not thicker.
    func plate(_ given: [PlatePair], _ color: OfficeColor, _ x: Float, _ y: Float, _ z: Float, rx: Float = 0, k: Float = 1) {
        var pairs = given.map { PlatePair($0.one * k, $0.other * k) }
        if Self.area(pairs) < 0 { pairs = pairs.map { PlatePair($0.other, $0.one) } }
        let front: Float = 0.015, back: Float = -0.03
        var solid = Solid()
        for i in 1..<pairs.count {
            let a = pairs[i - 1].one, b = pairs[i - 1].other, c = pairs[i].other, d = pairs[i].one
            solid.quad(v3(a.x, a.y, front), v3(b.x, b.y, front), v3(c.x, c.y, front), v3(d.x, d.y, front), v3(0, 0, 1))
            solid.quad(v3(a.x, a.y, back), v3(b.x, b.y, back), v3(c.x, c.y, back), v3(d.x, d.y, back), v3(0, 0, -1))
        }
        // The edge goes up one line and back down the other.
        let line: [SIMD2<Float>] = pairs.map { $0.one } + pairs.reversed().map { $0.other }
        for i in line.indices {
            let a = line[i], b = line[(i + 1) % line.count], along = b - a
            if simd_length_squared(along) < 1e-12 { continue }
            let out = simd_normalize(v3(-along.y, along.x, 0))
            solid.quad(v3(a.x, a.y, front), v3(b.x, b.y, front), v3(b.x, b.y, back), v3(a.x, a.y, back), out)
        }
        add(solid, color, v3(x, y, z), v3(rx, 0, 0), v3(1, 1, 1))
    }

    /// Twice the area, and which way round the points go.
    private static func area(_ pairs: [PlatePair]) -> Float {
        func cross(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { a.x * b.y - a.y * b.x }
        var sum: Float = 0
        for i in 1..<pairs.count {
            let a = pairs[i - 1].one, b = pairs[i - 1].other, c = pairs[i].other, d = pairs[i].one
            sum += cross(b - a, c - a)
            sum += cross(c - a, d - a)
        }
        return sum
    }

    /// What is on a chest, or on a wizard's hat. An unknown name draws nothing.
    func emblem(_ kind: String, _ color: OfficeColor, _ x: Float, _ y: Float, _ z: Float, tilt: Float = -0.12) {
        func put(_ pairs: [PlatePair], k: Float = 1) { plate(pairs, color, x, y, z + 0.012, rx: tilt, k: k * 1.2) }
        switch kind {
        case "star": put(Self.star)
        case "heart": put(Self.heart, k: 0.0048)
        case "bolt":
            put([PlatePair(v2(0, 0.09), v2(0.04, 0.09)), PlatePair(v2(-0.05, -0.012), v2(0.012, 0))])
            put([PlatePair(v2(-0.012, 0.012), v2(0.052, 0.022)), PlatePair(v2(-0.025, -0.09), v2(-0.024, -0.09))])
        case "moon": put(Self.moon)
        case "leaf":
            put(Self.leaf)
            box(0.014, 0.06, 0.02, color, x, y - 0.1, z + 0.026, 0.004, rx: tilt)
        default: break
        }
    }

    private static var star: [PlatePair] {
        (0...10).map { i in
            let r: Float = i % 2 == 1 ? 0.036 : 0.085
            let a: Float = Float(i) / 10 * 2 * Float.pi
            return PlatePair(v2(0, 0), v2(-sin(a) * r, cos(a) * r))
        }
    }

    private static var heart: [PlatePair] {
        (0...18).map { i in
            let a: Float = Float(i) / 18 * Float.pi
            let s: Float = sin(a)
            let w: Float = 16 * s * s * s
            var h: Float = 13 * cos(a)
            h -= 5 * cos(2 * a)
            h -= 2 * cos(3 * a)
            h -= cos(4 * a)
            return PlatePair(v2(-w, h), v2(w, h))
        }
    }

    private static var moon: [PlatePair] {
        (0...20).map { i in
            let q: Float = Float(i) / 20
            let outer: Float = 0.85 + q * 4.58, inner: Float = 1.13 + q * 4.02
            let near = v2(0.034 + cos(inner) * 0.062, sin(inner) * 0.062)
            let far = v2(cos(outer) * 0.08, sin(outer) * 0.08)
            return PlatePair(near, far)
        }
    }

    private static var leaf: [PlatePair] {
        (0...12).map { i in
            let q: Float = Float(i) / 12
            let w: Float = sin(q * Float.pi) * 0.052, h: Float = -0.07 + q * 0.16
            return PlatePair(v2(-w, h), v2(w, h))
        }
    }
}
