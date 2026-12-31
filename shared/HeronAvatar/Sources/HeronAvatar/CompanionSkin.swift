import SceneKit
import simd

@MainActor
struct CompanionSkin {
    let root: SCNNode
    let mesh: SCNNode
    let joints: [String: SCNNode]

    /// The same shape with one of its materials left out, such as glasses that are part of a sculpture.
    private static func geometry(_ source: SCNGeometry?, without hidden: String?) -> SCNGeometry? {
        guard let source, let hidden, source.materials.count == source.elements.count,
              let slot = source.materials.firstIndex(where: { $0.name == hidden }) else { return source }
        var elements = source.elements, materials = source.materials
        elements.remove(at: slot)
        materials.remove(at: slot)
        // Imported shapes keep separate index lists for points, normals and texture places.
        let kept = SCNGeometry(sources: source.sources, elements: elements, sourceChannels: source.geometrySourceChannels)
        kept.materials = materials
        return kept
    }

    init?(template: SCNNode, pivots: [String: SIMD3<Float>], without hidden: String? = nil) {
        let meshes = template.childNodes { node, _ in node.geometry != nil }
        guard meshes.count == 1, let original = meshes.first,
              let skin = original.skinner, skin.bones.count == pivots.count,
              let source = Self.geometry(skin.baseGeometry ?? original.geometry, without: hidden),
              let geometry = source.copy() as? SCNGeometry else { return nil }
        let copy = template.clone()
        var nodes: [ObjectIdentifier: SCNNode] = [:]
        func pair(_ node: SCNNode, _ clone: SCNNode) {
            nodes[ObjectIdentifier(node)] = clone
            for (a, b) in zip(node.childNodes, clone.childNodes) { pair(a, b) }
        }
        pair(template, copy)
        guard let mesh = nodes[ObjectIdentifier(original)] else { return nil }
        var named: [String: SCNNode] = [:]
        var bones: [SCNNode] = []
        for old in skin.bones {
            guard let joint = nodes[ObjectIdentifier(old)], joint !== old,
                  let name = joint.name, named[name] == nil,
                  let pivot = pivots[name],
                  simd_distance(joint.simdConvertPosition(.zero, to: copy), pivot) < 0.002 else { return nil }
            named[name] = joint
            bones.append(joint)
        }
        let colors = source.materials.compactMap { $0.copy() as? SCNMaterial }
        guard !colors.isEmpty, colors.count == source.materials.count else { return nil }
        for material in colors where material.name?.hasSuffix("Nap") == true {
            material.isDoubleSided = false
        }
        geometry.materials = colors
        let rebind = SCNSkinner(baseGeometry: geometry, bones: bones, boneInverseBindTransforms: skin.boneInverseBindTransforms,
                                boneWeights: skin.boneWeights, boneIndices: skin.boneIndices)
        rebind.baseGeometryBindTransform = skin.baseGeometryBindTransform
        if let skeleton = skin.skeleton {
            guard let mapped = nodes[ObjectIdentifier(skeleton)] else { return nil }
            rebind.skeleton = mapped
        }
        mesh.geometry = geometry
        mesh.skinner = rebind
        root = copy
        self.mesh = mesh
        joints = named
    }
}
