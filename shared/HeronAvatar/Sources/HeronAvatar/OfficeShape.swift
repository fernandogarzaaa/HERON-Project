import SceneKit
import simd

/// A colour in linear light, which is how SceneKit reads colours stored on a shape's points.
public struct OfficeColor: Equatable, Sendable {
    public var rgb: SIMD3<Float>

    public init(rgb: SIMD3<Float>) { self.rgb = rgb }

    public init(_ hex: UInt32) {
        func linear(_ shift: UInt32) -> Float {
            let v = Float((hex >> shift) & 0xFF) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        rgb = v3(linear(16), linear(8), linear(0))
    }

    /// `#rrggbb`. Anything else is grey.
    public init(css: String) {
        let digits = css.dropFirst()
        self.init(css.hasPrefix("#") && digits.count == 6 ? UInt32(digits, radix: 16) ?? 0x888888 : 0x888888)
    }

    /// The same hue, lighter or darker.
    public func shaded(_ by: Float) -> OfficeColor {
        let high = rgb.max(), low = rgb.min(), light = (high + low) / 2, spread = high - low
        var hue: Float = 0, full: Float = 0
        if spread > 0 {
            full = light <= 0.5 ? spread / (high + low) : spread / (2 - high - low)
            if high == rgb.x { hue = (rgb.y - rgb.z) / spread + (rgb.y < rgb.z ? 6 : 0) }
            else if high == rgb.y { hue = (rgb.z - rgb.x) / spread + 2 }
            else { hue = (rgb.x - rgb.y) / spread + 4 }
            hue /= 6
        }
        let l = min(1, max(0, light + by))
        let q = l <= 0.5 ? l * (1 + full) : l + full - l * full
        let p = 2 * l - q
        func part(_ raw: Float) -> Float {
            let t = raw < 0 ? raw + 1 : raw > 1 ? raw - 1 : raw
            if t < 1 / 6 { return p + (q - p) * 6 * t }
            if t < 1 / 2 { return q }
            if t < 2 / 3 { return p + (q - p) * 6 * (2 / 3 - t) }
            return p
        }
        return OfficeColor(rgb: v3(part(hue + 1 / 3), part(hue), part(hue - 1 / 3)))
    }

    /// Halfway between the strongest and the weakest part, in linear light.
    var lightness: Float { (rgb.max() + rgb.min()) / 2 }

    public var platformColor: PlatformColor {
        func gamma(_ v: Float) -> CGFloat { CGFloat(v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055) }
        return platformSRGB(gamma(rgb.x), gamma(rgb.y), gamma(rgb.z))
    }

    public static let slate = OfficeColor(0x3F7CAC), sky = OfficeColor(0x8FC1E3), lagoon = OfficeColor(0x2F9A93), reed = OfficeColor(0x74A552)
    public static let rose = OfficeColor(0xD66F94), clay = OfficeColor(0xCC7650), cream = OfficeColor(0xEFE4D2), night = OfficeColor(0x3A4656)
    public static let ink = OfficeColor(0x1E2731), white = OfficeColor(0xF7F5F0), beak = OfficeColor(0xD9743A)
    public static let gold = OfficeColor(0xE3A81C), violet = OfficeColor(0x8E78C8), red = OfficeColor(0xC8473B), chosen = OfficeColor(0x5A9BC8)

    /// A colour of a look: one of the eight names, or `#rrggbb`. Anything else is the first one.
    public static func named(_ name: String) -> OfficeColor {
        if let hex = AgentLook.hex(name) { return OfficeColor(hex) }
        return switch name {
        case "sky": .sky
        case "lagoon": .lagoon
        case "reed": .reed
        case "rose": .rose
        case "clay": .clay
        case "cream": .cream
        case "night": .night
        default: .slate
        }
    }

    public static func skin(_ name: String) -> OfficeColor {
        switch name {
        case "s1": OfficeColor(0xF6D7C0)
        case "s3": OfficeColor(0xC68B62)
        case "s4": OfficeColor(0x96613F)
        case "s5": OfficeColor(0x5F3B28)
        default: OfficeColor(0xE6B48F)
        }
    }
}

/// Collects simple solids with their colours into one mesh, so a whole room is one thing to draw.
/// The measurements are the web office's (`assets/office/office.js`), so both look the same.
public final class OfficeShape {
    public private(set) var points: [SIMD3<Float>] = []
    public private(set) var normals: [SIMD3<Float>] = []
    private var colors: [SIMD4<Float>] = []
    public private(set) var indices: [UInt32] = []

    public init() {}

    struct Solid {
        var points: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []

        mutating func add(_ point: SIMD3<Float>, _ normal: SIMD3<Float>) {
            points.append(point)
            normals.append(normal)
        }

        /// Four corners in order around a flat face.
        mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ normal: SIMD3<Float>) {
            let start = UInt32(points.count)
            for corner in [a, b, c, d] { add(corner, normal) }
            indices += [start, start + 1, start + 2, start, start + 2, start + 3]
        }

        /// Joins the last `rows` × `columns` points into a sheet.
        mutating func sheet(from start: Int, rows: Int, columns: Int) {
            for r in 0..<(rows - 1) {
                for c in 0..<(columns - 1) {
                    let a = UInt32(start + r * columns + c), b = a + 1
                    let d = a + UInt32(columns), e = d + 1
                    indices += [a, d, b, b, d, e]
                }
            }
        }
    }

    public static func rotation(_ x: Float, _ y: Float, _ z: Float) -> simd_quatf {
        let qx = simd_quatf(angle: x, axis: v3(1, 0, 0))
        let qy = simd_quatf(angle: y, axis: v3(0, 1, 0))
        let qz = simd_quatf(angle: z, axis: v3(0, 0, 1))
        return qx * qy * qz
    }

    func add(_ solid: Solid, _ color: OfficeColor, _ at: SIMD3<Float>, _ turn: SIMD3<Float>, _ scale: SIMD3<Float>) {
        let base = UInt32(points.count), q = Self.rotation(turn.x, turn.y, turn.z)
        for p in solid.points { points.append(at + q.act(p * scale)) }
        for n in solid.normals { normals.append(simd_normalize(q.act(n / scale))) }
        colors.append(contentsOf: repeatElement(SIMD4(color.rgb, 1), count: solid.points.count))
        var i = 0
        while i < solid.indices.count {
            let a = base + solid.indices[i]
            var b = base + solid.indices[i + 1], c = base + solid.indices[i + 2]
            i += 3
            let pa = points[Int(a)], face = simd_cross(points[Int(b)] - pa, points[Int(c)] - pa)
            if simd_length_squared(face) < 1e-14 { continue }
            // Every face is wound so that its front is outside.
            let out = normals[Int(a)] + normals[Int(b)] + normals[Int(c)]
            if simd_dot(face, out) < 0 { swap(&b, &c) }
            indices.append(a)
            indices.append(b)
            indices.append(c)
        }
    }

    /// A box with soft edges.
    @discardableResult
    public func box(_ w: Float, _ h: Float, _ d: Float, _ color: OfficeColor, _ x: Float, _ y: Float, _ z: Float, _ radius: Float = 0.04,
             rx: Float = 0, ry: Float = 0, rz: Float = 0) -> OfficeShape {
        let r = min(radius, w / 2.01, h / 2.01, d / 2.01)
        let half = v3(w / 2 - r, h / 2 - r, d / 2 - r)
        let steps: [Float] = [-0.5, -0.3, -0.1, 0.1, 0.3, 0.5]
        var solid = Solid()
        for axis in 0..<3 {
            for side: Float in [-0.5, 0.5] {
                let start = solid.points.count
                for u in steps {
                    for v in steps {
                        var p = v3(0, 0, 0)
                        p[axis] = side
                        p[(axis + 1) % 3] = u
                        p[(axis + 2) % 3] = v
                        let n = simd_normalize(p)
                        solid.add(half * simd_sign(p) + n * r, n)
                    }
                }
                solid.sheet(from: start, rows: 6, columns: 6)
            }
        }
        add(solid, color, v3(x, y, z), v3(rx, ry, rz), v3(1, 1, 1))
        return self
    }

    /// A box with sharp edges, for what is too thin to have soft ones.
    @discardableResult
    public func crate(_ w: Float, _ h: Float, _ d: Float, _ color: OfficeColor, _ x: Float, _ y: Float, _ z: Float,
                      rx: Float = 0, ry: Float = 0, rz: Float = 0) -> OfficeShape {
        let half = v3(w, h, d) / 2
        var solid = Solid()
        for axis in 0..<3 {
            for side: Float in [-1, 1] {
                func corner(_ u: Float, _ v: Float) -> SIMD3<Float> {
                    var p = v3(0, 0, 0)
                    p[axis] = side
                    p[(axis + 1) % 3] = u
                    p[(axis + 2) % 3] = v
                    return p * half
                }
                var out = v3(0, 0, 0)
                out[axis] = side
                solid.quad(corner(-1, -1), corner(1, -1), corner(1, 1), corner(-1, 1), out)
            }
        }
        add(solid, color, v3(x, y, z), v3(rx, ry, rz), v3(1, 1, 1))
        return self
    }

    /// A shape of `Characters/room.js`. The numbers come in the order the browser's builder takes them.
    func add(_ part: OfficePart) {
        let n = part.numbers, c = part.color
        switch (part.kind, n.count) {
        case ("box", 10):
            if min(n[0], n[1], n[2]) < 0.05 { crate(n[0], n[1], n[2], c, n[3], n[4], n[5], rx: n[7], ry: n[8], rz: n[9]) }
            else { box(n[0], n[1], n[2], c, n[3], n[4], n[5], n[6], rx: n[7], ry: n[8], rz: n[9]) }
        case ("cyl", 10): cylinder(n[0], n[1], n[2], c, n[3], n[4], n[5], rx: n[6], ry: n[7], rz: n[8], sides: Int(n[9]))
        case ("ball", 7): ball(n[0], c, n[1], n[2], n[3], scale: v3(n[4], n[5], n[6]))
        case ("egg", 10): ball(n[0], c, n[1], n[2], n[3], scale: v3(n[7], n[8], n[9]), rx: n[4], ry: n[5], rz: n[6], sides: 14, rows: 10)
        case ("pill", 8): pill(n[0], n[1], c, n[2], n[3], n[4], rx: n[5], rz: n[7])
        case ("cone", 8): cone(n[0], n[1], c, n[2], n[3], n[4], rx: n[5], ry: n[6], rz: n[7])
        case ("ring", 8): ring(n[0], n[1], c, n[2], n[3], n[4], rx: n[5], ry: n[6], rz: n[7])
        case ("dome", 5): ball(n[0], c, n[1], n[2], n[3], scale: v3(1, n[4], 1), cap: .pi / 2)
        case ("flag", 5):
            let corners: [SIMD3<Float>] = [v3(-n[0] / 2, 0, 0), v3(0, -n[1], 0), v3(n[0] / 2, 0, 0)]
            var solid = Solid()
            for side: Float in [1, -1] {
                let start = UInt32(solid.points.count)
                for p in corners { solid.add(p, v3(0, 0, side)) }
                solid.indices += [start, start + 1, start + 2]
            }
            add(solid, c, v3(n[2], n[3], n[4]), v3(0, 0, 0), v3(1, 1, 1))
        default: assertionFailure("unknown shape \(part.kind) with \(n.count) numbers")
        }
    }

    @discardableResult
    public func cylinder(_ top: Float, _ bottom: Float, _ h: Float, _ color: OfficeColor, _ x: Float, _ y: Float, _ z: Float,
                  rx: Float = 0, ry: Float = 0, rz: Float = 0, sides: Int = 24) -> OfficeShape {
        var solid = Solid()
        let slope = (bottom - top) / h
        for (radius, height) in [(top, h / 2), (bottom, -h / 2)] {
            for i in 0...sides {
                let a: Float = Float(i) / Float(sides) * 2 * Float.pi
                solid.add(v3(radius * sin(a), height, radius * cos(a)), simd_normalize(v3(sin(a), slope, cos(a))))
            }
        }
        solid.sheet(from: 0, rows: 2, columns: sides + 1)
        for (radius, height, up) in [(top, h / 2, Float(1)), (bottom, -h / 2, Float(-1))] where radius > 0 {
            let centre = UInt32(solid.points.count)
            solid.add(v3(0, height, 0), v3(0, up, 0))
            for i in 0...sides {
                let a: Float = Float(i) / Float(sides) * 2 * Float.pi
                solid.add(v3(radius * sin(a), height, radius * cos(a)), v3(0, up, 0))
            }
            for i in 0..<UInt32(sides) { solid.indices += [centre, centre + 1 + i, centre + 2 + i] }
        }
        add(solid, color, v3(x, y, z), v3(rx, ry, rz), v3(1, 1, 1))
        return self
    }

    @discardableResult
    public func cone(_ radius: Float, _ h: Float, _ color: OfficeColor, _ x: Float, _ y: Float, _ z: Float,
              rx: Float = 0, ry: Float = 0, rz: Float = 0) -> OfficeShape {
        cylinder(0, radius, h, color, x, y, z, rx: rx, ry: ry, rz: rz, sides: 20)
    }

    /// A ball, or the part of one down to the angle `cap` from its top.
    @discardableResult
    public func ball(_ radius: Float, _ color: OfficeColor, _ x: Float, _ y: Float, _ z: Float, scale: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
              rx: Float = 0, ry: Float = 0, rz: Float = 0, cap: Float = .pi, sides: Int = 24, rows: Int = 16) -> OfficeShape {
        var solid = Solid()
        for r in 0...rows {
            let down = Float(r) / Float(rows) * cap
            for c in 0...sides {
                let around: Float = Float(c) / Float(sides) * 2 * Float.pi
                let sd: Float = sin(down), n = v3(-cos(around) * sd, cos(down), sin(around) * sd)
                solid.add(n * radius, n)
            }
        }
        solid.sheet(from: 0, rows: rows + 1, columns: sides + 1)
        add(solid, color, v3(x, y, z), v3(rx, ry, rz), scale)
        return self
    }

    /// A rounded stick, `length` long between its two half balls.
    @discardableResult
    public func pill(_ radius: Float, _ length: Float, _ color: OfficeColor, _ x: Float, _ y: Float, _ z: Float,
              rx: Float = 0, rz: Float = 0, scale: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) -> OfficeShape {
        var solid = Solid()
        let rows = 7, sides = 18
        for half in 0..<2 {
            for r in 0..<rows {
                let down: Float = (Float(r) / Float(rows - 1) + Float(half)) * Float.pi / 2
                for c in 0...sides {
                    let around: Float = Float(c) / Float(sides) * 2 * Float.pi
                    let sd: Float = sin(down), n = v3(cos(around) * sd, cos(down), sin(around) * sd)
                    let end: Float = half == 0 ? length / 2 : -length / 2
                    solid.add(n * radius + v3(0, end, 0), n)
                }
            }
        }
        solid.sheet(from: 0, rows: rows * 2, columns: sides + 1)
        add(solid, color, v3(x, y, z), v3(rx, 0, rz), scale)
        return self
    }

    /// A ring standing up, or an arch when `arc` is half a turn.
    @discardableResult
    public func ring(_ radius: Float, _ thick: Float, _ color: OfficeColor, _ x: Float, _ y: Float, _ z: Float,
              rx: Float = 0, ry: Float = 0, rz: Float = 0, arc: Float = 2 * .pi, scale: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) -> OfficeShape {
        var solid = Solid()
        let across = 10, along = 32
        for i in 0...across {
            let v: Float = Float(i) / Float(across) * 2 * Float.pi
            for j in 0...along {
                let u: Float = Float(j) / Float(along) * arc
                let cu: Float = cos(u), su: Float = sin(u), cv: Float = cos(v), sv: Float = sin(v)
                let n = v3(cv * cu, cv * su, sv)
                let centre = v3(radius * cu, radius * su, 0)
                solid.add(centre + n * thick, n)
            }
        }
        solid.sheet(from: 0, rows: across + 1, columns: along + 1)
        add(solid, color, v3(x, y, z), v3(rx, ry, rz), scale)
        return self
    }

    /// A bent tube through `path`, which lies in the plane x = 0.
    @discardableResult
    public func tube(_ path: [SIMD3<Float>], _ radius: Float, _ color: OfficeColor) -> OfficeShape {
        var line: [SIMD3<Float>] = []
        for i in 0..<(path.count - 1) {
            let p0 = path[max(0, i - 1)], p1 = path[i], p2 = path[i + 1], p3 = path[min(path.count - 1, i + 2)]
            for step in 0..<7 {
                let t = Float(step) / 7
                let t2: Float = t * t, t3: Float = t2 * t
                // How much each of the four points around counts here (Catmull-Rom).
                let w0: Float = 2 * t2 - t - t3
                let w1: Float = 2 - 5 * t2 + 3 * t3
                let w2: Float = t + 4 * t2 - 3 * t3
                let w3: Float = t3 - t2
                var sum = p0 * w0
                sum += p1 * w1
                sum += p2 * w2
                sum += p3 * w3
                line.append(sum * 0.5)
            }
        }
        line.append(path[path.count - 1])
        var solid = Solid()
        let side = v3(1, 0, 0), around = 10
        for i in line.indices {
            let along = simd_normalize(line[min(line.count - 1, i + 1)] - line[max(0, i - 1)])
            let up = simd_normalize(simd_cross(along, side))
            for j in 0...around {
                let a: Float = Float(j) / Float(around) * 2 * Float.pi
                let ca: Float = cos(a), sa: Float = sin(a), n = side * ca + up * sa
                solid.add(line[i] + n * radius, n)
            }
        }
        solid.sheet(from: 0, rows: line.count, columns: around + 1)
        add(solid, color, v3(0, 0, 0), v3(0, 0, 0), v3(1, 1, 1))
        return self
    }

    public func geometry(_ material: SCNMaterial) -> SCNGeometry {
        let places = SCNGeometrySource(vertices: points.map { SCNVector3($0.x, $0.y, $0.z) })
        let facing = SCNGeometrySource(normals: normals.map { SCNVector3($0.x, $0.y, $0.z) })
        let paint = colors.withUnsafeBufferPointer { Data(buffer: $0) }
        let stride = MemoryLayout<SIMD4<Float>>.stride
        let painted = SCNGeometrySource(data: paint, semantic: .color, vectorCount: colors.count, usesFloatComponents: true,
                                        componentsPerVector: 4, bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0, dataStride: stride)
        let geometry = SCNGeometry(sources: [places, facing, painted], elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        geometry.materials = [material]
        return geometry
    }

    public func node(_ material: SCNMaterial) -> SCNNode {
        let node = SCNNode(geometry: geometry(material))
        node.castsShadow = true
        return node
    }
}

/// A lamp that lights what is around it.
public struct OfficeLamp: Sendable {
    public var at: SIMD3<Float>
    public var color: OfficeColor
    public var reach: Float
    public var power: Float

    public init(at: SIMD3<Float>, color: OfficeColor = OfficeColor(0xFFC98A), reach: Float = 6, power: Float = 0.9) {
        self.at = at
        self.color = color
        self.reach = reach
        self.power = power
    }
}

/// How the room is lit. The sky lights what faces up and the floor what faces down, and one sun casts the shadows.
public enum OfficeLight {
    /// `lamps` are worked out here and are no lights of the scene,
    /// because SceneKit would shine them on the characters too, and those would turn white.
    ///
    /// `room` adds the grain, relief and soft shade of a real room, for shapes that stand in one. `corner` is the x of its left
    /// wall and the z of its back wall, and `boards` how wide each board of a wooden floor is, nil when it is not one.
    ///
    /// `props` is for shapes that stand outdoors: grain, relief, wood and a darker foot over `ground`, the height they stand on.
    /// `room` goes before it.
    ///
    /// `sun` points from the shapes towards the light that glints on the relief of either. It is the windows when not given, which is
    /// where `OfficeStage` has the office's sun.
    public static func clay(night: Bool, lamps: [OfficeLamp] = [], room: Bool = false,
                            corner: SIMD2<Float>? = nil, boards: Float? = nil, props: Bool = false, ground: Float = 0,
                            sun: SIMD3<Float> = SIMD3<Float>(-0.35, 0.6, -0.72)) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.diffuse.contents = PlatformColor.white
        material.ambient.contents = PlatformColor.black
        let sky = (night ? OfficeColor(0xC3D0E6) : OfficeColor(0xFFFFFF)).rgb * ((night ? 1.75 : 2.05) / Float.pi)
        let floor = (night ? OfficeColor(0x5A4E4C) : OfficeColor(0xE2D6C6)).rgb * ((night ? 1.75 : 2.05) / Float.pi)
        let light = """
        float officeUp = (scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).y * 0.5 + 0.5;
        float3 officeSky = mix(float3(\(floor.x), \(floor.y), \(floor.z)), float3(\(sky.x), \(sky.y), \(sky.z)), officeUp);
        _output.color.rgb += _surface.diffuse.rgb * officeSky * _output.color.a;
        \(lamps.isEmpty ? "" : lit(by: lamps))
        """
        if room {
            var shine = ""
            if let corner, boards != nil { shine = sheen(night: night, corner: corner) }
            let glints = glint(night: night, sun: sun, room: true, corner: corner, boards: boards, ground: 0)
            material.shaderModifiers = [.surface: detail(corner: corner, boards: boards), .fragment: light + shine + glints]
        } else if props {
            let glints = glint(night: night, sun: sun, room: false, corner: nil, boards: nil, ground: ground)
            material.shaderModifiers = [.surface: weathered(ground: ground), .fragment: light + glints]
        } else {
            material.shaderModifiers = [.fragment: light]
        }
        return material
    }

    private static func lit(by lamps: [OfficeLamp]) -> String {
        func triple(_ v: SIMD3<Float>) -> String { "float3(\(v.x), \(v.y), \(v.z))" }
        let places = lamps.map { triple($0.at) }, colors = lamps.map { triple($0.color.rgb * $0.power) }, reaches = lamps.map { "\($0.reach)" }
        return """

        float3 officeAt = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 officeOut = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        float3 officeLamps[\(lamps.count)] = { \(places.joined(separator: ", ")) };
        float3 officeGlows[\(lamps.count)] = { \(colors.joined(separator: ", ")) };
        float officeReach[\(lamps.count)] = { \(reaches.joined(separator: ", ")) };
        for (int i = 0; i < \(lamps.count); i++) {
            float3 officeWay = officeLamps[i] - officeAt;
            float officeFar = length(officeWay), officeNear = saturate((officeReach[i] - officeFar) / (officeReach[i] - 0.4));
            _output.color.rgb += _surface.diffuse.rgb * officeGlows[i] * saturate(dot(officeOut, officeWay / officeFar)) * officeNear * officeNear * _output.color.a;
        }
        """
    }

    /// The noise behind every grain, as Metal declares it before a modifier's body.
    private static let noise = """
        float officeHash(float2 officeIn) {
            float3 officeMix = fract(float3(officeIn.x, officeIn.y, officeIn.x) * 0.1031);
            officeMix += dot(officeMix, float3(officeMix.y, officeMix.z, officeMix.x) + 33.33);
            return fract((officeMix.x + officeMix.y) * officeMix.z);
        }
        float officeNoise(float2 officeIn) {
            float2 officeCell = floor(officeIn);
            float2 officePart = fract(officeIn);
            float2 officeEase = officePart * officePart * (3.0 - 2.0 * officePart);
            float officeLow = mix(officeHash(officeCell), officeHash(officeCell + float2(1.0, 0.0)), officeEase.x);
            float officeHigh = mix(officeHash(officeCell + float2(0.0, 1.0)), officeHash(officeCell + float2(1.0, 1.0)), officeEase.x);
            return mix(officeLow, officeHigh, officeEase.y) * 2.0 - 1.0;
        }
        """

    /// How high a surface stands, in metres, at a point along it: 1 is wood, 2 fabric, 3 plaster, 4 stone, and anything else,
    /// leaves too, is almost smooth. The weave is as coarse as a toy's knit, because a real one is finer than a pixel here.
    private static let height = """
        float officeHeight(float2 officeOn, int officeKind) {
            float2 officeScale = officeKind == 1 ? float2(5.0, 70.0) : (officeKind == 4 ? float2(28.0, 28.0) : (officeKind == 3 ? float2(45.0, 45.0) : float2(40.0, 40.0)));
            float officeBump = officeNoise(officeOn * officeScale + 61.0);
            if (officeKind == 1) { return officeBump * 0.0006 + sin(officeOn.x * 180.0) * sin(officeOn.y * 420.0 + officeBump * 6.0) * 0.00008; }
            if (officeKind == 2) { return (sin(officeOn.x * 262.0 + officeBump * 0.8) + sin(officeOn.y * 262.0 + officeBump * 0.8)) * (0.8 + 0.3 * officeBump) * 0.0005; }
            if (officeKind == 3) { return officeBump * 0.00045; }
            if (officeKind == 4) { return (min(officeBump, 0.0) * 1.5 + officeBump * 0.3) * 0.0015; }
            return officeBump * 0.00012;
        }
        """

    /// Which kind of surface `height` means, told by its colour, into `<name>Kind`. It needs `<name>Board`, above a half on a
    /// floorboard, `<name>Wall`, true on a wall, and `<name>Low`, true on what lies low and flat, as a rug does.
    private static func kind(_ name: String) -> String {
        return """
        float3 \(name)Paint = _surface.diffuse.rgb;
        float \(name)High = max(max(\(name)Paint.r, \(name)Paint.g), \(name)Paint.b);
        float \(name)Full = (\(name)High - min(min(\(name)Paint.r, \(name)Paint.g), \(name)Paint.b)) / max(\(name)High, 0.001);
        float \(name)Warm = \(name)Paint.g / max(\(name)Paint.r, 0.001);
        float \(name)Cool = \(name)Paint.b / max(\(name)Paint.r, 0.001);
        bool \(name)Timber = \(name)Board > 0.5 || (\(name)Warm >= 0.43 && \(name)Warm <= 0.82 && \(name)Cool >= 0.13 && \(name)Cool <= 0.57 && \(name)Paint.r >= 0.05 && \(name)Paint.r <= 0.82);
        bool \(name)Leaf = \(name)Paint.g >= \(name)Paint.r * 1.1 && \(name)Paint.g >= \(name)Paint.b * 1.8 && \(name)Paint.g >= 0.05;
        bool \(name)Stone = \(name)Full <= 0.36 && \(name)High >= 0.12 && \(name)High <= 0.55;
        bool \(name)Pale = \(name)High > 0.55 && \(name)Full <= 0.38;
        bool \(name)Metal = \(name)High <= 0.2 && \(name)Full <= 0.6 && \(name)Paint.b >= \(name)Paint.r;
        bool \(name)Cloth = \(name)Pale ? (\(name)Low && \(name)Full > 0.1) : (\(name)Full > 0.38 && \(name)High > 0.035 && !\(name)Metal);
        int \(name)Kind = \(name)Timber ? 1 : (\(name)Wall ? 3 : (\(name)Leaf ? 0 : (\(name)Stone ? 4 : (\(name)Cloth ? 2 : (\(name)Pale ? 3 : 0)))));
        """
    }

    /// Bends the normal by the slope of `height`, so the sun and the sky light the bumps. It fades out between `near` and
    /// `far` metres from the camera and on faces seen from the side, where it would only flicker.
    private static func relief(near: Float, far: Float) -> String {
        return """
        float officeFade = (1.0 - smoothstep(\(near), \(far), length(_surface.position))) * smoothstep(0.12, 0.4, dot(_surface.normal, _surface.view));
        officeFirst -= officeN * dot(officeN, officeFirst);
        officeSecond -= officeN * dot(officeN, officeSecond);
        float officeHere = officeHeight(officeOn, officeKind);
        float officeSlopeFirst = (officeHeight(officeOn + float2(0.004, 0.0), officeKind) - officeHere) / 0.004;
        float officeSlopeSecond = (officeHeight(officeOn + float2(0.0, 0.004), officeKind) - officeHere) / 0.004;
        float3 officeBent = normalize(officeN - (officeFirst * officeSlopeFirst + officeSecond * officeSlopeSecond) * officeFade);
        _surface.normal = normalize((scn_frame.viewTransform * float4(officeBent, 0.0)).xyz);
        """
    }

    /// Where a floorboard is, for boards that run inside the corner.
    private static func board(_ at: String, _ out: String, _ corner: SIMD2<Float>) -> String {
        "smoothstep(0.008, 0.014, \(at).y) * (1.0 - smoothstep(0.024, 0.03, \(at).y)) * step(0.7, \(out).y) * step(0.0, min(\(at).x - (\(corner.x)), \(at).z - (\(corner.y))))"
    }

    /// The light of `sun` caught by the relief: a small bright glint on wood, a wider faint one on stone, and on fabric a
    /// soft fuzz where it turns away, as on felt. Plaster and leaves have none.
    private static func glint(night: Bool, sun: SIMD3<Float>, room: Bool, corner: SIMD2<Float>?, boards: Float?, ground: Float) -> String {
        let wood: Float = night ? 0.04 : 0.08, stone: Float = night ? 0.02 : 0.04, fuzz: Float = night ? 0.03 : 0.06
        var plank = "0.0", wall = "false"
        if let corner {
            if boards != nil { plank = board("officeGlintAt", "officeGlintUp", corner) }
            wall = "abs(officeGlintUp.y) < 0.5 && min(officeGlintAt.x - (\(corner.x)), officeGlintAt.z - (\(corner.y))) < 0.08"
        }
        let lying = room ? "officeGlintUp.y > 0.7 && officeGlintAt.y > 0.031 && officeGlintAt.y < 0.07"
            : "officeGlintUp.y > 0.7 && officeGlintAt.y - (\(ground)) < 0.09"
        return """

        float3 officeGlintAt = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 officeGlintUp = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        float officeGlintBoard = \(plank);
        bool officeGlintWall = \(wall);
        bool officeGlintLow = \(lying);
        \(kind("officeGlint"))
        float3 officeGlintSun = normalize((scn_frame.viewTransform * float4(float3(\(sun.x), \(sun.y), \(sun.z)), 0.0)).xyz);
        float officeGlintOn = saturate(dot(_surface.normal, normalize(officeGlintSun + _surface.view)));
        float officeGlintLit = saturate(dot(_surface.normal, officeGlintSun) * 4.0);
        float officeGlintWood = officeGlintKind == 1 ? pow(officeGlintOn, 30.0) * officeGlintLit * \(wood) : 0.0;
        float officeGlintRock = officeGlintKind == 4 ? pow(officeGlintOn, 12.0) * officeGlintLit * \(stone) : 0.0;
        float officeGlintFuzz = officeGlintKind == 2 ? pow(1.0 - saturate(dot(_surface.normal, _surface.view)), 3.0) * \(fuzz) : 0.0;
        _output.color.rgb *= 1.0 + officeGlintWood * (1.0 - officeGlintBoard * 0.5) + officeGlintRock + officeGlintFuzz;
        """
    }

    /// What makes the room's surfaces look like something. The colour only gets lighter or darker, so every hue stays, and
    /// the normal is bent, both before the light, so the sun, the sky and the lamps all see it.
    private static func detail(corner: SIMD2<Float>?, boards: Float?) -> String {
        // How far the nearer of the two walls is. Far away when there are none.
        let walls = corner.map { """
        float2 officeGap = officeP.xz - float2(\($0.x), \($0.y));
        float officeWallGap = min(officeGap.x, officeGap.y);
        """ } ?? "float officeWallGap = 100.0;"
        // The boards run along x, side by side from the back wall. Their top is 2 cm up; rugs lie higher.
        var wood = "float officeBoard = 0.0;"
        if let corner, let boards {
            wood = """
            float officeBoard = \(board("officeP", "officeN", corner));
            float officeSeed = officeHash(float2(floor(officeGap.y / \(boards)), 7.0));
            float2 officeAlong = float2(officeP.x * 2.4 + officeSeed * 37.0, officeP.z * 48.0);
            float officeStreak = officeNoise(officeAlong) * 0.65 + officeNoise(officeAlong * float2(2.1, 1.9) + 17.0) * 0.35;
            officeTone += officeBoard * (officeStreak * 0.1 + (officeSeed - 0.5) * 0.08);
            """
        }
        return """
        \(noise)
        \(height)
        #pragma body
        float3 officeP = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 officeN = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        float3 officeAbs = abs(officeN);
        bool officeTop = officeAbs.y >= max(officeAbs.x, officeAbs.z);
        float2 officeUV = officeTop ? officeP.xz : (officeAbs.x >= officeAbs.z ? officeP.zy : officeP.xy);
        float officeUpright = 1.0 - smoothstep(0.3, 0.7, officeAbs.y);
        float officeGrain = officeNoise(officeUV * 19.0) * 0.65 + officeNoise(officeUV * 47.0 + 11.0) * 0.35;
        float officeTone = 1.0 + officeGrain * 0.045 + officeNoise(officeUV * 1.7 + 5.0) * 0.035;
        \(walls)
        float officePlaster = officeUpright * max(1.0 - smoothstep(0.06, 0.12, officeWallGap), smoothstep(1.1, 1.3, officeP.y));
        officeTone += officePlaster * officeNoise(officeUV * 0.9 + 31.0) * 0.04;
        \(wood)
        officeTone = max(0.86, min(1.14, officeTone));
        float officeFoot = officeUpright * smoothstep(-0.02, 0.015, officeP.y) * (1.0 - smoothstep(0.02, 0.14, officeP.y));
        float officeLying = smoothstep(0.3, 0.7, officeN.y) * step(-0.01, officeP.y) * (1.0 - smoothstep(0.05, 0.08, officeP.y));
        float officeCrease = officeLying * (1.0 - smoothstep(0.0, 0.15, officeWallGap));
        bool officeWall = officeUpright > 0.5 && officeWallGap < 0.08;
        bool officeLow = officeN.y > 0.7 && officeP.y > 0.031 && officeP.y < 0.07;
        \(kind("office"))
        float2 officeOn = officeUV;
        float3 officeFirst = officeTop || officeAbs.z > officeAbs.x ? float3(1.0, 0.0, 0.0) : float3(0.0, 0.0, 1.0);
        float3 officeSecond = officeTop ? float3(0.0, 0.0, 1.0) : float3(0.0, 1.0, 0.0);
        \(relief(near: 28, far: 40))
        _surface.diffuse.rgb *= officeTone * (1.0 - 0.18 * officeFoot) * (1.0 - 0.16 * officeCrease);
        """
    }

    /// The same for what stands outdoors. Wood is told by its brown, and its grain runs front to back on a low deck, from side
    /// to side higher up, and level on a standing face. The ridges of its relief run the same way.
    private static func weathered(ground: Float) -> String {
        return """
        \(noise)
        \(height)
        #pragma body
        float3 officeP = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 officeN = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        float3 officeAbs = abs(officeN);
        bool officeTop = officeAbs.y >= max(officeAbs.x, officeAbs.z);
        float2 officeUV = officeTop ? officeP.xz : (officeAbs.x >= officeAbs.z ? officeP.zy : officeP.xy);
        float officeOver = officeP.y - (\(ground));
        float officeUpright = 1.0 - smoothstep(0.3, 0.7, officeAbs.y);
        float officeGrain = officeNoise(officeUV * 19.0) * 0.65 + officeNoise(officeUV * 47.0 + 11.0) * 0.35;
        float officeTone = 1.0 + officeGrain * 0.045 + officeNoise(officeUV * 1.7 + 5.0) * 0.035;
        float officeRed = max(_surface.diffuse.r, 0.001);
        float officeGreen = _surface.diffuse.g / officeRed;
        float officeBlue = _surface.diffuse.b / officeRed;
        float officeWood = step(0.43, officeGreen) * step(officeGreen, 0.575) * step(0.19, officeBlue) * step(officeBlue, 0.285) * step(officeRed, 0.65);
        bool officeDeep = officeUpright > 0.5 ? officeAbs.x >= officeAbs.z : officeOver < 0.1;
        float officeAlong = officeDeep ? officeP.z : officeP.x;
        float officeAcross = officeUpright > 0.5 ? officeP.y : (officeDeep ? officeP.x : officeP.z);
        float2 officeRun = float2(officeAlong * 2.4, officeAcross * 48.0);
        float officeStreak = officeNoise(officeRun) * 0.65 + officeNoise(officeRun * float2(2.1, 1.9) + 17.0) * 0.35;
        officeTone += officeWood * officeStreak * 0.07;
        officeTone = max(0.9, min(1.1, officeTone));
        float officeFoot = (1.0 - smoothstep(0.3, 0.7, officeN.y)) * (1.0 - smoothstep(0.01, 0.12, officeOver));
        float officeBoard = 0.0;
        bool officeWall = false;
        bool officeLow = officeN.y > 0.7 && officeOver < 0.09;
        \(kind("office"))
        bool officeTurned = officeKind == 1 && officeTop && officeDeep;
        float2 officeOn = officeTurned ? officeUV.yx : officeUV;
        float3 officeFirst = officeTurned || (!officeTop && officeAbs.x >= officeAbs.z) ? float3(0.0, 0.0, 1.0) : float3(1.0, 0.0, 0.0);
        float3 officeSecond = officeTurned ? float3(1.0, 0.0, 0.0) : (officeTop ? float3(0.0, 0.0, 1.0) : float3(0.0, 1.0, 0.0));
        \(relief(near: 12, far: 16))
        _surface.diffuse.rgb *= officeTone * (1.0 - 0.18 * officeFoot);
        """
    }

    /// The soft shine of varnished boards. It is the light from the windows in the back wall, which the floor mirrors
    /// towards the viewer.
    private static func sheen(night: Bool, corner: SIMD2<Float>) -> String {
        let strength: Float = night ? 0.03 : 0.06
        return """

        float3 officeShineAt = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 officeShineOut = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        float3 officeEye = normalize((scn_frame.inverseViewTransform * float4(_surface.view, 0.0)).xyz);
        float3 officeHalf = normalize(officeEye + normalize(float3(-0.35, 0.6, -0.72)));
        float officeGloss = smoothstep(0.008, 0.014, officeShineAt.y) * (1.0 - smoothstep(0.024, 0.03, officeShineAt.y)) * step(0.7, officeShineOut.y) * step(0.0, min(officeShineAt.x - (\(corner.x)), officeShineAt.z - (\(corner.y))));
        _output.color.rgb *= 1.0 + \(strength) * officeGloss * pow(saturate(dot(officeShineOut, officeHalf)), 24.0);
        """
    }

    /// A colour that is not lit.
    public static func flat(_ color: OfficeColor) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = color.platformColor
        material.isDoubleSided = true
        return material
    }
}
