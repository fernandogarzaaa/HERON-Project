import SceneKit
import simd
import HeronAvatar
import HeronCore

/// The room: a dolls' house with two walls, open towards the viewer. Everything in it is made here from simple shapes.
@MainActor
final class OfficeRoom {
    struct Desk {
        var spot: OfficeSpot
        var screen: SIMD2<Float>
        var item: SIMD3<Float>
    }

    static let left: Float = -7, right: Float = 7, back: Float = -4.6, height: Float = 2.9
    static let deskColumns: [Float] = [-5.7, -3.75, -1.8, 0.15]
    private static let row: Float = 2.3, firstDesk: Float = -2.5, table = v2(4.75, -1.55)

    let node = SCNNode()
    let night: Bool
    /// Where the floor ends towards the viewer.
    let front: Float
    private(set) var desks: [Desk] = []
    private(set) var seats: [OfficeSpot] = []
    private(set) var rests: [OfficeSpot] = []
    private(set) var waits: [OfficeSpot] = []
    /// Where two free agents chat, turned to each other: `coffee`, `pond` and `lounge`. A room can lack some of them.
    private(set) var chats: [String: [OfficeSpot]] = [:]
    private(set) var blocks: [OfficeBlock] = []
    let paths: OfficePaths

    private let mat: SCNNode
    private let board = SCNNode()
    private var ripples: [SCNNode] = [], steam: [SCNNode] = [], hands: [SCNNode] = []
    private var shown: OfficeNow.Board??

    init(rows: Int, night: Bool) {
        self.night = night
        mat = Self.disc(inner: 1.42, outer: 1.62, .gold)
        let line = Self.firstDesk + Float(rows) * Self.row - 0.35
        front = line + 3.55
        var b = Builder(night: night, rows: rows, line: line, front: front)
        b.build()
        desks = b.desks
        seats = b.seats
        rests = b.rests
        waits = b.waits
        chats = b.chats
        blocks = b.blocks
        paths = OfficePaths(low: v2(Self.left, Self.back), high: v2(Self.right, front), blocks: b.blocks)
        node.addChildNode(b.shape.node(OfficeLight.clay(night: night, lamps: night ? Builder.lamps.map { v3($0.x, 2.5, $0.y) } : [])))

        mat.simdPosition = v3(4.55, 0.045, line + 1.85)
        mat.opacity = 0
        node.addChildNode(mat)
        addWindowsAndBoard()
        addWater(line)
        addClock(line)
        if night { addLamps() }
    }

    /// A flat ring on the floor.
    static func disc(inner: CGFloat, outer: CGFloat, _ color: OfficeColor) -> SCNNode {
        let shape = NSBezierPath()
        shape.appendArc(withCenter: .zero, radius: outer, startAngle: 0, endAngle: 360)
        if inner > 0 { shape.append(NSBezierPath(ovalIn: CGRect(x: -inner, y: -inner, width: inner * 2, height: inner * 2)).reversed) }
        shape.flatness = 0.004
        let geometry = SCNShape(path: shape, extrusionDepth: 0)
        geometry.materials = [OfficeLight.flat(color)]
        let node = SCNNode(geometry: geometry)
        node.simdOrientation = simd_quatf(angle: -.pi / 2, axis: v3(1, 0, 0))
        node.castsShadow = false
        return node
    }

    private func addWindowsAndBoard() {
        let sky = SCNPlane(width: 9.4, height: 1.9)
        let view = OfficeLight.flat(.white)
        view.diffuse.contents = OfficePictures.sky(night: night)
        sky.materials = [view]
        let skyNode = SCNNode(geometry: sky)
        skyNode.simdPosition = v3(-0.9, 1.75, Self.back - 0.19)
        skyNode.castsShadow = false
        node.addChildNode(skyNode)

        let paper = SCNPlane(width: 2.88, height: 1.5)
        let sheet = OfficeLight.flat(.white)
        sheet.diffuse.mipFilter = .linear
        sheet.diffuse.maxAnisotropy = 8
        if night { sheet.multiply.contents = OfficeColor(0xC9D2DC).platformColor }
        paper.materials = [sheet]
        board.geometry = paper
        board.simdPosition = v3(Self.table.x, 1.75, Self.back + 0.1)
        board.castsShadow = false
        node.addChildNode(board)
    }

    private func addWater(_ line: Float) {
        let px: Float = -0.6, pz = line + 1.95
        let water = OfficeShape()
        water.cylinder(1, 1, 0.01, OfficeColor(night ? 0x2F6A86 : 0x6FBBD3), 0, 0, 0, sides: 48)
        let pond = water.node(OfficeLight.clay(night: night))
        pond.simdPosition = v3(px, 0.07, pz)
        pond.simdScale = v3(1.12, 1, 0.77)
        node.addChildNode(pond)
        for _ in 0..<3 {
            let ripple = Self.disc(inner: 0.94, outer: 1, OfficeColor(0xFFFFFF))
            ripple.simdPosition = v3(px - 0.2, 0.082, pz - 0.1)
            ripple.opacity = 0
            node.addChildNode(ripple)
            ripples.append(ripple)
        }
        for _ in 0..<3 {
            let puff = SCNSphere(radius: 0.035)
            puff.segmentCount = 10
            puff.materials = [OfficeLight.flat(OfficeColor(0xFFFFFF))]
            let cloud = SCNNode(geometry: puff)
            cloud.simdPosition = v3(1.8, 1.05, Self.back + 0.58)
            cloud.opacity = 0
            cloud.castsShadow = false
            node.addChildNode(cloud)
            steam.append(cloud)
        }
    }

    private func addClock(_ line: Float) {
        let sizes: [(CGFloat, CGFloat)] = [(0.13, 0.022), (0.2, 0.014)]
        for (length, width) in sizes {
            let box = SCNBox(width: 0.008, height: length, length: width, chamferRadius: 0)
            box.materials = [OfficeLight.flat(.ink)]
            let hand = SCNNode(geometry: box)
            hand.simdPosition = v3(0, Float(length) / 2, 0)
            hand.castsShadow = false
            let pin = SCNNode()
            pin.simdPosition = v3(Self.left + 0.085, 2.15, line - 0.55)
            pin.addChildNode(hand)
            node.addChildNode(pin)
            hands.append(pin)
        }
    }

    private func addLamps() {
        for lamp in Builder.lamps {
            let bulb = SCNSphere(radius: 0.12)
            bulb.materials = [OfficeLight.flat(OfficeColor(0xFFE3B5))]
            let glow = SCNNode(geometry: bulb)
            glow.simdPosition = v3(lamp.x, 2.7, lamp.y)
            glow.castsShadow = false
            node.addChildNode(glow)
        }
    }

    /// The team's own task list goes on the board.
    func show(_ next: OfficeNow.Board?) {
        if let shown, shown == next { return }
        shown = .some(next)
        board.geometry?.firstMaterial?.diffuse.contents = OfficePictures.board(next)
    }

    func step(time t: Float, waiting: Bool, still: Bool, date: Date) {
        mat.opacity = waiting ? CGFloat(still ? 0.8 : 0.62 + sin(t * 3) * 0.25) : 0
        if !still {
            for (i, ripple) in ripples.enumerated() {
                let k = (t / 4.5 + Float(i) / 3).truncatingRemainder(dividingBy: 1)
                ripple.simdScale = v3(0.08 + k * 0.72, 0.05 + k * 0.48, 1)
                ripple.opacity = CGFloat(0.5 * (1 - k))
            }
            for (i, puff) in steam.enumerated() {
                let k = (t / 2.6 + Float(i) / 3).truncatingRemainder(dividingBy: 1)
                puff.simdPosition = v3(1.8 + sin(k * 5 + Float(i)) * 0.025, 1.03 + k * 0.34, Self.back + 0.58)
                puff.simdScale = SIMD3(repeating: 0.6 + k)
                puff.opacity = CGFloat(0.42 * sin(k * .pi))
            }
        }
        let time = Calendar.current.dateComponents([.hour, .minute], from: date)
        let minutes = Float(time.minute ?? 0) / 60, hours = (Float((time.hour ?? 0) % 12) + minutes) / 12
        hands[0].simdOrientation = simd_quatf(angle: -hours * 2 * .pi, axis: v3(1, 0, 0))
        hands[1].simdOrientation = simd_quatf(angle: -minutes * 2 * .pi, axis: v3(1, 0, 0))
    }

    // MARK: Furniture

    @MainActor private struct Builder {
        static let lamps: [SIMD2<Float>] = [v2(-4.7, firstDesk), v2(-0.8, firstDesk), table]
        let night: Bool, rows: Int, line: Float, front: Float
        let shape = OfficeShape()
        var desks: [Desk] = [], seats: [OfficeSpot] = [], rests: [OfficeSpot] = [], waits: [OfficeSpot] = [], blocks: [OfficeBlock] = []
        var chats: [String: [OfficeSpot]] = [:]

        private var wood: OfficeColor { OfficeColor(night ? 0xA98564 : 0xE7CFAC) }
        private var darkWood: OfficeColor { OfficeColor(night ? 0x86684D : 0xCDAE86) }
        private var metal: OfficeColor { OfficeColor(night ? 0x2B333D : 0x4A5563) }
        private var soft: OfficeColor { OfficeColor(night ? 0x4C6F8C : 0x6E9CC0) }
        private var trim: OfficeColor { OfficeColor(night ? 0x64717F : 0xFFFFFF) }
        private var silver: OfficeColor { OfficeColor(0xC9D1D8) }
        private static let leaves = [OfficeColor(0x5E9A56), OfficeColor(0x79B268), OfficeColor(0x4C8450)]

        init(night: Bool, rows: Int, line: Float, front: Float) {
            self.night = night
            self.rows = rows
            self.line = line
            self.front = front
        }

        private mutating func solid(_ x: Float, _ z: Float, _ w: Float, _ d: Float) {
            blocks.append(OfficeBlock(low: v2(x - w / 2, z - d / 2), high: v2(x + w / 2, z + d / 2)))
        }

        mutating func build() {
            walls()
            deskRows()
            teamTable()
            coffee()
            lounge()
            shelves()
            pond()
            places()
            plant(right - 0.55, back + 0.6, 1.25, .lagoon)
            plant(left + 0.55, back + 0.6, 1.1, .clay)
            plant(right - 0.6, line + 0.3, 1.0, .white)
            plant(left + 0.6, front - 0.55, 0.95, .slate)
            plant(1.95, line - 0.15, 0.8, .clay)
            for lamp in Self.lamps {
                shape.cylinder(0.012, 0.012, 0.7, metal, lamp.x, 3.25, lamp.y)
                shape.ball(0.34, .clay, lamp.x, 2.72, lamp.y, scale: v3(1, 0.75, 1), cap: .pi / 2)
            }
            shape.cylinder(0.33, 0.33, 0.05, metal, left + 0.04, 2.15, line - 0.55, rz: .pi / 2)
            shape.cylinder(0.28, 0.28, 0.06, .white, left + 0.045, 2.15, line - 0.55, rz: .pi / 2)
        }

        private func walls() {
            let width = right - left, depth = front - back, middle = (back + front) / 2, h = height
            let wallColor = OfficeColor(night ? 0x465261 : 0xF3EEE5), sideColor = OfficeColor(night ? 0x3B4653 : 0xE8E1D4)
            let floor = OfficeColor(night ? 0x7C6552 : 0xDDBE95), plank = OfficeColor(night ? 0x735C4A : 0xD3B287)
            shape.box(width + 0.5, 0.34, depth + 0.5, OfficeColor(night ? 0x4B3B30 : 0xB99468), 0, -0.19, middle, 0.12)
            let boards = 20, w = depth / Float(boards)
            for i in 0..<boards {
                shape.box(width, 0.04, w - 0.018, i % 2 == 1 ? floor : plank, 0, 0, back + w * (Float(i) + 0.5), 0.005)
            }
            func wall(_ x: Float, _ y: Float, _ w: Float, _ h: Float) { shape.box(w, h, 0.2, wallColor, x, y, back - 0.1, 0.03) }
            // the back wall, with two wide windows cut out of it
            var at = left - 0.2
            let windows: [(Float, Float)] = [(-2.7, 5.0), (2.05, 1.6)]
            for (c, w) in windows {
                let start = c - w / 2
                wall((at + start) / 2, h / 2, start - at, h)
                at = c + w / 2
                wall(c, 0.5, w, 1.0)
                wall(c, h - 0.2, w, 0.4)
                shape.box(w + 0.16, 0.07, 0.34, trim, c, 1.02, back + 0.02, 0.02)
                shape.box(w, 0.06, 0.1, trim, c, h - 0.42, back - 0.06, 0.02)
                let panes = Int((w / 1.35).rounded())
                for i in 0...panes {
                    let x = start + w * Float(i) / Float(panes)
                    shape.box(0.06, h - 1.4, 0.1, trim, x, (h + 0.6) / 2, back - 0.06, 0.02)
                }
            }
            let end = right + 0.2
            wall((at + end) / 2, h / 2, end - at, h)
            shape.box(0.2, h, depth + 0.2, sideColor, left - 0.1, h / 2, middle - 0.1, 0.03)
            shape.box(width, 0.13, 0.05, trim, 0, 0.08, back + 0.02, 0.01)
            shape.box(0.05, 0.13, depth, trim, left + 0.02, 0.08, middle, 0.01)
        }

        /// The agent sits behind its desk, facing us.
        private mutating func deskRows() {
            for i in 0..<(rows * deskColumns.count) {
                let x = deskColumns[i % deskColumns.count], z = firstDesk + Float(i / deskColumns.count) * row
                shape.box(1.4, 0.06, 0.72, wood, x, 0.68, z, 0.028)
                shape.box(1.24, 0.28, 0.03, darkWood, x, 0.52, z + 0.31, 0.012)
                for side: Float in [-0.63, 0.63] { shape.box(0.05, 0.66, 0.6, metal, x + side, 0.33, z, 0.02) }
                let cz = z - 0.8
                shape.cylinder(0.24, 0.24, 0.07, soft, x, 0.32, cz)
                shape.cylinder(0.03, 0.03, 0.26, metal, x, 0.16, cz)
                shape.cylinder(0.2, 0.22, 0.04, metal, x, 0.03, cz)
                shape.box(0.44, 0.4, 0.07, soft, x, 0.62, cz - 0.27, 0.034, rx: -0.1)
                shape.box(0.05, 0.3, 0.04, metal, x, 0.42, cz - 0.27, 0.015)
                shape.box(0.46, 0.022, 0.3, silver, x, 0.722, z - 0.08, 0.01)
                shape.box(0.46, 0.3, 0.02, silver, x, 0.86, z + 0.115, 0.009, rx: 0.25)
                solid(x, z, 1.4, 0.72)
                solid(x, cz, 0.42, 0.42)
                desks.append(Desk(spot: .seat(x, cz, yaw: 0, from: v2(x + 0.62, cz - 0.1)), screen: v2(x, z),
                                  item: v3(x + 0.47, 0.71, z + 0.08)))
            }
        }

        private mutating func teamTable() {
            let x = table.x, z = table.y
            shape.cylinder(1.02, 1.02, 0.07, wood, x, 0.7, z, sides: 48)
            shape.cylinder(0.13, 0.13, 0.66, metal, x, 0.35, z)
            shape.cylinder(0.5, 0.55, 0.04, metal, x, 0.04, z)
            shape.cylinder(1.95, 1.95, 0.02, OfficeColor(night ? 0x3F5266 : 0xC9DCE8), x, 0.026, z, sides: 56)
            shape.cylinder(1.8, 1.8, 0.022, OfficeColor(night ? 0x485E74 : 0xD8E7F0), x, 0.030, z, sides: 56)
            solid(x, z, 1.75, 1.75)
            let around: [Float] = [3.12, 4.17, 2.07, 5.21, 1.03, 6.26]
            for a in around {
                let sx = x + sin(a) * 1.36, sz = z + cos(a) * 1.36
                shape.cylinder(0.23, 0.23, 0.08, soft, sx, 0.31, sz)
                shape.cylinder(0.03, 0.03, 0.28, metal, sx, 0.15, sz)
                shape.cylinder(0.17, 0.19, 0.03, metal, sx, 0.04, sz)
                seats.append(.seat(sx, sz, yaw: a + .pi, from: v2(x + sin(a) * 1.85, z + cos(a) * 1.85)))
            }
            shape.box(3.0, 1.62, 0.06, metal, x, 1.75, back + 0.06, 0.025)
        }

        private mutating func coffee() {
            let z = back
            shape.box(1.5, 0.85, 0.55, darkWood, 2.05, 0.43, z + 0.36, 0.03)
            shape.box(1.6, 0.06, 0.62, trim, 2.05, 0.88, z + 0.37, 0.02)
            shape.box(0.42, 0.46, 0.36, metal, 1.8, 1.14, z + 0.36, 0.05)
            shape.box(0.26, 0.05, 0.12, silver, 1.8, 1.04, z + 0.56, 0.02)
            shape.cylinder(0.05, 0.042, 0.1, .white, 1.8, 0.96, z + 0.58)
            shape.cylinder(0.05, 0.042, 0.1, .rose, 2.32, 0.96, z + 0.36)
            shape.cylinder(0.05, 0.042, 0.1, .lagoon, 2.48, 0.96, z + 0.42)
            solid(2.05, z + 0.36, 1.6, 0.6)
        }

        private mutating func lounge() {
            let z = line + 1.8, side = soft.shaded(-0.04)
            shape.cylinder(1.7, 1.7, 0.02, OfficeColor(night ? 0x6B4A4F : 0xEFD6CF), -4.35, 0.026, z, sides: 56)
            shape.cylinder(1.47, 1.47, 0.022, OfficeColor(night ? 0x795459 : 0xF5E3DD), -4.35, 0.030, z, sides: 56)
            shape.box(0.86, 0.3, 2.7, soft, -6.2, 0.24, z, 0.1)
            shape.box(0.26, 0.62, 2.7, side, -6.6, 0.5, z, 0.11)
            for end: Float in [-1.38, 1.38] { shape.box(0.86, 0.5, 0.24, side, -6.2, 0.33, z + end, 0.1) }
            shape.box(0.14, 0.36, 0.36, .cream, -6.34, 0.56, z + 1.0, 0.065, rz: 0.25)
            shape.box(0.14, 0.36, 0.36, .rose, -6.34, 0.56, z - 1.05, 0.065, rz: 0.25)
            solid(-6.3, z, 1.0, 3.0)
            shape.cylinder(0.52, 0.52, 0.05, wood, -4.35, 0.33, z, sides: 40)
            shape.cylinder(0.05, 0.05, 0.3, metal, -4.35, 0.17, z)
            shape.cylinder(0.26, 0.28, 0.03, metal, -4.35, 0.045, z)
            shape.box(0.24, 0.03, 0.17, .lagoon, -4.45, 0.37, z + 0.1, 0.01, ry: 0.4)
            shape.cylinder(0.045, 0.04, 0.09, .white, -4.15, 0.4, z - 0.12)
            solid(-4.35, z, 0.85, 0.85)
        }

        private mutating func shelves() {
            let books: [OfficeColor] = [.lagoon, .cream, .clay, .slate, .rose, .reed], z = line - 0.55
            shape.box(0.34, 1.7, 1.5, darkWood, left + 0.2, 0.86, z, 0.02)
            for r in 0..<3 {
                for i in 0..<8 {
                    let tall = 0.26 + Float((i * 7 + r * 3) % 4) * 0.03
                    shape.box(0.2, tall, 0.1, books[(i * 5 + r * 2) % 6], left + 0.31, 0.2 + Float(r) * 0.53 + tall / 2,
                              line - 1.13 + Float(i) * 0.155, 0.012)
                }
            }
            solid(left + 0.2, z, 0.45, 1.55)
        }

        /// A heron's office has a pond.
        private mutating func pond() {
            let px: Float = -0.6, pz = line + 1.95
            let stones = [OfficeColor(0xA9A79F), OfficeColor(0xBDBAB0), OfficeColor(0x96958F)]
            for i in 0..<17 {
                let a = Float(i) / 17 * 2 * .pi
                shape.ball(0.2, stones[i % 3], px + cos(a) * 1.18, 0.06, pz + sin(a) * 0.82, scale: v3(1, 0.62, 0.8), ry: a, sides: 12, rows: 9)
            }
            for i in 0..<9 {
                let a = 3.5 + Float(i) * 0.17, bend = Float(i % 3 - 1), tall = Float(i % 3)
                let x = px + cos(a), z = pz + sin(a) * 0.68
                shape.cylinder(0.014, 0.018, 0.7 + tall * 0.17, Self.leaves[i % 3], x, 0.4, z, rz: bend * 0.1)
                if i % 2 == 1 { shape.pill(0.032, 0.1, OfficeColor(0x7A5238), x - bend * 0.045, 0.86 + tall * 0.06, z) }
            }
            let pads: [SIMD3<Float>] = [v3(0.45, 0.2, 0.17), v3(0.1, 0.42, 0.12), v3(-0.35, 0.25, 0.14)]
            for pad in pads { shape.cylinder(pad.z, pad.z, 0.015, Self.leaves[1], px + pad.x, 0.087, pz + pad.y) }
            shape.ball(0.045, OfficeColor(0xF0B9C6), px + 0.45, 0.12, pz + 0.2, scale: v3(1, 0.8, 1))
            solid(px, pz, 2.5, 1.8)
        }

        private mutating func plant(_ x: Float, _ z: Float, _ h: Float, _ pot: OfficeColor) {
            shape.cylinder(0.2 * h, 0.15 * h, 0.32 * h, pot, x, 0.18 * h, z)
            for i in 0..<9 {
                let a = Float(i) * 2.4, r = 0.13 * h + Float(i % 3) * 0.055 * h
                shape.ball(0.17 * h, Self.leaves[i % 3], x + cos(a) * r, (0.55 + Float(i) * 0.065) * h, z + sin(a) * r,
                           scale: v3(0.42, 1.35, 0.42), rx: sin(a) * 0.7, rz: -cos(a) * 0.7, sides: 12, rows: 9)
            }
            solid(x, z, 0.4 * h, 0.4 * h)
        }

        /// The mat where an agent that needs the owner stands, and where the free ones go.
        private mutating func places() {
            let mx: Float = 4.55, mz = line + 1.85, lz = line + 1.8, px: Float = -0.6, pz = line + 1.95, quarter = Float.pi / 2
            shape.cylinder(1.7, 1.7, 0.02, OfficeColor(night ? 0x4A4F57 : 0xE6E2DA), mx, 0.026, mz, sides: 56)
            let around: [SIMD2<Float>] = [v2(0, 0.1), v2(-0.85, -0.2), v2(0.85, -0.2), v2(-0.42, -0.95), v2(0.42, -0.95), v2(0, -1.35)]
            waits = around.map { .stand(mx + $0.x, mz + $0.y, yaw: 0.42) }
            for a: Float in [-0.8, 0, 0.8] { rests.append(.seat(-6.05, lz + a, yaw: quarter, from: v2(-5.25, lz + a))) }
            rests.append(.stand(2.05, back + 1.2, yaw: 0.4, pose: .sip))
            rests.append(.stand(px + 1.65, pz - 0.25, yaw: 0.35 - quarter))
            rests.append(.stand(-3.0, back + 0.55, yaw: 2.7))
            rests.append(.stand(-3.35, lz + 0.75, yaw: -1.9, pose: .sip))
            rests.append(.stand(px - 0.15, pz - 1.25, yaw: 0.2))
            rests.append(.stand(left + 0.95, line - 0.5, yaw: 0.6 - quarter))
            rests.append(.stand(-3.1, lz - 0.75, yaw: -1.3))
            func pair(_ x: Float, _ z: Float) -> [OfficeSpot] { [.stand(x - 0.52, z, yaw: quarter), .stand(x + 0.52, z, yaw: -quarter)] }
            chats = ["coffee": pair(2.1, back + 1.3), "pond": pair(px + 0.1, pz - 1.35), "lounge": pair(-3.1, lz + 0.1)]
        }
    }
}

/// The two flat pictures in the room, drawn when they are needed.
enum OfficePictures {
    private static func draw(_ width: Int, _ height: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Measured from the top left, like a page.
        c.translateBy(x: 0, y: CGFloat(height))
        c.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        body(c)
        NSGraphicsContext.restoreGraphicsState()
        return c.makeImage()
    }

    static func sky(night: Bool) -> CGImage? {
        draw(1024, 256) { c in
            c.scaleBy(x: 2, y: 2)
            let top = OfficeColor(night ? 0x0F1B34 : 0x8FC7EA).platformColor, low = OfficeColor(night ? 0x3B4C78 : 0xDDF0F7).platformColor
            NSGradient(starting: top, ending: low)?.draw(in: CGRect(x: 0, y: 0, width: 512, height: 128), angle: 90)
            if night {
                for i in 0..<70 {
                    NSColor.white.withAlphaComponent(0.3 + CGFloat(i * 37 % 60) / 100).setFill()
                    CGRect(x: i * 149 % 512, y: i * 61 % 84, width: 2, height: 2).insetBy(dx: 0.2, dy: 0.2).fill()
                }
                OfficeColor(0xF4EFD8).platformColor.setFill()
                NSBezierPath(ovalIn: CGRect(x: 108, y: 22, width: 24, height: 24)).fill()
            } else {
                NSColor.white.withAlphaComponent(0.85).setFill()
                let clouds: [(CGFloat, CGFloat, CGFloat)] = [(80, 46, 1), (250, 32, 0.8), (410, 52, 1.1)]
                let puffs: [(CGFloat, CGFloat, CGFloat)] = [(-20, 4, 11), (0, 0, 16), (20, 4, 12)]
                for (x, y, size) in clouds {
                    for (dx, dy, r) in puffs {
                        let radius = r * size
                        NSBezierPath(ovalIn: CGRect(x: x + dx * size - radius, y: y + dy * size - radius, width: radius * 2, height: radius * 2)).fill()
                    }
                }
            }
            let hills = NSBezierPath()
            hills.move(to: CGPoint(x: 0, y: 128))
            for x in stride(from: CGFloat(0), through: 512, by: 8) { hills.line(to: CGPoint(x: x, y: 98 - sin(x / 38) * 9 - sin(x / 17) * 4)) }
            hills.line(to: CGPoint(x: 512, y: 128))
            hills.close()
            OfficeColor(night ? 0x24344C : 0xA8CDBB).platformColor.setFill()
            hills.fill()
        }
    }

    static func board(_ board: OfficeNow.Board?) -> CGImage? {
        let ink = OfficeColor(0x26323D).platformColor, quiet = OfficeColor(0x6A7885).platformColor, green = OfficeColor(0x3FA277).platformColor
        func text(_ s: String, _ size: CGFloat, _ color: NSColor, bold: Bool = false, in box: CGRect, _ align: NSTextAlignment = .left) {
            let style = NSMutableParagraphStyle()
            style.alignment = align
            style.lineBreakMode = .byTruncatingTail
            let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
                .draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        return draw(1024, 536) { _ in
            OfficeColor(0xFBFAF6).platformColor.setFill()
            CGRect(x: 0, y: 0, width: 1024, height: 536).fill()
            guard let board, !board.tasks.isEmpty else {
                text(board == nil ? "No team at work" : "Planning…", 52, ink, bold: true, in: CGRect(x: 60, y: 205, width: 904, height: 66), .center)
                text(board?.title ?? "Start one from the Agents page", 34, quiet, in: CGRect(x: 60, y: 284, width: 904, height: 46), .center)
                return
            }
            let done = board.tasks.filter { $0.state == "done" }, live = board.tasks.filter { $0.state != "done" && $0.state != "dropped" }
            text(board.title.isEmpty ? "Team" : board.title, 44, ink, bold: true, in: CGRect(x: 48, y: 34, width: 740, height: 56))
            text("\(done.count) of \(board.tasks.count)", 38, quiet, in: CGRect(x: 796, y: 38, width: 180, height: 50), .right)
            let rows = (done.suffix(max(1, 6 - live.count)) + live).prefix(6)
            for (i, task) in rows.enumerated() {
                let y = 142 + CGFloat(i) * 66, ok = task.state == "done"
                let box = NSBezierPath(roundedRect: CGRect(x: 50, y: y - 18, width: 36, height: 36), xRadius: 8, yRadius: 8)
                if ok {
                    green.setFill()
                    box.fill()
                    let tick = NSBezierPath()
                    tick.move(to: CGPoint(x: 58, y: y))
                    tick.line(to: CGPoint(x: 66, y: y + 8))
                    tick.line(to: CGPoint(x: 79, y: y - 8))
                    tick.lineWidth = 5
                    NSColor.white.setStroke()
                    tick.stroke()
                } else {
                    box.lineWidth = 5
                    OfficeColor(0x93A1AD).platformColor.setStroke()
                    box.stroke()
                }
                text(task.title, 36, ok ? OfficeColor(0x8996A1).platformColor : ink, in: CGRect(x: 110, y: y - 23, width: 620, height: 48))
                text(task.state == "review" ? "in review" : task.owner, 30, quiet, in: CGRect(x: 744, y: y - 19, width: 232, height: 40), .right)
            }
        }
    }
}
