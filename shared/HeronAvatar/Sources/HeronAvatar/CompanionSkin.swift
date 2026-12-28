import SceneKit
import simd

@MainActor
struct CompanionSkin {
    let root: SCNNode
    let mesh: SCNNode
    let joints: [String: SCNNode]

    init?(template: SCNNode, pivots: [String: SIMD3<Float>]) {
        let meshes = template.childNodes { node, _ in node.geometry != nil }
        guard meshes.count == 1, let original = meshes.first,
              let skin = original.skinner, skin.bones.count == pivots.count,
              let source = skin.baseGeometry ?? original.geometry,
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
