import SceneKit
import simd
import HeronAvatar
import HeronCore

/// The room as its owner arranged it: a dolls' house with two walls, open towards the viewer. `OfficePlanner` says what stands
/// where, and here it is drawn.
@MainActor
final class OfficeRoom {
    struct Desk {
        var spot: OfficeSpot
        /// Where the light of the screen is, and which way the desk faces.
        var screen: SIMD3<Float>
        var turn: Float
        var item: SIMD3<Float>
    }

    static let desksInARow = 4

    let node = SCNNode()
    let night: Bool
    let bounds: OfficeBuilt.Bounds
    let standing: [OfficeBuilt.Standing]
    let desks: [Desk]
    let seats: [OfficeSpot]
    let rests: [OfficeSpot]
    let waits: [OfficeSpot]
    /// Two facing spots for a chat: "coffee", "pond" and "lounge". A place whose furniture is gone is missing.
    let chats: [String: [OfficeSpot]]
    let paths: OfficePaths

    private let mat: SCNNode
    private let board = SCNNode()
    private var furniture: [String: OfficeFurniture] = [:]
    private let shell: OfficeFurniture
    private var shown: OfficeNow.Board??

    init(_ built: OfficeBuilt, night: Bool) {
        self.night = night
        bounds = built.bounds
        standing = built.standing
        desks = built.desks.map { d in
            Desk(spot: OfficeSpot(d), screen: v3(d.lid[0], d.lid[1], d.lid[2]), turn: d.turn, item: v3(d.item[0], d.item[1], d.item[2]))
        }
        seats = built.seats.map { OfficeSpot($0) }
        rests = built.idle.map { OfficeSpot($0) }
        waits = built.waits.map { OfficeSpot($0) }
        chats = built.chats.mapValues { pair in pair.map { OfficeSpot($0) } }
        paths = OfficePaths(built.grid)

        mat = OfficeRoom.disc(inner: 1.42, outer: 1.62, .gold)
        let clay = OfficeLight.clay(night: night, lamps: night ? OfficeFurniture.lamps(built) : [], room: true,
                                    corner: SIMD2<Float>(built.bounds.x0, built.bounds.z0), boards: OfficeFurniture.boards(built))
        shell = OfficeFurniture(built.shell, clay: clay, night: night)
        node.addChildNode(shell.node)
        for piece in built.pieces {
            let made = OfficeFurniture(piece, clay: clay, night: night)
            node.addChildNode(made.node)
            furniture[piece.id] = made
        }
        mat.simdPosition = v3(built.mat.x, 0.045, built.mat.z)
        mat.opacity = 0
        node.addChildNode(mat)
        addWindow(built)
        addBoard(built.board)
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

    private func addWindow(_ built: OfficeBuilt) {
        let view = OfficeLight.flat(.white)
        view.diffuse.contents = OfficeSketch.image(built.view, width: 512, height: 128, scale: 2)
        addSheet(built.sky, view, to: SCNNode())
    }

    private func addBoard(_ place: OfficeBuilt.Sheet) {
        let sheet = OfficeLight.flat(.white)
        sheet.diffuse.mipFilter = .linear
        sheet.diffuse.maxAnisotropy = 8
        if night { sheet.multiply.contents = OfficeColor(0xC9D2DC).platformColor }
        addSheet(place, sheet, to: board)
    }

    private func addSheet(_ place: OfficeBuilt.Sheet, _ material: SCNMaterial, to sheet: SCNNode) {
        let plane = SCNPlane(width: CGFloat(place.w), height: CGFloat(place.h))
        plane.materials = [material]
        sheet.geometry = plane
        sheet.simdPosition = v3(place.x, place.y, place.z)
        sheet.castsShadow = false
        node.addChildNode(sheet)
    }

    /// The team's own task list goes on the board.
    func show(_ next: OfficeNow.Board?) {
        if let shown, shown == next { return }
        shown = .some(next)
        board.geometry?.firstMaterial?.diffuse.contents = OfficePictures.board(next)
    }

    /// Shows a piece where it is being dragged to. nil puts it back.
    func hold(_ id: String, at place: SIMD3<Float>?, wall: String?) {
        guard let piece = furniture[id]?.node, let home = standing.first(where: { $0.id == id }) else { return }
        let wall = place == nil ? home.wall : wall
        piece.simdPosition = place ?? v3(Float(home.x), Float(home.y ?? 0), Float(home.z))
        if let wall { piece.simdOrientation = simd_quatf(angle: wall == "left" ? .pi / 2 : 0, axis: v3(0, 1, 0)) }
    }

    func step(time t: Float, waiting: Bool, still: Bool, date: Date) {
        mat.opacity = waiting ? CGFloat(still ? 0.8 : 0.62 + sin(t * 3) * 0.25) : 0
        shell.step(time: t, still: still, date: date)
        for piece in furniture.values { piece.step(time: t, still: still, date: date) }
    }
}

/// The team's board, drawn when it changes.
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
