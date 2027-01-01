#if os(iOS)
import HeronAvatar
import SceneKit

/// A page the owner keeps, folded into a paper boat.
struct LakeBoat: Equatable, Identifiable {
    var id: Int
    /// Everything on it is ticked off, so its sail is green.
    var isDone: Bool
    /// What a tap on it is told as.
    var name: String { "page-\(id)" }

    /// The page behind such a name.
    static func page(_ name: String) -> Int? { name.hasPrefix("page-") ? Int(name.dropFirst(5)) : nil }
}

/// The paper boats. They are made once, before the lake shows, and only moved and shown after that.
@MainActor
final class LakeBoats {
    /// Left and right in front of Heron. Anywhere else someone would stand before them.
    private static let slots: [(at: SIMD2<Float>, turn: Float)] = [(SIMD2(-0.98, -0.55), 0.35), (SIMD2(1.0, -0.6), -0.5)]
    static var most: Int { slots.count }

    private struct Hull {
        /// `flat` is drawn on the painted lake, `folded` in a 3D place.
        let node: SCNNode, flat: SCNNode, folded: SCNNode
        let sails: [SCNMaterial], papers: [SCNMaterial]
        var boat: LakeBoat?
        var shown: Float = 0
    }
    private var hulls: [Hull] = []
    private var last: (boats: [LakeBoat], night: Bool)?

    init(in scene: SCNScene) {
        for slot in Self.slots {
            let paper = OfficeLight.clay(night: false), sail = OfficeLight.clay(night: false)
            let flat = Self.fold(paper: paper, sail: sail)
            let white = OfficeModels.paper(), coloured = OfficeModels.paper()
            let folded = OfficeModels.paperBoat(paper: white, sail: coloured)
            (flat.name, folded.name) = ("boat.flat", "boat.folded")
            folded.isHidden = true
            let node = SCNNode()
            node.addChildNode(flat)
            node.addChildNode(folded)
            node.simdPosition = SIMD3(slot.at.x, -1, slot.at.y)
            node.isHidden = true
            scene.rootNode.addChildNode(node)
            hulls.append(Hull(node: node, flat: flat, folded: folded, sails: [sail, coloured], papers: [paper, white]))
        }
    }

    /// Real paper in a 3D place, the flat shape on the painted lake.
    func dress(outdoors: Bool) {
        for hull in hulls {
            hull.flat.isHidden = outdoors
            hull.folded.isHidden = !outdoors
        }
    }

    var here: [LakeBoat] { hulls.compactMap(\.boat) }

    /// A boat stays in its place while it is there. Returns where a new one came to the water.
    func show(_ boats: [LakeBoat], night: Bool) -> [SIMD2<Float>] {
        // Nothing is touched for nothing: the scene may be being drawn.
        if let last, last.boats == boats, last.night == night { return [] }
        last = (boats, night)
        var new: [SIMD2<Float>] = []
        for i in hulls.indices {
            guard let boat = hulls[i].boat else { continue }
            hulls[i].boat = boats.first { $0.id == boat.id }
        }
        for boat in boats.prefix(Self.most) where !here.contains(where: { $0.id == boat.id }) {
            guard let i = hulls.firstIndex(where: { $0.boat == nil }) else { break }
            hulls[i].boat = boat
            hulls[i].shown = 0
            new.append(Self.slots[i].at)
        }
        for hull in hulls {
            for paper in hull.papers { paper.diffuse.contents = OfficeColor(night ? 0xC9D2E6 : 0xFFFDF8).platformColor }
            for sail in hull.sails { sail.diffuse.contents = OfficeColor(hull.boat?.isDone == true ? 0x4FA57F : night ? 0xB4826F : 0xE39A7C).platformColor }
        }
        return new
    }

    func step(_ dt: Float, time: Float, water: Float, still: Bool) {
        for i in hulls.indices {
            let isHere = hulls[i].boat != nil, node = hulls[i].node
            hulls[i].shown = still ? (isHere ? 1 : 0) : min(1, max(0, hulls[i].shown + (isHere ? dt : -dt) * 1.8))
            let shown = hulls[i].shown
            if node.isHidden != (shown == 0) { node.isHidden = shown == 0 }
            guard shown > 0 else { continue }
            let place = Self.slots[i], t = still ? 0 : time + Float(i) * 2.1
            // It comes up a little too far and settles.
            let size = shown * (1 + 0.35 * sin(shown * .pi))
            node.simdScale = SIMD3(repeating: size)
            node.simdPosition = SIMD3(place.at.x, height(water, t), place.at.y)
            node.simdEulerAngles = SIMD3(0.05 * sin(t * 0.9), place.turn + 0.09 * sin(t * 0.35), 0.07 * sin(t * 1.15))
        }
    }

    private func height(_ water: Float, _ t: Float) -> Float { water - 0.02 + 0.012 * sin(t * 1.3) }

    /// Where a boat floats, from its slot and not from the scene, which another thread draws meanwhile.
    func place(_ name: String, water: Float) -> SIMD3<Float>? {
        hulls.firstIndex { $0.boat?.name == name }.map { SIMD3(Self.slots[$0].at.x, water, Self.slots[$0].at.y) }
    }

    // MARK: Folding

    /// Every face is flat and seen from both sides, as paper is.
    private static func fold(paper: SCNMaterial, sail: SCNMaterial) -> SCNNode {
        let bow = SIMD3<Float>(-0.34, 0.17, 0), stern = SIMD3<Float>(0.34, 0.17, 0)
        let node = SCNNode()
        var sides: [SIMD3<Float>] = [], peak: [SIMD3<Float>] = []
        for z: Float in [-1, 1] {
            let rim = SIMD3<Float>(0, 0.11, 0.13 * z), left = SIMD3<Float>(-0.19, 0, 0.02 * z), right = SIMD3<Float>(0.19, 0, 0.02 * z)
            sides += [left, right, rim, left, rim, bow, right, stern, rim]
            peak += [SIMD3(-0.17, 0.09, 0.035 * z), SIMD3(0.17, 0.09, 0.035 * z), SIMD3(0, 0.36, 0)]
        }
        node.addChildNode(sheet(sides, paper))
        node.addChildNode(sheet(peak, sail))
        return node
    }

    private static func sheet(_ corners: [SIMD3<Float>], _ paint: SCNMaterial) -> SCNNode {
        var points: [SCNVector3] = [], normals: [SCNVector3] = []
        for i in stride(from: 0, to: corners.count, by: 3) {
            let (a, b, c) = (corners[i], corners[i + 1], corners[i + 2]), out = simd_normalize(simd_cross(b - a, c - a))
            points += [a, b, c, a, c, b].map { SCNVector3($0.x, $0.y, $0.z) }
            normals += Array(repeating: SCNVector3(out.x, out.y, out.z), count: 3) + Array(repeating: SCNVector3(-out.x, -out.y, -out.z), count: 3)
        }
        let faces = SCNGeometryElement(indices: points.indices.map { UInt16($0) }, primitiveType: .triangles)
        let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals)], elements: [faces])
        shape.materials = [paint]
        let node = SCNNode(geometry: shape)
        node.castsShadow = true
        return node
    }
}
#endif
