import Foundation
import SceneKit
import simd

/// Wood, metal, paint and glass things. Sizes are those of `Characters/room.js`, and colours are taken from the piece's own
/// shapes, in the order `room.js` draws them, so every room style and the owner's colours still work.
extension OfficeModels {
    /// nil for a kind that keeps its plain shapes.
    static func hard(_ piece: OfficeBuilt.Piece, night: Bool) -> SCNNode? {
        let parts = piece.parts
        switch piece.kind {
        case "desk" where parts.count == 11: return desk(parts)
        case "table" where parts.count >= 5: return teamTable(parts, night: night)
        case "coffee" where parts.count == 7: return coffeeBar(parts)
        case "shelf" where parts.count > 1: return bookshelf(parts)
        case "lowtable" where parts.count == 5: return roundTable(parts, height: 0.355, items: 3)
        case "hightable" where parts.count == 5: return roundTable(parts, height: 0.885, items: 3)
        case "bench" where parts.count == 5: return bench(parts)
        case "lamp" where parts.count == 3: return floorLamp(parts)
        case "clock" where parts.count == 2: return clock(parts)
        case "picture" where parts.count == 1: return pictureFrame(parts)
        case "desk", "table", "coffee", "shelf", "lowtable", "hightable", "bench", "lamp", "clock", "picture",
             "cooler", "fireplace", "arcade", "pingpong", "telescope", "fishtank", "piano", "records", "globe", "easel",
             "statue", "wallshelf", "surfboard":
            return finished(parts)
        default: return nil
        }
    }

    private static let ink = OfficeColor.ink.rgb
    private static let silver = OfficeColor(0xC9D1D8).rgb

    private static func turned(_ angle: Float, _ x: Float, _ y: Float, _ z: Float) -> simd_quatf {
        simd_quatf(angle: angle, axis: v3(x, y, z))
    }

    // MARK: Desk, laptop and chair

    private static func desk(_ parts: [OfficePart]) -> SCNNode {
        let top = parts[0].color.rgb, panel = parts[1].color.rgb, frame = parts[2].color.rgb, seat = parts[4].color.rgb
        let shade = panel / simd_max(top, v3(0.001, 0.001, 0.001))
        var kit = OfficeKit()
        kit.draw(wood(top)) { m in
            // The top is 71 cm up, where the laptop and the owner's own thing stand.
            m.box(v3(1.4, 0.045, 0.72), v3(0, 0.6875, 0), bevel: 0.012, soft: 2)
            m.box(v3(1.22, 0.27, 0.018), v3(0, 0.525, 0.31), tint: shade, bevel: 0.004)
        }
        kit.draw(metal(frame)) { m in
            // A frame at each end: two legs, a foot and the rail that carries the top, and one rail from end to end.
            for x: Float in [-0.63, 0.63] {
                for z: Float in [-0.27, 0.27] { m.box(v3(0.045, 0.64, 0.045), v3(x, 0.335, z), bevel: 0.008) }
                m.box(v3(0.05, 0.028, 0.62), v3(x, 0.022, 0), bevel: 0.008)
                m.box(v3(0.045, 0.03, 0.6), v3(x, 0.65, 0), bevel: 0.006)
                for z: Float in [-0.29, 0.29] { m.rod(0.017, 0.02, 0.012, v3(x, 0.006, z)) }
            }
            m.box(v3(1.22, 0.035, 0.03), v3(0, 0.645, 0.27), bevel: 0.006)
            // The chair: a column on five spokes with casters, a plate under the seat and the stem of the back.
            m.rod(0.024, 0.028, 0.23, v3(0, 0.17, -0.8))
            m.rod(0.045, 0.05, 0.05, v3(0, 0.07, -0.8))
            m.rod(0.11, 0.09, 0.022, v3(0, 0.277, -0.8))
            for i in 0..<5 {
                let a: Float = Float(i) / 5 * 2 * Float.pi, way = v3(sin(a), 0, cos(a))
                m.box(v3(0.032, 0.022, 0.2), v3(0, 0.056, -0.8) + way * 0.1, bevel: 0.007, turn: turned(a, 0, 1, 0))
                m.rod(0.024, 0.024, 0.03, v3(0, 0.024, -0.8) + way * 0.19, tint: v3(0.35, 0.35, 0.35),
                      turn: turned(a, 0, 1, 0) * turned(Float.pi / 2, 0, 0, 1), sides: 10)
                m.box(v3(0.016, 0.03, 0.016), v3(0, 0.043, -0.8) + way * 0.19, soft: 0)
            }
            m.box(v3(0.05, 0.022, 0.25), v3(0, 0.292, -0.955), bevel: 0.007)
            m.box(v3(0.05, 0.25, 0.022), v3(0, 0.41, -1.085), bevel: 0.007, turn: turned(-0.06, 1, 0, 0))
        }
        kit.draw(fabric(seat)) { m in
            // The cushion's top is 35.5 cm up, where its owner sits. A piped seam runs round it and round the back.
            m.lathe([(0, 0.285, 0, -1), (0.2, 0.285, 0, -1), (0.235, 0.297, 0.8, -0.6), (0.244, 0.32, 1, 0), (0.232, 0.344, 0.6, 0.8),
                     (0.19, 0.355, 0.1, 1), (0, 0.352, 0, 1)], sides: 24, at: v3(0, 0, -0.8))
            m.ring(0.236, 0.006, v3(0, 0.341, -0.8), tint: v3(0.72, 0.72, 0.72), turn: turned(Float.pi / 2, 1, 0, 0))
            let tilt = turned(-0.1, 1, 0, 0), back = v3(0, 0.62, -1.07)
            m.box(v3(0.44, 0.4, 0.07), back, bevel: 0.034, soft: 2, turn: tilt)
            for y: Float in [-0.178, 0.178] { m.box(v3(0.37, 0.006, 0.006), back + tilt.act(v3(0, y, 0.035)), tint: v3(0.72, 0.72, 0.72), soft: 0, turn: tilt) }
        }
        let lid = turned(0.25, 1, 0, 0), screen = v3(0, 0.86, 0.115)
        // The screen and the keys are dark tints of the same aluminium, so the whole laptop is drawn at once.
        kit.draw(alloy(parts[9].color.rgb)) { m in
            m.box(v3(0.46, 0.016, 0.3), v3(0, 0.719, -0.08), bevel: 0.006)
            m.rod(0.008, 0.008, 0.38, v3(0, 0.723, 0.074), turn: turned(Float.pi / 2, 0, 0, 1))
            m.box(v3(0.46, 0.3, 0.018), screen, bevel: 0.007, turn: lid)
            // The trackpad, on the sitter's side.
            m.box(v3(0.13, 0.002, 0.075), v3(0, 0.7275, -0.175), tint: v3(0.7, 0.7, 0.7), soft: 0)
            m.box(v3(0.43, 0.27, 0.002), screen + lid.act(v3(0, 0, -0.0095)), tint: v3(0.03, 0.035, 0.045), soft: 0, turn: lid)
            for row in 0..<4 {
                for column in 0..<11 {
                    let x: Float = (Float(column) - 5) * 0.036, z: Float = -0.095 + Float(row) * 0.037
                    m.box(v3(0.029, 0.003, 0.029), v3(x, 0.728, z), tint: v3(0.09, 0.1, 0.11), soft: 0)
                }
            }
        }
        return kit.node()
    }

    // MARK: Team table

    private static func teamTable(_ parts: [OfficePart], night: Bool) -> SCNNode {
        let top = parts[0].color.rgb, frame = parts[1].color.rgb
        var kit = OfficeKit()
        kit.draw(wood(top)) { m in
            m.rod(1.02, 1.02, 0.045, v3(0, 0.7125, 0), bevel: 0.016, sides: 48)
            m.rod(0.86, 0.86, 0.04, v3(0, 0.672, 0), tint: v3(0.7, 0.7, 0.7), sides: 40)
        }
        kit.draw(metal(frame)) { m in
            m.rod(0.085, 0.12, 0.62, v3(0, 0.36, 0))
            m.rod(0.2, 0.14, 0.035, v3(0, 0.655, 0))
            m.rod(0.22, 0.5, 0.05, v3(0, 0.065, 0), bevel: 0.01)
            m.rod(0.54, 0.55, 0.018, v3(0, 0.032, 0))
        }
        // Six stools: each cushion is followed by its pole and its foot.
        var at = 5
        while at + 2 < parts.count, parts[at].numbers.count == 10 {
            let n = parts[at].numbers, x = n[3], z = n[5], cushion = parts[at].color.rgb
            kit.draw(fabric(cushion)) { m in
                m.lathe([(0, 0.28, 0, -1), (0.19, 0.28, 0, -1), (0.228, 0.292, 0.8, -0.6), (0.236, 0.316, 1, 0), (0.222, 0.34, 0.6, 0.8),
                         (0.17, 0.35, 0.1, 1), (0, 0.348, 0, 1)], sides: 20, at: v3(x, 0, z))
                m.ring(0.229, 0.006, v3(x, 0.336, z), tint: v3(0.72, 0.72, 0.72), turn: turned(Float.pi / 2, 1, 0, 0))
            }
            kit.draw(metal(frame)) { m in
                m.rod(0.028, 0.032, 0.25, v3(x, 0.155, z))
                m.rod(0.1, 0.085, 0.02, v3(x, 0.274, z))
                m.rod(0.12, 0.19, 0.028, v3(x, 0.039, z))
                m.ring(0.11, 0.009, v3(x, 0.13, z), turn: turned(Float.pi / 2, 1, 0, 0))
            }
            at += 3
        }
        let root = kit.node()
        // The rug it stands on is cloth: its border first, then its middle. `soft` makes the 3.4 m rug of the lounge, so it
        // is stretched to the 3.9 m this table's rug has.
        if let rug = soft("rug", size: v3(3.4, 0.039, 3.4), colors: [parts[3].color.rgb, parts[4].color.rgb], night: night) {
            let wider = SCNNode()
            wider.simdScale = v3(3.9 / 3.4, 1, 3.9 / 3.4)
            wider.addChildNode(rug)
            lieFlat(wider)
            root.addChildNode(wider)
        } else {
            var flat = OfficeKit()
            flat.draw(fabric(parts[3].color.rgb)) { m in m.rod(1.95, 1.95, 0.02, v3(0, 0.026, 0), bevel: 0.006, sides: 56) }
            flat.draw(fabric(parts[4].color.rgb)) { m in m.rod(1.8, 1.8, 0.022, v3(0, 0.028, 0), bevel: 0.006, sides: 56) }
            let cloth = flat.node()
            lieFlat(cloth)
            root.addChildNode(cloth)
        }
        return root
    }

    // MARK: Coffee bar

    private static func coffeeBar(_ parts: [OfficePart]) -> SCNNode {
        let body = parts[0].color.rgb, counter = parts[1].color.rgb, machine = parts[2].color.rgb
        var kit = OfficeKit()
        kit.draw(wood(body)) { m in
            m.box(v3(1.5, 0.78, 0.52), v3(0, 0.47, -0.012), bevel: 0.012)
            for x: Float in [-0.368, 0.368] { m.box(v3(0.715, 0.7, 0.022), v3(x, 0.47, 0.258), bevel: 0.007) }
        }
        kit.draw(coat) { m in
            m.box(v3(1.42, 0.08, 0.46), v3(0, 0.04, -0.03), tint: body * 0.35, bevel: 0.006)
            m.box(v3(1.6, 0.05, 0.62), v3(0, 0.885, 0.01), tint: counter, bevel: 0.012)
        }
        kit.draw(metal(machine)) { m in
            m.box(v3(0.42, 0.05, 0.36), v3(-0.25, 0.935, 0), bevel: 0.014, soft: 2)
            m.box(v3(0.42, 0.34, 0.17), v3(-0.25, 1.13, -0.095), bevel: 0.035, soft: 2)
            m.box(v3(0.42, 0.13, 0.37), v3(-0.25, 1.305, 0.005), bevel: 0.035, soft: 2)
        }
        kit.draw(alloy(parts[3].color.rgb)) { m in
            // The group head over the cup, the drip tray under it, two knobs and the door handles.
            m.rod(0.045, 0.045, 0.035, v3(-0.25, 1.222, 0.12))
            m.rod(0.016, 0.022, 0.07, v3(-0.25, 1.11, 0.21))
            m.box(v3(0.05, 0.035, 0.1), v3(-0.25, 1.155, 0.17), bevel: 0.008)
            m.box(v3(0.26, 0.012, 0.15), v3(-0.25, 0.966, 0.105), bevel: 0.004)
            for x: Float in [-0.37, -0.13] { m.rod(0.024, 0.024, 0.02, v3(x, 1.31, 0.2), turn: turned(Float.pi / 2, 1, 0, 0)) }
            for x: Float in [-0.06, 0.06] { m.box(v3(0.016, 0.16, 0.018), v3(x, 0.56, 0.282), bevel: 0.005) }
        }
        kit.draw(glaze) { m in
            // The cup under the spout stands on the drip tray, and the steam rises from it.
            cup(&m, v3(-0.25, 0.972, 0.18), parts[4].color.rgb, height: 0.075)
            cup(&m, v3(0.27, 0.91, 0), parts[5].color.rgb, height: 0.1)
            cup(&m, v3(0.43, 0.91, 0.06), parts[6].color.rgb, height: 0.1)
        }
        return kit.node()
    }

    /// A cup with a handle and a dark drink in it, its foot at `at`.
    private static func cup(_ m: inout OfficeMesh, _ at: SIMD3<Float>, _ color: SIMD3<Float>, height h: Float) {
        m.lathe([(0, 0, 0, -1), (0.038, 0, 0, -1), (0.043, 0.008, 0.9, -0.4), (0.05, h - 0.004, 1, 0), (0.047, h, 0, 1),
                 (0.043, h - 0.004, -1, 0), (0.04, h * 0.7, -1, 0)], sides: 18, at: at, tint: color)
        m.rod(0.041, 0.041, 0.006, at + v3(0, h * 0.74, 0), tint: OfficeColor(0x4A2C1D).rgb, bevel: 0.001, sides: 18)
        m.ring(h * 0.24, 0.007, at + v3(0.052, h * 0.52, 0), tint: color)
    }

    // MARK: Bookshelf

    private static func bookshelf(_ parts: [OfficePart]) -> SCNNode {
        let frame = parts[0].color.rgb
        var kit = OfficeKit()
        kit.draw(wood(frame)) { m in
            for x: Float in [-0.73, 0.73] { m.box(v3(0.04, 1.7, 0.34), v3(x, 0.86, 0), bevel: 0.008) }
            m.box(v3(1.5, 0.04, 0.35), v3(0, 1.69, 0), bevel: 0.01)
            // The books stand on these: 20, 73 and 126 cm up.
            for y: Float in [0.18, 0.71, 1.24] { m.box(v3(1.43, 0.04, 0.32), v3(0, y, 0), bevel: 0.006) }
            m.box(v3(1.43, 0.1, 0.02), v3(0, 0.11, 0.13), bevel: 0.004)
            m.box(v3(1.45, 1.66, 0.016), v3(0, 0.85, -0.158), tint: v3(0.62, 0.62, 0.62), bevel: 0.003)
        }
        kit.draw(coat) { m in
            var nudge = PlaceScenery.Dice(7)
            for part in parts.dropFirst() where part.numbers.count == 10 {
                let n = part.numbers, w = n[0], h = n[1], x = n[3], y = n[4], color = part.color.rgb
                let z: Float = 0.035 + nudge.next(-0.012, 0.012)
                m.box(v3(w * 0.94, h, 0.2), v3(x, y, z), tint: color, bevel: 0.008)
                // The pages show from above, and two bands cross the spine.
                m.box(v3(w * 0.72, 0.004, 0.17), v3(x, y + h / 2, z - 0.008), tint: OfficeColor(0xE9DFC8).rgb, soft: 0)
                for up: Float in [-0.3, 0.3] {
                    let bandWide: Float = w * 0.8
                    let bandY: Float = y + h * up
                    let bandZ: Float = z + 0.101
                    let darker: SIMD3<Float> = color * Float(0.5)
                    let bandTint: SIMD3<Float> = darker + v3(0.3, 0.26, 0.18)
                    m.box(v3(bandWide, 0.012, 0.002), v3(x, bandY, bandZ), tint: bandTint, soft: 0)
                }
            }
        }
        return kit.node()
    }

    // MARK: Small tables and the bench

    /// A round top on a column, with the things that stand on it: the shapes from `items` on.
    private static func roundTable(_ parts: [OfficePart], height: Float, items: Int) -> SCNNode {
        // Without a top, a column and a foot there is no table to build: the plain shapes are drawn as they are.
        guard parts.count >= 3 else { return finished(parts) }
        let top = parts[0].numbers, column = parts[1].numbers, foot = parts[2].numbers
        guard !top.isEmpty, column.count >= 5, foot.count >= 5 else { return finished(parts) }
        var kit = OfficeKit()
        kit.draw(wood(parts[0].color.rgb)) { m in m.rod(top[0], top[0], 0.04, v3(0, height - 0.02, 0), bevel: 0.014, sides: 40) }
        kit.draw(metal(parts[1].color.rgb)) { m in
            m.rod(column[0] * 0.8, column[0], column[2], v3(0, column[4], 0))
            m.rod(column[0] * 2.4, column[0] * 1.4, 0.025, v3(0, height - 0.05, 0))
            m.rod(foot[0] * 0.5, foot[1], 0.035, v3(0, foot[4], 0), bevel: 0.01)
        }
        for part in parts.dropFirst(items) {
            let n = part.numbers, color = part.color.rgb
            if part.kind == "box", n.count == 10 {
                // A closed book: a cover around its pages.
                let turn = OfficeShape.rotation(n[7], n[8], n[9]), at = v3(n[3], n[4], n[5])
                kit.draw(coat) { m in
                    m.box(v3(n[0], n[1], n[2]), at, tint: color, bevel: 0.006, turn: turn)
                    m.box(v3(n[0] * 0.96, n[1] * 0.6, n[2] * 0.96), at + turn.act(v3(0.008, 0, 0.008)), tint: OfficeColor(0xE9DFC8).rgb, soft: 0, turn: turn)
                }
            } else if part.kind == "cyl", n.count == 10 {
                kit.draw(glaze) { m in cup(&m, v3(n[3], n[4] - n[2] / 2, n[5]), color, height: n[2]) }
            }
        }
        return kit.node()
    }

    private static func bench(_ parts: [OfficePart]) -> SCNNode {
        var kit = OfficeKit()
        kit.draw(wood(parts[0].color.rgb)) { m in
            for z: Float in [-0.14, 0, 0.14] { m.box(v3(1.6, 0.045, 0.125), v3(0, 0.3425, z), bevel: 0.014) }
        }
        kit.draw(metal(parts[3].color.rgb)) { m in
            for x: Float in [-0.62, 0.62] {
                for z: Float in [-0.15, 0.15] { m.box(v3(0.045, 0.31, 0.045), v3(x, 0.155, z), bevel: 0.009) }
                m.box(v3(0.045, 0.03, 0.38), v3(x, 0.305, 0), bevel: 0.006)
                m.box(v3(0.035, 0.03, 0.3), v3(x, 0.08, 0), bevel: 0.006)
            }
            m.box(v3(1.2, 0.03, 0.03), v3(0, 0.08, 0), bevel: 0.006)
        }
        return kit.node()
    }

    // MARK: Lamp, clock and frame

    private static func floorLamp(_ parts: [OfficePart]) -> SCNNode {
        var kit = OfficeKit()
        kit.draw(metal(parts[0].color.rgb)) { m in
            m.rod(0.11, 0.19, 0.035, v3(0, 0.0275, 0), bevel: 0.01)
            m.rod(0.035, 0.05, 0.025, v3(0, 0.055, 0))
            m.rod(0.014, 0.017, 1.47, v3(0, 0.79, 0))
            m.rod(0.022, 0.022, 0.03, v3(0, 1.42, 0))
            m.rod(0.01, 0.01, 0.22, v3(0, 1.66, 0))
            m.ball(0.022, v3(0, 1.78, 0))
            m.box(v3(0.3, 0.008, 0.008), v3(0, 1.74, 0), soft: 0)
        }
        kit.draw(fabric(parts[2].color.rgb)) { m in
            // An open shade with an inside, so the bulb shows from below.
            m.lathe([(0.25, 1.45, 0.94, 0.32), (0.15, 1.75, 0.94, 0.32), (0.141, 1.75, 0, 1), (0.141, 1.746, -0.94, -0.32),
                     (0.241, 1.45, -0.94, -0.32), (0.25, 1.45, 0, -1)], sides: 24, at: v3(0, 0, 0))
            for (r, y): (Float, Float) in [(0.249, 1.453), (0.151, 1.747)] {
                m.ring(r, 0.006, v3(0, y, 0), tint: v3(0.7, 0.7, 0.7), turn: turned(Float.pi / 2, 1, 0, 0))
            }
        }
        return kit.node()
    }

    /// The face of the clock lies 7.5 cm off the wall; its hands move just in front of it.
    private static func clock(_ parts: [OfficePart]) -> SCNNode {
        let rim = parts[0].color.rgb, dial = parts[1].color.rgb, upright = turned(Float.pi / 2, 1, 0, 0)
        var kit = OfficeKit()
        kit.draw(metal(rim)) { m in
            m.rod(0.315, 0.32, 0.04, v3(0, 0, 0.035), turn: upright, sides: 40)
            m.ring(0.302, 0.028, v3(0, 0, 0.06), tint: v3(1.15, 1.15, 1.15))
        }
        kit.draw(coat) { m in
            m.rod(0.28, 0.28, 0.02, v3(0, 0, 0.065), tint: dial, bevel: 0.002, turn: upright, sides: 40)
            for i in 0..<12 {
                let a: Float = Float(i) / 12 * 2 * Float.pi, long: Float = i % 3 == 0 ? 0.045 : 0.025
                let far: Float = 0.255 - long / 2
                m.box(v3(i % 3 == 0 ? 0.012 : 0.007, long, 0.002), v3(sin(a) * far, cos(a) * far, 0.076), tint: ink, soft: 0, turn: turned(-a, 0, 0, 1))
            }
        }
        kit.draw(alloy(silver)) { m in m.rod(0.016, 0.018, 0.018, v3(0, 0, 0.084), turn: upright) }
        return kit.node()
    }

    /// A moulded frame round the picture, which is drawn by the piece itself.
    private static func pictureFrame(_ parts: [OfficePart]) -> SCNNode {
        var kit = OfficeKit()
        kit.draw(wood(parts[0].color.rgb)) { m in
            m.box(v3(1.0, 0.75, 0.03), v3(0, 0, 0.022), tint: v3(0.6, 0.6, 0.6), bevel: 0.004)
            for y: Float in [-0.355, 0.355] { m.box(v3(1.02, 0.06, 0.07), v3(0, y, 0.04), bevel: 0.016, soft: 2) }
            for x: Float in [-0.48, 0.48] { m.box(v3(0.06, 0.65, 0.07), v3(x, 0, 0.04), bevel: 0.016, soft: 2) }
        }
        return kit.node()
    }

    // MARK: Everything else that is hard

    /// The plain shapes as they are, with rounded edges and a real surface for what each colour means.
    private static func finished(_ parts: [OfficePart]) -> SCNNode {
        var kit = OfficeKit()
        for part in parts {
            let color = part.color.rgb, n = part.numbers
            var surface = coat, tint = color
            if isMetal(color) {
                (surface, tint) = (metal(color), OfficeMesh.white)
            } else if close(color, silver) {
                (surface, tint) = (alloy(color), OfficeMesh.white)
            } else if isWood(color) {
                (surface, tint) = (wood(color), OfficeMesh.white)
            }
            kit.draw(surface) { m in
                switch (part.kind, n.count) {
                case ("box", 10):
                    let thin = min(n[0], n[1], n[2]) < 0.05
                    let thinnest: Float = min(n[0], n[1], n[2])
                    let narrow: Bool = thin || n[6] < 0.04
                    var softness: Int = narrow ? 1 : 2
                    if thinnest < 0.012 { softness = 0 }
                    let size: SIMD3<Float> = v3(n[0], n[1], n[2])
                    let place: SIMD3<Float> = v3(n[3], n[4], n[5])
                    let bevel: Float = max(Float(0.005), n[6])
                    let turned: simd_quatf = OfficeShape.rotation(n[7], n[8], n[9])
                    m.box(size, place, tint: tint, bevel: bevel, soft: softness, turn: turned)
                case ("cyl", 10):
                    m.rod(n[0], n[1], n[2], v3(n[3], n[4], n[5]), tint: tint, turn: OfficeShape.rotation(n[6], n[7], n[8]))
                case ("ball", 7):
                    m.ball(n[0], v3(n[1], n[2], n[3]), tint: tint, scale: v3(n[4], n[5], n[6]))
                case ("egg", 10):
                    m.ball(n[0], v3(n[1], n[2], n[3]), tint: tint, scale: v3(n[7], n[8], n[9]), turn: OfficeShape.rotation(n[4], n[5], n[6]))
                case ("pill", 8):
                    m.pill(n[0], n[1], v3(n[2], n[3], n[4]), tint: tint, turn: OfficeShape.rotation(n[5], 0, n[7]))
                case ("cone", 8):
                    m.rod(0, n[0], n[1], v3(n[2], n[3], n[4]), tint: tint, bevel: 0.002, turn: OfficeShape.rotation(n[5], n[6], n[7]))
                case ("ring", 8):
                    m.ring(n[0], n[1], v3(n[2], n[3], n[4]), tint: tint, turn: OfficeShape.rotation(n[5], n[6], n[7]))
                case ("dome", 5):
                    m.ball(n[0], v3(n[1], n[2], n[3]), tint: tint, scale: v3(1, n[4], 1), cap: Float.pi / 2)
                case ("flag", 5):
                    m.flag(n[0], n[1], v3(n[2], n[3], n[4]), tint: color)
                default: break
                }
            }
        }
        return kit.node()
    }

    private static func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool { simd_distance(a, b) < 0.004 }

    /// The two colours `room.js` gives metal, by day and at night.
    private static func isMetal(_ color: SIMD3<Float>) -> Bool {
        close(color, OfficeColor(0x4A5563).rgb) || close(color, OfficeColor(0x2B333D).rgb)
    }

    /// The same browns that `OfficeLight` takes for wood.
    private static func isWood(_ color: SIMD3<Float>) -> Bool {
        let red: Float = max(color.x, 0.001), warm: Float = color.y / red, cool: Float = color.z / red
        return warm >= 0.43 && warm <= 0.82 && cool >= 0.13 && cool <= 0.57 && color.x >= 0.05 && color.x <= 0.82
    }
}
