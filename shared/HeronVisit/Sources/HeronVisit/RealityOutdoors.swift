#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import Foundation
import HeronAvatar
import RealityKit
import simd
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Sunlit terrace: warm flagstone, a turquoise lake, a limestone balustrade, and a golden-hour sky.
@MainActor
public enum RealityOutdoors {
    public static func floor(_ floor: OutdoorFloor, night: Bool) -> Entity {
        let scene = OutdoorScene(floor: floor, night: night)
        let root = Entity()
        root.name = "outdoor:" + floor.id
        scene.layGround(in: root)
        scene.sky(in: root)
        scene.hills(in: root)
        scene.foreground(in: root)
        return root
    }
}

@MainActor
private struct OutdoorScene {
    enum Site: String {
        case terrace, deck, plaza, lawn, sand, snowfield
    }

    let floor: OutdoorFloor
    let night: Bool
    let site: Site

    init(floor: OutdoorFloor, night: Bool) {
        self.floor = floor
        self.night = night
        self.site = Site(rawValue: floor.id) ?? .lawn
    }

    private var waterfront: Bool { site == .terrace || site == .deck }

    private var palette: (sky: UInt32, far: UInt32, middle: UInt32, shore: UInt32, trees: UInt32) {
        switch site {
        case .terrace: (0xFFF4E4, 0xC5D0DF, 0x99BCC4, 0x78A6A0, 0x52817F)
        case .deck: (0xEDF7FF, 0xABCAEB, 0x81A8CA, 0x538797, 0x356575)
        case .plaza: (0xFFF0EB, 0xD6C4D8, 0xB0BFBE, 0x94AF94, 0x627F70)
        case .lawn: (0xE8FFF5, 0xAACDD8, 0x84AFB0, 0x7DA571, 0x507E5E)
        case .sand: (0xFFE4C5, 0xE5C1AF, 0xDAAE94, 0xD5AC78, 0xBC895E)
        case .snowfield: (0xE1ECFF, 0xB3C1E2, 0x8FA5C7, 0xCDDEEC, 0x54738B)
        }
    }

    private func air(_ hex: UInt32) -> VisitTint {
        let hue = OfficeColor(hex).rgb
        let tint = night ? hue * SIMD3<Float>(0.14, 0.17, 0.32) : hue
        return OfficeColor(rgb: tint).platformColor
    }

    func layGround(in root: Entity) {
        let tile: SIMD2<Float>
        var surface = PhysicallyBasedMaterial()
        let tint = OfficeColor(css: floor.floor).platformColor
        if waterfront {
            let prefix = site == .deck ? "floor_walnut" : "floor_flagstone"
            surface = RealityOffice.textured(albedo: prefix + "_albedo.jpg", normal: prefix + "_normal.jpg",
                                            roughness: prefix + "_roughness.jpg", metallic: 0)
            surface.baseColor = .init(tint: tint, texture: surface.baseColor.texture)
            if site == .deck {
                tile = SIMD2(2.7, 1.9)
                surface.roughness = .init(floatLiteral: VisitCatalog.deckRoughness)
                surface.specular = 0.22
                surface.clearcoat = .init(floatLiteral: 0)
            } else {
                tile = SIMD2(3.0, 2.55)
                surface.specular = 0.24
                surface.clearcoat = 0.08
                surface.clearcoatRoughness = 0.42
            }
        } else {
            let texture: TextureResource?
            switch site {
            case .plaza: (tile, texture) = (SIMD2(0.52, 0.52), OutdoorPaint.ceramic)
            case .sand: (tile, texture) = (SIMD2(0.68, 0.68), OutdoorPaint.sand)
            case .snowfield: (tile, texture) = (SIMD2(0.85, 0.85), OutdoorPaint.snow)
            default: (tile, texture) = (SIMD2(0.75, 0.75), OutdoorPaint.turf)
            }
            surface.baseColor = .init(tint: tint, texture: texture.map { .init($0) })
            surface.roughness = .init(floatLiteral: floor.finish.roughness)
            surface.specular = .init(floatLiteral: floor.finish.specular)
            surface.clearcoat = .init(floatLiteral: floor.finish.clearcoat)
            surface.clearcoatRoughness = .init(floatLiteral: floor.finish.clearcoatRoughness)
        }

        let edge: Float = waterfront ? -3.6 : -14
        let half = Int(ceil(13 / tile.x))
        var ground = OutdoorMesh()
        for j in 0..<Int(ceil((7 - edge) / tile.y)) {
            for i in -half...half {
                ground.grid(1, 1) { u, v in
                    let x = (Float(i) + u - 0.5) * tile.x
                    let z = edge + (Float(j) + 1 - v) * tile.y
                    return (SIMD3(x, 0.04, z), SIMD2(u, v))
                }
            }
        }
        ground.place("ground", in: root, material: surface, at: SIMD3(0, -0.04, 0))
        guard waterfront else { return }
        var water = OutdoorPaint.solid(site == .deck ? 0x288C9E : 0x409FA3, roughness: 0.26)
        if let map = OutdoorPaint.water {
            let tint = OfficeColor(site == .deck ? 0xC7E6FD : 0xD1F1E5).platformColor
            water.baseColor = .init(tint: tint, texture: .init(map))
        }
        water.clearcoat = 0.28
        water.clearcoatRoughness = 0.17
        var lake = OutdoorMesh()
        lake.grid(56, 26) { u, v in
            let x = 26 * u - 13, z = -3.5 - 5.4 * v
            let wave = sin(1.8 * x + 5 * z) * 0.007 + sin(0.7 * x - 9 * z) * 0.004
            return (SIMD3(x, -0.07 + wave, z), SIMD2(v, u))
        }
        lake.place("lake", in: root, material: water)
    }

    func sky(in root: Entity) {
        let glow: Float = site == .deck || site == .snowfield ? -2.42 : 0.38
        let height: Float = site == .sand ? 2.79 : site == .snowfield ? 3.61 : 3.22
        var sky = OutdoorMesh()
        sky.grid(48, 16) { u, v in
            let x = 36 * u - 18, y = 10 * v - 1
            let dx = (x - glow) * 1.14, dy = (y - height) * 1.14
            let halo = (night ? 0.12 : 0.21) / (1 + dx * dx + dy * dy)
            let fade = min(0.995, max(0.005, (y - 1.12) / 3.46 - halo))
            return (SIMD3(x, y, -12.6), SIMD2(fade, u))
        }
        let light = OfficeColor(css: floor.sky).rgb * OfficeColor(palette.sky).rgb
        let tint = OfficeColor(rgb: night ? light * SIMD3<Float>(0.72, 0.82, 1) : light).platformColor
        sky.place("sky", in: root, material: OutdoorPaint.sky(tint, night ? OutdoorPaint.twilight : OutdoorPaint.daylight))

        if let texture = VisitAssets.texture(SceneLighting.hdriFallback) {
            var clouds = OutdoorMesh()
            clouds.grid(1, 1) { u, v in
                (SIMD3(36 * u - 18, 10 * v - 1, -12.45), SIMD2(u, 0.35 + 0.56 * v))
            }
            var veil = OutdoorPaint.sky(air(0xFFF7EA), texture)
            veil.blending = .transparent(opacity: 0.32)
            clouds.place("high-cloud", in: root, material: veil)
        }

        var disc = OutdoorMesh()
        let radius: Float = night ? 0.091 : 0.136
        let circle: [(Float, Float)] = (0...12).map { row in
            let angle = Float(row) * .pi / 12
            return (0.5 - cos(angle) / 2, max(0.01, sin(angle)))
        }
        disc.turned(SIMD3(glow, height - radius, -12.23), radius: radius, height: 2 * radius,
                    profile: circle, sides: 12)
        if night {
            for i in 0..<96 {
                let x = Float((i * 127) % 263) * 0.072 - 9.5
                let y = Float((i * 83) % 89) * 0.035 + 1.98
                let size = 0.005 + Float(i % 3) * 0.003
                disc.grid(1, 1) { u, v in
                    (SIMD3(x + (u - v) * size, y + (u + v - 1) * size, -12.1), SIMD2(u, v))
                }
            }
        }
        let glowColor: UInt32 = night ? 0xE2E8FA : 0xFFF3D4
        disc.place(night ? "moon" : "sun", in: root, material: UnlitMaterial(color: OfficeColor(glowColor).platformColor))
    }

    private func ridge(_ layer: Int, x: Float, v: Float) -> SIMD3<Float> {
        let n = Float(layer)
        let frequency: Float = waterfront ? 1.27 + 0.26 * n : 1.64
        let phase: Float = waterfront ? 0.58 * sin(0.73 * x + n) : 0
        let t = x * frequency + n * 5.2 + phase + (site == .sand ? 2 : 0)
        let contour = sin(0.83 * t) * 0.22 + sin(t * 1.82) * 0.085 + sin(t * 3.7) * 0.038
        let valley = 0.38 / (1 + 1.43 * (x + 0.68) * (x + 0.68))
        let crest = 1.10 + n * 0.62 + contour * (1 + n * 0.4) - valley
        let scale: Float = site == .snowfield ? 1.24 : site == .sand ? 0.76 : 1
        let height: Float
        if waterfront && layer == 0 {
            let bank = 0.12 + 0.045 * sin(t * 0.93)
            let slope = max(0, (v - 0.25) / 0.75)
            let base = min(1, 4 * v) * (bank + 0.29) - 0.29
            height = base + (crest - bank) * sin(slope * .pi / 2)
        } else {
            height = (crest * scale + 0.29) * sin(v * .pi / 2) - 0.29
        }
        let shore = -7.25 - 1.62 * n + sin(t * 0.76) * 0.22 + sin(t * 2.6) * 0.06
        return SIMD3(x, height, shore - v * 0.94)
    }

    func hills(in root: Entity) {
        let groups: [Float] = waterfront
            ? [-6.90, -5.28, -4.96, -3.62, -3.28, -2.48, -2.18, -1.91,
               0.91, 1.17, 1.52, 2.75, 3.10, 4.42, 4.75, 6.24]
            : [-7.1, -5.2, -3.6, -2.52, -2.02, -1.61, -1.28, -0.83,
               -0.22, 0.26, 0.72, 1.14, 1.86, 2.84, 4.2, 6.3]
        for (layer, color) in [palette.shore, palette.middle, palette.far].enumerated() {
            var hill = OutdoorMesh()
            hill.grid(148, 4) { u, v in
                let p = ridge(layer, x: 26 * u - 13, v: v)
                if waterfront {
                    let neighbor = ridge(layer, x: p.x + 0.18, v: v)
                    let facing = min(1, max(-1, (neighbor.y - p.y) * 6))
                    if layer > 0 {
                        let haze = (0.60 - 0.32 * facing) * v * (layer == 1 ? 1 : 0.67)
                        return (p, SIMD2(haze, u))
                    }
                    var shade = 0.68 + 0.18 * facing + 0.12 * v
                    let bank = max(0, 1 - abs(4 * v - 1))
                    if bank > 0 {
                        let cover = groups.reduce(Float.zero) { density, center in
                            let dx = (p.x - center) * 3.2
                            return max(density, 1 / (1 + dx * dx))
                        }
                        shade -= 0.57 * cover * bank
                    }
                    return (p, SIMD2(max(0.01, shade), u))
                }
                let fold = sin(3.1 * p.x + p.z) + 0.42 * sin(8.4 * p.x + 1.7 * p.z)
                let shade = 0.09 + v * (0.59 + fold * 0.21)
                return (p, SIMD2(shade, u))
            }
            let ramp = waterfront && layer == 0 ? OutdoorPaint.canopy : OutdoorPaint.mist
            hill.place("ridge-\(layer)", in: root, material: OutdoorPaint.sky(air(color), ramp))
        }
        shoreGrove(in: root, groups: groups)
    }

    /// Small distant pines on the far shore, never the giant egg bushes beside Heron.
    private func shoreGrove(in root: Entity, groups: [Float]) {
        var grove = OutdoorMesh()
        var frost = OutdoorMesh()
        for (index, group) in groups.enumerated() {
            for i in 0..<(index.isMultiple(of: 3) ? 3 : 2) {
                let x = group + Float(i - 1) * 0.126
                let depth: Float = waterfront ? 0.25 : 0.36 + 0.06 * Float((index + i) % 4)
                var foot = ridge(0, x: x, v: depth)
                foot.y -= 0.078
                let height = 0.23 + 0.072 * Float((index * 3 + i * 4) % 6)
                switch site {
                case .sand:
                    grove.mound(foot, radius: 0.57 * height, height: height * 0.41, sides: 10)
                case .lawn, .plaza:
                    grove.mound(foot, radius: 0.46 * height, height: height * 0.83, sides: 12, lobes: 0.12)
                case .terrace, .deck:
                    if site == .terrace && i == 0 {
                        grove.mound(foot, radius: 0.14 + height * 0.15, height: height * 0.49,
                                    depth: 0.62, sides: 8, lobes: 0.16)
                    } else {
                        let lean = 0.075 * height * sin(group * 3 + Float(i))
                        grove.turned(foot, radius: height * 0.33, height: height,
                                     profile: [(0, 0.79), (0.10, 1), (0.28, 0.61), (0.30, 0.78),
                                               (0.40, 0.68), (0.56, 0.37), (0.58, 0.51), (0.73, 0.32), (1, 0.02)],
                                     sides: 8, depth: 0.78, drift: SIMD2(lean, 0), lobes: 0.14)
                    }
                case .snowfield:
                    fir(at: foot, height: height, sides: 6, trees: &grove, snow: &frost)
                }
            }
        }
        grove.place("shore-grove", in: root, material: OutdoorPaint.sky(air(palette.trees), OutdoorPaint.canopy))
        frost.place("shore-frost", in: root, material: OutdoorPaint.sky(air(0xDCE7F1), OutdoorPaint.mist))
    }

    private func fir(at foot: SIMD3<Float>, height: Float, sides: Int = 14,
                     trees: inout OutdoorMesh, snow: inout OutdoorMesh) {
        for i in 0..<3 {
            let y = Float(i) * 0.23
            let base = foot + SIMD3<Float>(0, y * height, 0)
            let radius = (0.32 - y * 0.31) * height
            let rise = height * (0.62 - 0.17 * y)
            trees.turned(base, radius: radius, height: rise,
                         profile: [(0, 0.56), (0.1, 0.94), (0.17, 1), (0.26, 0.91), (0.71, 0.31), (1, 0.03)],
                         sides: sides, lobes: 0.14)
            if site == .snowfield {
                snow.turned(base + SIMD3(0, rise * 0.21, 0), radius: radius * 0.98, height: rise * 0.8,
                            profile: [(0, 0.84), (0.08, 1), (0.24, 0.78), (0.64, 0.32), (1, 0.05)],
                            sides: sides, lobes: 0.12)
            }
        }
    }

    func foreground(in root: Entity) {
        switch site {
        case .terrace:
            railing(in: root)
            garden(in: root)
        case .deck:
            railing(in: root)
        case .plaza:
            garden(in: root)
        case .lawn, .sand, .snowfield:
            verge(in: root)
        }
    }

    private func railing(in root: Entity) {
        let deck = site == .deck
        let finish = OutdoorPaint.solid(deck ? 0x976A47 : 0xD4C8B1)
        var posts = OutdoorMesh()
        var bands = OutdoorMesh()
        var cord = OutdoorMesh()
        let spacing: Float = deck ? 1.87 : 0.74
        let z: Float = -3.38
        for i in -12...12 {
            let x = (Float(i) + 0.5) * spacing - 0.21
            guard abs(x) < 8.6 else { continue }
            posts.turned(SIMD3(x, 0, z), radius: deck ? 0.078 : 0.066, height: deck ? 0.51 : 0.32,
                         profile: deck ? [(0, 1), (0.95, 1), (1, 0.85)]
                                       : [(0, 1), (0.26, 1), (0.38, 0.7), (0.8, 0.56), (0.87, 1), (1, 1)])
            bands.turned(SIMD3(x, deck ? 0.40 : 0.256, z), radius: deck ? 0.083 : 0.067,
                         height: deck ? 0.05 : 0.018, profile: [(0, 0.98), (0.1, 1), (0.9, 1), (1, 0.98)])
            if deck && x + spacing < 8.6 {
                cord.grid(16, 7) { u, v in
                    let sag = 0.55 * u * (1 - u)
                    let angle = v * 2 * Float.pi
                    return (SIMD3(x + u * spacing, 0.42 - sag + 0.014 * sin(angle), z + 0.014 * cos(angle)), SIMD2(u, v))
                }
            }
        }
        posts.place("posts", in: root, material: finish)
        var bronze = OutdoorPaint.solid(0xBB904F, roughness: 0.34)
        bronze.metallic = 0.68
        bands.place("brass-collars", in: root, material: bronze)
        if deck {
            cord.place("mooring-line", in: root, material: OutdoorPaint.solid(0xD6B784))
        } else {
            let rail = RealityMesh.roundedBox(size: SIMD3(17.8, 0.08, 0.21), cornerRadius: 0.018)
            for y: Float in [0.04, 0.35] {
                let ledge = ModelEntity(mesh: rail, materials: [finish])
                ledge.name = "balustrade"
                ledge.position = SIMD3(0, y, z)
                root.addChild(ledge)
            }
        }
    }

    private func garden(in root: Entity) {
        let citrus = site == .plaza
        var pots = OutdoorMesh(), soil = OutdoorMesh(), foliage = OutdoorMesh(), blossom = OutdoorMesh()
        let starts: [SIMD3<Float>] = [SIMD3(-3.35, 0, -2.65), SIMD3(-1.19, 0, -2.08),
                                     SIMD3(0.86, 0, -2.32), SIMD3(3.1, 0, -2.84)]
        for (index, p) in starts.enumerated() {
            let height: Float = index.isMultiple(of: 2) ? 0.35 : 0.27
            let radius: Float = citrus ? 0.21 : 0.165
            OfficeInterior.contact(in: root, at: p, width: radius * 5.7, depth: radius * 4.6)
            pots.turned(p, radius: radius, height: height,
                        profile: [(0, 0.68), (0.1, 0.73), (0.18, 0.8), (0.83, 0.93),
                                  (0.85, 1), (0.96, 1), (1, 0.95)], sides: 22)
            let rim = p + SIMD3<Float>(0, height, 0)
            soil.turned(rim, radius: radius * 0.86, height: 0.005, profile: [(0, 1), (1, 0.98)])
            if citrus {
                let drift: Float = index.isMultiple(of: 2) ? 0.048 : -0.065
                soil.turned(rim, radius: 0.031, height: 0.49, profile: [(0, 1), (0.44, 0.86), (1, 0.54)],
                            drift: SIMD2(drift, 0))
                let crown = rim + SIMD3<Float>(drift, 0.30, 0)
                foliage.mound(crown, radius: 0.245, height: 0.54, sides: 20, lobes: 0.095)
                foliage.mound(crown + SIMD3(-0.15, 0.06, 0.05), radius: 0.155, height: 0.31)
                for i in 0..<8 {
                    let angle = Float(i) * 2.4
                    let offset = SIMD3<Float>(0.222 * sin(angle), 0.135 + 0.032 * Float(i), 0.222 * cos(angle))
                    blossom.mound(crown + offset, radius: 0.036, height: 0.066, sides: 10)
                }
            }
            for i in 0..<21 {
                let angle = Float(i) * 2.4
                let size: Float = citrus ? 0.12 : 0.23
                let span = size * (0.65 + 0.06 * Float(i % 7))
                let base = rim + SIMD3<Float>(0.04 * sin(angle), 0, 0.04 * cos(angle))
                foliage.sprig(base, length: span, angle: angle, reach: size * 0.64)
                if !citrus && i.isMultiple(of: 3) {
                    let head = base + SIMD3<Float>(size * 0.64 * sin(angle), span - 0.025, size * 0.64 * cos(angle))
                    blossom.turned(head, radius: 0.024, height: 0.088,
                                   profile: [(0, 0.33), (0.23, 1), (0.77, 0.67), (1, 0.18)], sides: 8, lobes: 0.14)
                }
            }
        }
        pots.place("planters", in: root, material: OutdoorPaint.solid(citrus ? 0xBE7856 : 0x699D98, roughness: 0.42))
        soil.place("soil", in: root, material: OutdoorPaint.solid(0x624232))
        var green = OutdoorPaint.solid(citrus ? 0x477C49 : 0x52816C)
        green.faceCulling = .none
        foliage.place("foliage", in: root, material: green)
        blossom.place("blossom", in: root, material: OutdoorPaint.solid(citrus ? 0xFFA33F : 0xB292D8))
    }

    private func verge(in root: Entity) {
        var banks = OutdoorMesh(), plants = OutdoorMesh(), accent = OutdoorMesh()
        let frozen = site == .snowfield
        let dry = site == .sand
        let height: Float = dry ? 0.47 : frozen ? 0.32 : 0.14
        banks.grid(96, 12) { u, v in
            let x = 28 * u - 14
            let rise = height * (1.12 + 0.4 * sin(x * 1.7 + v) + 0.25 * sin(x * 3.4)) * sin(.pi * v) - 0.035
            return (SIMD3(x, rise, -3.55 - 8.6 * v + 0.4 * sin(x * 1.3)), SIMD2(u, v))
        }
        let clusters: [SIMD3<Float>] = [SIMD3(-4, 0, -2), SIMD3(-2.33, 0, -3.1), SIMD3(-1.47, 0, -3.65),
                                       SIMD3(-1.23, 0, -1.55), SIMD3(0.91, 0, -1.86), SIMD3(0.99, 0, -3.9),
                                       SIMD3(1.76, 0, -2.7), SIMD3(3.03, 0, -2.44)]
        for (i, p) in clusters.enumerated() {
            let foot = p - SIMD3<Float>(0, 0.10, 0)
            banks.mound(foot, radius: 0.36, height: height * 0.5 + 0.12, depth: 1.5)
            if frozen {
                if p.z < -2.25 {
                    fir(at: p, height: 1.08 + 0.15 * Float(i % 4), trees: &plants, snow: &accent)
                }
            } else {
                let base = p + SIMD3<Float>(0, height * 0.47, 0)
                for j in 0..<15 {
                    let angle = Float(j) * 2.4 + p.x
                    let reach = 0.04 + Float(j % 7) * 0.021
                    let length = (dry ? 0.19 : 0.08) + Float((j + i) % 5) * 0.025
                    plants.sprig(base, length: length, angle: angle, reach: reach)
                    if !dry && j.isMultiple(of: 3) {
                        let tip = base + SIMD3<Float>(reach * sin(angle), length - 0.018, reach * cos(angle))
                        accent.mound(tip, radius: 0.023, height: 0.025, sides: 8)
                    }
                }
                if dry {
                    accent.mound(p + SIMD3(0.22, -0.02, 0.13), radius: 0.17, height: 0.28, depth: 0.82)
                }
            }
        }
        banks.place("bank", in: root, material: OutdoorPaint.solid(frozen ? 0xDFEBF1 : dry ? 0xCFB482 : 0x719653))
        var leaves = OutdoorPaint.solid(frozen ? 0x40696E : dry ? 0x758659 : 0x467638)
        leaves.faceCulling = .none
        plants.place("plants", in: root, material: leaves)
        accent.place("tips", in: root, material: OutdoorPaint.solid(frozen ? 0xF3F7FA : dry ? 0xBC8960 : 0xFFD068))
    }
}
#endif
