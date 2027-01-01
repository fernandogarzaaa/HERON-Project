#if os(iOS)
import HeronAvatar
import HeronPlaces
import SceneKit
import UIKit

extension LakeScenery {
    /// Grey dust with craters and boulders, old rounded hills, a black sky and the Earth. The same at every hour.
    static func moon(_ p: Palette) -> Built {
        let root = SCNNode()

        // Where the craters are (x, z, radius): all clear of where characters stand.
        let craters: [SIMD3<Float>] = [SIMD3(-3.5, -22, 4), SIMD3(8, -33, 6), SIMD3(-15, -47, 11), SIMD3(13, -72, 15),
                                       SIMD3(-10.5, -10, 1.7), SIMD3(9.5, -12, 1.5), SIMD3(-30, -20, 8), SIMD3(27, -24, 9)]

        // The ground is one surface with the craters pressed into it, so a bowl is never covered by a flat floor.
        // Points lie close together where the camera is near and spread out with distance.
        var half: [Float] = [0]
        var reach: Float = 0
        while reach < 160 {
            reach += max(0.65, (reach - 14) * 0.09)
            half.append(reach)
        }
        let across: [Float] = half.dropFirst().reversed().map { -$0 } + half
        var along: [Float] = []
        var z: Float = 17
        while z > -300 {
            along.append(z)
            z -= max(0.65, (-z - 35) * 0.075)
        }
        along.append(-300)
        var land: [SIMD3<Float>] = []
        land.reserveCapacity(across.count * along.count)
        for deep in along {
            for x in across { land.append(SIMD3(x, moonHeight(x, deep, craters), deep)) }
        }
        let floor = SCNNode(geometry: moonGrid(land, columns: across.count, tile: 4, material: moonRegolith()))
        floor.renderingOrder = -1
        root.addChildNode(floor)

        // Boulders. Three shapes, turned and stretched, then merged so they are drawn in one go.
        let stone = finish(SIMD3(0.36, 0.35, 0.335), rough: 0.95)
        var dice = Dice(23)
        var shapes: [SCNGeometry] = []
        for _ in 0..<3 { shapes.append(moonRock(&dice, stone)) }
        let rocks = SCNNode()
        var spots: [SIMD3<Float>] = []
        // Thrown out of the craters: most lie on and just outside the rim.
        for crater in craters {
            let count = Int(crater.z) + 6
            for _ in 0..<count {
                let angle = dice.next(0, 6.283), out = crater.z * dice.next(0.9, 1.7)
                let size = dice.next(0.08, 0.22) + (dice.next(0, 1) < 0.15 ? dice.next(0.2, 0.6) : 0)
                spots.append(SIMD3(crater.x + cos(angle) * out, crater.y + sin(angle) * out, size))
            }
        }
        // And strewn about: mostly small, now and then a big one.
        for _ in 0..<150 {
            let x = dice.next(-32, 32), deep = dice.next(-85, 15), pick = dice.next(0, 1)
            spots.append(SIMD3(x, deep, 0.09 + pick * pick * pick * pick * 0.8))
        }
        for spot in spots {
            // Nothing between the camera and the characters.
            if abs(spot.x) < 6.5 + spot.z && spot.y > -13.5 - spot.z { continue }
            let rock = SCNNode(geometry: shapes[Int(dice.next(0, 2.999))])
            let size = spot.z
            rock.simdScale = SIMD3(size * dice.next(0.8, 1.3), size * dice.next(0.55, 0.9), size * dice.next(0.8, 1.2))
            // Sunk a little into the dust.
            rock.simdPosition = SIMD3(spot.x, moonHeight(spot.x, spot.y, craters) + size * 0.25, spot.y)
            rock.simdEulerAngles = SIMD3(dice.next(-0.3, 0.3), dice.next(0, 6.283), dice.next(-0.3, 0.3))
            rocks.addChildNode(rock)
        }
        root.addChildNode(rocks.flattenedClone())

        // Three ranges of old, soft hills. Kept low enough that the Earth clears them.
        let slope = finish(SIMD3(0.34, 0.335, 0.33), rough: 1)
        root.addChildNode(moonHills(at: -115, deep: 22, width: 220, tall: 4.5, seed: 31, material: slope))
        root.addChildNode(moonHills(at: -205, deep: 38, width: 360, tall: 10, seed: 47, material: slope))
        root.addChildNode(moonHills(at: -320, deep: 55, width: 520, tall: 18, seed: 59, material: slope))

        // The Earth, low and to the right so that it is in the picture on a tall screen.
        root.addChildNode(moonEarth(at: SIMD3(36, 36, -388), radius: 14))

        settle(root)
        let air = simd_mix(SIMD3<Float>(0.012, 0.014, 0.022), p.low, SIMD3<Float>(repeating: 0.3))
        let zenith = simd_mix(SIMD3<Float>(0.004, 0.005, 0.009), p.top, SIMD3<Float>(repeating: 0.15))
        // No air up here: the fog starts beyond everything.
        return Built(node: root, sky: moonSky(zenith: zenith, horizon: air),
                     air: OfficeColor(rgb: air).platformColor, airFrom: 900, airTo: 4000)
    }

    /// How high the land is at a point.
    private static func moonHeight(_ x: Float, _ z: Float, _ craters: [SIMD3<Float>]) -> Float {
        // Flat where characters stand and in front of the camera, so feet and shadows sit on it.
        let outX: Float = max(0, abs(x) - 6.5), outZ: Float = max(0, -13 - z)
        let free: Float = min(1, (outX * outX + outZ * outZ).squareRoot() / 5)
        if free <= 0 { return 0 }
        // Long gentle swells.
        var high: Float = sin(x * 0.13 + z * 0.07) * 0.22 + sin(x * 0.05 - z * 0.11 + 1.7) * 0.3
        for crater in craters {
            let radius = crater.z, dx = x - crater.x, dz = z - crater.y
            let d: Float = (dx * dx + dz * dz).squareRoot() / radius
            if d > 2.4 { continue }
            let rim: Float = radius * 0.085, depth: Float = radius * 0.2
            let lip: Float = rim * exp(-(d - 1) * (d - 1) / 0.08)
            let skirt: Float = rim * 0.35 * max(0, 1 - abs(d - 1) / 1.4)
            let bowl: Float = d < 1 ? depth * (1 - d * d) : 0
            high += lip + skirt - bowl
        }
        return high * free
    }

    /// A surface through rows of points. Rows run from near to far, each from left to right.
    /// `tile` is how many metres one picture of the material covers.
    private static func moonGrid(_ points: [SIMD3<Float>], columns: Int, tile: Float, material: SCNMaterial) -> SCNGeometry {
        let rows = points.count / columns
        var places: [SCNVector3] = [], normals: [SCNVector3] = [], marks: [CGPoint] = []
        var corners: [UInt32] = []
        for r in 0..<rows {
            for c in 0..<columns {
                let here = points[r * columns + c]
                let left = points[r * columns + max(0, c - 1)], right = points[r * columns + min(columns - 1, c + 1)]
                let front = points[max(0, r - 1) * columns + c], back = points[min(rows - 1, r + 1) * columns + c]
                let n = simd_normalize(simd_cross(right - left, back - front))
                places.append(SCNVector3(here.x, here.y, here.z))
                normals.append(SCNVector3(n.x, n.y, n.z))
                marks.append(CGPoint(x: CGFloat(here.x / tile), y: CGFloat(here.z / tile)))
            }
        }
        for r in 0..<(rows - 1) {
            for c in 0..<(columns - 1) {
                let a = UInt32(r * columns + c), b = a + 1, d = a + UInt32(columns), e = d + 1
                corners.append(contentsOf: [a, b, d, b, e, d])
            }
        }
        let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: places), SCNGeometrySource(normals: normals), SCNGeometrySource(textureCoordinates: marks)],
                                elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)])
        shape.materials = [material]
        return shape
    }

    /// Powdery dust with small pits and pebbles.
    private static func moonRegolith() -> SCNMaterial {
        let side = 512
        var dice = Dice(19)
        var high = [Float](repeating: 0.5, count: side * side)
        var speck = [Float](repeating: 0, count: side * side)
        for y in 0..<side {
            for x in 0..<side {
                let i = y * side + x
                let lumps: Float = noise(x, y, side: side, cells: 12, seed: 3) - 0.5
                let tread: Float = noise(x, y, side: side, cells: 40, seed: 5) - 0.5
                let grain: Float = dice.next(-1, 1)
                high[i] += lumps * 0.3 + tread * 0.14 + grain * 0.012
                speck[i] = grain * 0.022
            }
        }
        // Pits are pressed in with a small rim; pebbles stand up and are a shade lighter.
        for n in 0..<420 {
            let pebble = n % 3 == 0
            let cx = Int(dice.next(0, 511)), cy = Int(dice.next(0, 511))
            let radius: Float = pebble ? dice.next(1.5, 5) : dice.next(2.5, 13) * dice.next(0.4, 1)
            let span = Int(radius * 1.5) + 1
            for dy in -span...span {
                for dx in -span...span {
                    let d: Float = Float(dx * dx + dy * dy).squareRoot() / radius
                    if d >= 1.5 { continue }
                    let i = ((cy + dy + side) % side) * side + (cx + dx + side) % side
                    if pebble {
                        if d < 1 {
                            high[i] += (1 - d * d).squareRoot() * radius * 0.045
                            speck[i] += 0.03
                        }
                    } else if d < 1 {
                        high[i] -= (1 - d * d) * radius * 0.03
                        speck[i] -= (1 - d) * 0.03
                    } else {
                        high[i] += (1.5 - d) * (d - 1) * radius * 0.06
                    }
                }
            }
        }
        let material = textured(side: side, across: 1, along: 1, relief: 2.2,
                                height: { x, y in high[y * side + x] },
                                color: { x, y, h in
                                    let tone: Float = (h - 0.5) * 0.1 + speck[y * side + x]
                                    return SIMD3<Float>(0.39, 0.378, 0.362) + SIMD3<Float>(repeating: tone)
                                },
                                rough: { _, _, _ in 0.96 })
        // Broad darker and lighter patches, so the repeating picture does not show.
        let wide = 128
        var patches = [UInt8](repeating: 255, count: wide * wide * 4)
        for y in 0..<wide {
            for x in 0..<wide {
                let i = (y * wide + x) * 4
                let big: Float = noise(x, y, side: wide, cells: 5, seed: 41), small: Float = noise(x, y, side: wide, cells: 13, seed: 43)
                let shade = byte(0.74 + big * 0.28 + small * 0.12)
                (patches[i], patches[i + 1], patches[i + 2]) = (shade, shade, shade)
            }
        }
        material.multiply.contents = image(patches, wide)
        // One patch picture covers 44 m; the ground's own marks count in tiles of 4 m.
        material.multiply.contentsTransform = SCNMatrix4MakeScale(1.0 / 11.0, 1.0 / 11.0, 1)
        (material.multiply.wrapS, material.multiply.wrapT) = (.repeat, .repeat)
        material.multiply.mipFilter = .linear
        return material
    }

    /// An angular stone of radius about 1: a twenty-sided body with its corners pushed in and out, each face flat.
    private static func moonRock(_ dice: inout Dice, _ material: SCNMaterial) -> SCNGeometry {
        let t: Float = 1.618
        var tips: [SIMD3<Float>] = [SIMD3(-1, t, 0), SIMD3(1, t, 0), SIMD3(-1, -t, 0), SIMD3(1, -t, 0),
                                    SIMD3(0, -1, t), SIMD3(0, 1, t), SIMD3(0, -1, -t), SIMD3(0, 1, -t),
                                    SIMD3(t, 0, -1), SIMD3(t, 0, 1), SIMD3(-t, 0, -1), SIMD3(-t, 0, 1)]
        for i in tips.indices { tips[i] = simd_normalize(tips[i]) * dice.next(0.65, 1.3) }
        let faces: [Int] = [0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11,
                            1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
                            3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9,
                            4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1]
        var places: [SCNVector3] = [], normals: [SCNVector3] = []
        var corners: [UInt32] = []
        for first in stride(from: 0, to: faces.count, by: 3) {
            let a = tips[faces[first]], b = tips[faces[first + 1]], c = tips[faces[first + 2]]
            let n = simd_normalize(simd_cross(b - a, c - a))
            for point in [a, b, c] {
                corners.append(UInt32(places.count))
                places.append(SCNVector3(point.x, point.y, point.z))
                normals.append(SCNVector3(n.x, n.y, n.z))
            }
        }
        let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: places), SCNGeometrySource(normals: normals)],
                                elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)])
        shape.materials = [material]
        return shape
    }

    /// A range of rounded hills: it rises from its front foot to a wandering crest and drops behind.
    private static func moonHills(at z: Float, deep: Float, width: Float, tall: Float, seed: UInt64, material: SCNMaterial) -> SCNNode {
        let columns = 97
        let rows: [SIMD2<Float>] = [SIMD2(1, 0), SIMD2(0.75, 0.38), SIMD2(0.5, 0.71), SIMD2(0.25, 0.92), SIMD2(0, 1), SIMD2(-0.3, 0.7), SIMD2(-0.6, 0)]
        var points: [SIMD3<Float>] = []
        for row in rows {
            for c in 0..<columns {
                let x = (Float(c) / Float(columns - 1) - 0.5) * width
                let broad: Float = noise(c, 0, side: columns, cells: 6, seed: seed), fine: Float = noise(c, 0, side: columns, cells: 17, seed: seed &+ 1)
                let crest: Float = tall * (0.2 + broad * 0.65 + fine * 0.15)
                // The slopes wander a little in and out, so the light finds shapes on them.
                let wander: Float = (noise(c, Int(row.y * 40), side: columns, cells: 11, seed: seed &+ 2) - 0.5) * deep * 0.3
                points.append(SIMD3(x, crest * row.y - 0.3, z + deep * row.x + wander))
            }
        }
        return SCNNode(geometry: moonGrid(points, columns: columns, tile: 4, material: material))
    }

    /// The Earth: seas, land and swirls of cloud, lit by the same light as everything else, with a thin blue edge of air.
    private static func moonEarth(at: SIMD3<Float>, radius: CGFloat) -> SCNNode {
        let wide = 512, tall = 256
        var bytes = [UInt8](repeating: 255, count: wide * tall * 4)
        for y in 0..<tall {
            let polar: Float = abs(Float(y) / Float(tall - 1) - 0.5) * 2
            for x in 0..<wide {
                let i = (y * wide + x) * 4
                let shape: Float = noise(x, y, side: wide, cells: 6, seed: 71) * 0.7 + noise(x, y, side: wide, cells: 22, seed: 73) * 0.3
                let dry: Float = noise(x, y, side: wide, cells: 14, seed: 79)
                var c = SIMD3<Float>(0.07, 0.23, 0.49)
                if shape > 0.55 {
                    c = simd_mix(SIMD3<Float>(0.19, 0.37, 0.18), SIMD3<Float>(0.56, 0.45, 0.28), SIMD3<Float>(repeating: dry))
                }
                // Clouds are noise looked up a little to the side of itself, which drags them into swirls.
                let twist = Int((noise(x, y, side: wide, cells: 7, seed: 83) - 0.5) * 110)
                let bank: Float = noise(x + twist, y * 2 + twist, side: wide, cells: 11, seed: 89) * 0.68
                let wisp: Float = noise(x - twist, y + twist, side: wide, cells: 37, seed: 97) * 0.32
                var cover: Float = min(1, max(0, (bank + wisp - 0.47) * 4.5))
                if polar > 0.84 { cover = max(cover, min(1, (polar - 0.84) * 12)) }
                c = simd_mix(c, SIMD3<Float>(0.95, 0.96, 0.98), SIMD3<Float>(repeating: cover))
                (bytes[i], bytes[i + 1], bytes[i + 2]) = (byte(c.x), byte(c.y), byte(c.z))
            }
        }
        let paint = SCNMaterial()
        paint.lightingModel = .lambert
        paint.diffuse.contents = moonPicture(bytes, wide: wide, tall: tall)
        paint.diffuse.mipFilter = .linear
        let globe = SCNSphere(radius: radius)
        globe.segmentCount = 40
        globe.materials = [paint]
        let earth = SCNNode(geometry: globe)
        earth.simdPosition = at
        earth.simdEulerAngles = SIMD3(0.25, 0.6, -0.35)

        // Only the inside of a slightly larger ball is drawn, so it shows just around the edge.
        let glow = SCNMaterial()
        glow.lightingModel = .constant
        glow.diffuse.contents = UIColor(red: 0.42, green: 0.64, blue: 1, alpha: 1)
        glow.transparency = 0.28
        glow.cullMode = .front
        glow.writesToDepthBuffer = false
        let shell = SCNSphere(radius: radius * 1.045)
        shell.segmentCount = 40
        shell.materials = [glow]
        earth.addChildNode(SCNNode(geometry: shell))
        return earth
    }

    private static func moonPicture(_ bytes: [UInt8], wide: Int, tall: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: wide, height: tall, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: wide * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Black sky all around with stars and the faint band of the Milky Way. The horizon is the middle row.
    private static func moonSky(zenith: SIMD3<Float>, horizon: SIMD3<Float>) -> UIImage {
        let size = CGSize(width: 1024, height: 512)
        let format = UIGraphicsImageRendererFormat()
        (format.scale, format.opaque) = (1, true)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let c = context.cgContext, space = CGColorSpaceCreateDeviceRGB()
            func ui(_ v: SIMD3<Float>, _ alpha: CGFloat = 1) -> CGColor { UIColor(red: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: alpha).cgColor }
            let lift = horizon + SIMD3<Float>(0.012, 0.018, 0.032)
            let below = SIMD3<Float>(0.07, 0.07, 0.072)
            if let fall = CGGradient(colorsSpace: space, colors: [ui(zenith), ui(zenith), ui(lift), ui(below), ui(below)] as CFArray, locations: [0, 0.34, 0.5, 0.53, 1]) {
                c.drawLinearGradient(fall, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            var dice = Dice(29)
            // The Milky Way: a slanting wave of very faint soft patches, drawn a few times over.
            let milk = SIMD3<Float>(0.62, 0.68, 0.85)
            if let puff = CGGradient(colorsSpace: space, colors: [ui(milk, 0.035), ui(milk, 0)] as CFArray, locations: [0, 1]) {
                for _ in 0..<420 {
                    let x = dice.next(0, 1024), off = dice.next(-18, 18)
                    let y: Float = 150 + sin(x / 1024 * 6.283 + 1) * 95 + off
                    let r = CGFloat(dice.next(6, 22)), at = CGPoint(x: CGFloat(x), y: CGFloat(y))
                    c.drawRadialGradient(puff, startCenter: at, startRadius: 0, endCenter: at, endRadius: r, options: [])
                }
            }
            // The picture is shown large, so the stars are drawn very small. Most are faint, a few bright.
            let tints: [SIMD3<Float>] = [SIMD3(1, 1, 1), SIMD3(0.78, 0.85, 1), SIMD3(1, 0.92, 0.8)]
            for n in 0..<1200 {
                let x = dice.next(0, 1024)
                var y = dice.next(0, 254)
                // Every fourth star belongs to the Milky Way.
                if n % 4 == 0 { y = 150 + sin(x / 1024 * 6.283 + 1) * 95 + dice.next(-16, 16) }
                let rank = dice.next(0, 1), bright = rank * rank * rank
                let s = CGFloat(0.45 + bright * 1.0)
                c.setFillColor(ui(tints[n % 3], CGFloat(0.22 + bright * 0.75)))
                c.fillEllipse(in: CGRect(x: CGFloat(x), y: CGFloat(y), width: s, height: s))
            }
        }
    }
}
#endif
