import CoreGraphics
import SceneKit
import simd

/// The look editor's set: a photographer's sweep of paper, floor curving into wall with no corner, and the shadow under the
/// character's feet. Only the editor asks for it. Still pictures for lists keep their clear background.
extension AvatarStage {
    /// False leaves the editor on the flat picture it had, so a test can put the two side by side.
    static var studioSet = true

    /// Puts the sweep behind the character, in the colours of the light or dark appearance. Call it after `prepareStudio`,
    /// which is what turns the camera to its last place. True when something changed.
    @discardableResult
    func studioBackdrop(dark: Bool) -> Bool {
        let name = dark ? "sweep-dark" : "sweep-light"
        let old = scene.rootNode.childNodes.filter { $0.name?.hasPrefix("sweep-") == true }
        guard Self.studioSet, old.first?.name != name else { return false }
        old.forEach { $0.removeFromParentNode() }

        let set = SCNNode()
        set.name = name
        // Square to the camera, which stands a little to the side of the character.
        set.simdEulerAngles.y = atan2(camera.simdPosition.x, camera.simdPosition.z)
        set.addChildNode(Self.sweep(dark: dark))
        // The main lamp stands to the front right, so the soft shadow leans back and to the left; the small dark one
        // right under the feet is what keeps them on the floor.
        set.addChildNode(Self.floorShadow(width: 1.15, depth: 0.8, strength: dark ? 0.42 : 0.2, at: SIMD3<Float>(-0.09, 0.001, -0.14)))
        set.addChildNode(Self.floorShadow(width: 0.52, depth: 0.34, strength: dark ? 0.62 : 0.4, at: SIMD3<Float>(0, 0.002, 0)))
        set.enumerateHierarchy { node, _ in node.castsShadow = false }
        scene.rootNode.addChildNode(set)
        return true
    }

    /// One sheet: flat floor, a quarter circle, then straight up. Its colours are drawn into it and no lamp changes them,
    /// so the light and dark appearance get exactly their own.
    private static func sweep(dark: Bool) -> SCNNode {
        let front: Float = 12, bend: Float = -0.9, radius: Float = 1.4, top: Float = 9, half: Float = 9
        var profile: [SIMD2<Float>] = [SIMD2(front, 0), SIMD2(bend, 0)]  // (z, y)
        for i in 1...16 {
            let turn: Float = Float(i) / Float(16) * Float.pi
            let a: Float = turn / Float(2)
            let across: Float = radius * sin(a)
            let drop: Float = Float(1) - cos(a)
            let z: Float = bend - across
            let y: Float = radius * drop
            profile.append(SIMD2<Float>(z, y))
        }
        profile.append(SIMD2(bend - radius, top))
        var along: [Float] = [0]
        for i in 1..<profile.count { along.append(along[i - 1] + simd_distance(profile[i - 1], profile[i])) }
        let length = along[along.count - 1]

        var points: [SCNVector3] = [], places: [CGPoint] = [], indices: [UInt16] = []
        for (i, one) in profile.enumerated() {
            let v = CGFloat(along[i] / length)
            points.append(SCNVector3(SIMD3<Float>(-half, one.y, one.x)))
            points.append(SCNVector3(SIMD3<Float>(half, one.y, one.x)))
            places.append(CGPoint(x: 0, y: v))
            places.append(CGPoint(x: 1, y: v))
        }
        for i in 0..<(profile.count - 1) {
            let a = UInt16(i * 2)
            indices += [a, a + 1, a + 2, a + 1, a + 3, a + 2]
        }
        let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: points), SCNGeometrySource(textureCoordinates: places)],
                                elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])

        // Warm paper by day, warm charcoal in the dark. The pool of light lies where the floor turns up behind the character.
        let pool: SIMD3<Float> = dark ? SIMD3(0.245, 0.215, 0.20) : SIMD3(0.975, 0.945, 0.89)
        let floor: SIMD3<Float> = dark ? SIMD3(0.135, 0.115, 0.105) : SIMD3(0.875, 0.835, 0.775)
        let high: SIMD3<Float> = dark ? SIMD3(0.085, 0.085, 0.095) : SIMD3(0.775, 0.80, 0.785)
        let turn = front - bend
        let side = 256
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            let s = (Float(y) + 0.5) / Float(side) * length
            let up = min(1, max(0, (s - turn - 0.4) / 2.6))
            let base = simd_mix(floor, high, SIMD3<Float>(repeating: up * up * (3 - 2 * up)))
            for x in 0..<side {
                let across = ((Float(x) + 0.5) / Float(side) * 2 - 1) * half
                let dx = across / 2.3, ds = (s - turn - 0.9) / 1.7
                var color = simd_mix(base, pool, SIMD3<Float>(repeating: exp(-(dx * dx + ds * ds))))
                // Half a step of noise, or a slow gradient shows bands.
                color += SIMD3<Float>(repeating: (PlaceScenery.noise(x, y, side: side, cells: side, seed: 91) - 0.5) / 255)
                let i = (y * side + x) * 4
                (bytes[i], bytes[i + 1], bytes[i + 2]) = (PlaceScenery.byte(color.x), PlaceScenery.byte(color.y), PlaceScenery.byte(color.z))
            }
        }
        let paper = SCNMaterial()
        paper.lightingModel = .constant
        paper.diffuse.contents = PlaceScenery.image(bytes, side)
        paper.diffuse.mipFilter = .linear
        paper.isDoubleSided = true
        shape.materials = [paper]
        let node = SCNNode(geometry: shape)
        node.renderingOrder = -2
        return node
    }

    /// A soft round patch of shade lying on the floor, darkest in the middle.
    private static func floorShadow(width: CGFloat, depth: CGFloat, strength: CGFloat, at: SIMD3<Float>) -> SCNNode {
        let fade = PlaceScenery.picture(CGSize(width: 128, height: 128)) { context in
            let colors = [strength, strength * 0.55, strength * 0.12, 0].map { CGColor(srgbRed: 0.10, green: 0.06, blue: 0.04, alpha: $0) }
            guard let shade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.4, 0.75, 1]) else { return }
            let middle = CGPoint(x: 64, y: 64)
            context.drawRadialGradient(shade, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 64, options: [])
        }
        let paint = SCNMaterial()
        paint.lightingModel = .constant
        paint.diffuse.contents = fade
        paint.writesToDepthBuffer = false
        paint.isDoubleSided = true
        let plane = SCNPlane(width: width, height: depth)
        plane.materials = [paint]
        let node = SCNNode(geometry: plane)
        node.simdEulerAngles.x = -Float.pi / 2
        node.simdPosition = at
        node.renderingOrder = -1
        return node
    }
}
