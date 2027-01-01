#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd

@MainActor
enum PracticePortrait {
    static func fit(_ figure: Entity, head: Entity, skull: Entity) {
        fitEyes(head: head, front: skull.visualBounds(relativeTo: head).max.z)
        fitClothes(figure: figure, chin: skull.visualBounds(relativeTo: figure).min.y)
    }

    private static func fitEyes(head: Entity, front: Float) {
        let owl = head.findEntity(named: "beakUpper") != nil
        let span: Float = owl ? 0.09 : 0.07
        let eyes: Float = owl ? 0.025 : 0.019
        for side in ["L", "R"] {
            guard let white = head.findEntity(named: "eyeWhite" + side),
                  let pupil = head.findEntity(named: "pupil" + side) as? ModelEntity else { continue }
            let sign: Float = side == "L" ? -1 : 1
            white.position = SIMD3(span * sign, eyes, front - 0.026)
            pupil.position = SIMD3((span - 0.004) * sign, eyes, front + 0.011)
            pupil.model?.materials = [SimpleMaterial(color: OfficeColor(0x261C23).platformColor, roughness: 0.25, isMetallic: false)]
            pupil.scale.x = 1.08
            let spot = ModelEntity(mesh: .generateSphere(radius: 0.007), materials: [UnlitMaterial(color: .white)])
            spot.name = "catchlight" + side
            spot.position = SIMD3(-0.007, 0.009, owl ? 0.029 : 0.020)
            pupil.addChild(spot)
        }
        if let frames = head.children.first(where: { $0.name.hasPrefix("glasses:") }) {
            fitGlasses(frames, span: span, eyes: eyes, front: front)
        }
    }

    private static func fitClothes(figure: Entity, chin: Float) {
        guard let body = figure.findEntity(named: "body") else { return }
        body.scale.x *= 0.80
        body.scale.z *= 0.76
        body.position.y += max(0, chin + 0.06 - body.visualBounds(relativeTo: figure).max.y)
        let chest = body.visualBounds(relativeTo: figure)
        if let body = body as? ModelEntity, let material = body.model?.materials.first,
           figure.findEntity(named: "wingL") == nil, figure.findEntity(named: "armL") == nil {
            for side in ["L", "R"] {
                let arm = ModelEntity(mesh: .generateSphere(radius: 0.066), materials: [material])
                arm.name = "arm" + side
                arm.scale.y = 1.95
                arm.position.z = chest.center.z + 0.065
                body.parent?.addChild(arm)
            }
        }
        for name in ["wingL", "wingR", "armL", "armR"] {
            guard let arm = figure.findEntity(named: name) else { continue }
            arm.position.x = chest.extents.x * (name.hasSuffix("L") ? -0.45 : 0.45)
            arm.position.y = chest.center.y + 0.06
        }
        if let bib = figure.findEntity(named: "belly") {
            bib.position.y = chest.center.y + 0.025
            bib.position.z = chest.max.z - 0.092
        }
        let neck = SIMD3<Float>(0, chin - 0.025, chest.max.z + 0.052)
        if let knot = figure.findEntity(named: "tieKnot"), let tie = knot.parent {
            tie.position = neck - knot.position
            tie.findEntity(named: "tieBlade")?.position.y = knot.position.y - 0.108
        } else if let bow = figure.findEntity(named: "bowKnot"), let tie = bow.parent {
            tie.position = neck - bow.position
        } else if let collar = figure.findEntity(named: "scarfCollar") {
            collar.scale = SIMD3(1.48, 0.35, 0.72)
            collar.position = neck - SIMD3(0, 0, 0.085)
            figure.findEntity(named: "scarfTail")?.position = neck - SIMD3(0.08, 0.084, 0)
        }
    }

    private static func fitGlasses(_ frames: Entity, span: Float, eyes: Float, front: Float) {
        let single = frames.name == "glasses:monocle"
        let color = OfficeColor(single ? 0xEDB450 : 0x292332)
        let shape = OfficeShape().ring(span * 0.88, 0.005, color, 0, 0, 0)
        var descriptor = MeshDescriptor(name: "rim")
        descriptor.positions = .init(shape.points)
        descriptor.normals = .init(shape.normals)
        descriptor.primitives = .triangles(shape.indices)
        let mesh = try? MeshResource.generate(from: [descriptor])
        frames.position = SIMD3(0, eyes, front + 0.004)
        for part in Array(frames.children) where part.name != "bridge" && part.name != "monocleChain" {
            part.removeFromParent()
        }
        guard let mesh else {
            frames.isEnabled = false
            return
        }
        let metal = SimpleMaterial(color: color.platformColor, roughness: 0.36, isMetallic: true)
        for x in single ? [span] : [-span, span] {
            let rim = ModelEntity(mesh: mesh, materials: [metal])
            rim.name = single ? "monocleRim" : (x < 0 ? "rimL" : "rimR")
            rim.position.x = x
            frames.addChild(rim)
        }
        if let chain = frames.findEntity(named: "monocleChain") {
            chain.position = SIMD3(span * 1.86, -0.054, 0)
            chain.scale.y = 5.6
        }
    }
}

extension RealityOffice {
    public static func rehearsal() -> Entity {
        let booth = Entity()
        booth.name = "practice"
        func panel(_ size: SIMD3<Float>, _ position: SIMD3<Float>, _ color: UInt32) {
            let fabric = SimpleMaterial(color: OfficeColor(color).platformColor, roughness: 0.88, isMetallic: false)
            let wall = ModelEntity(mesh: .generateBox(size: size, cornerRadius: 0.012), materials: [fabric])
            wall.position = position
            booth.addChild(wall)
        }
        panel([12, 5, 0.1], [0, 1, 1.6], 0x193743)
        panel([1.83, 4, 0.1], [0, 1, 1.69], 0x265260)
        for side: Float in [-1, 1] {
            panel([0.026, 4, 0.032], [side * 0.951, 1, 1.74], 0xEDB670)
            for slat in 0..<9 {
                let x = side * (1.05 + Float(slat) * 0.18)
                panel([0.105, 4, 0.085], [x, 1, 1.71], slat.isMultiple(of: 2) ? 0x815446 : 0x67473E)
            }
            let bulb = ModelEntity(mesh: .generateSphere(radius: 0.066), materials: [UnlitMaterial(color: OfficeColor(0xFFE199).platformColor)])
            bulb.position = SIMD3(side * 0.66, 1.18, 1.94)
            booth.addChild(bulb)
            panel([0.009, 2, 0.009], [bulb.position.x, 2.23, 1.94], 0xAD8556)
            panel([0.057, 0.06, 0.057], [bulb.position.x, 1.265, 1.94], 0xC99B5E)
        }
        return booth
    }
}
#endif
