#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import CoreGraphics
import Foundation
import HeronAvatar
import HeronPlaces
import Metal
import RealityKit
import SceneKit
import simd
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// What gives this RealityKit room the look of the SceneKit office: a real place outside the window, the shared furniture
// models, and sunlight lying on the floor.

/// What is outside the window: one of the app's 3D places, photographed once and kept.
@MainActor
enum RealityOfficeOutside {
    private static var taken: [String: CGImage] = [:]

    /// The place that shows what the style's window looks at. Hills are the lake's, or the garden's in the garden room.
    static func place(style: String, view: String) -> String {
        switch view {
        case "sea": "beach"
        case "city", "forest", "snow", "space": view
        default: style == "garden" ? "garden" : "lake"
        }
    }

    /// nil when there is no graphics chip or no such place; the room then keeps its cut-out landscape.
    static func picture(_ place: String, night: Bool) -> CGImage? {
        let hour = night ? "night" : "day", key = place + " " + hour
        if let known = taken[key] { return known }
        guard let device = MTLCreateSystemDefaultDevice(), let all = PlaceBook.shared.scenes[place]?.colors,
              let colors = all[hour] ?? all["day"], let built = PlaceScenery.build(place, hour: hour, colors: colors) else { return nil }
        let scene = SCNScene()
        built.node.simdPosition.y = -PlaceScenery.waterLevel
        scene.rootNode.addChildNode(built.node)
        scene.background.contents = built.sky
        scene.fogColor = built.air
        scene.fogStartDistance = built.airFrom
        scene.fogEndDistance = built.airTo
        scene.fogDensityExponent = 1.4
        let light = PlaceScenery.light(place, hour: hour, colors: colors)
        AvatarCharacter.light(scene, place: light)
        let sun = SCNNode(), lamp = SCNLight()
        lamp.type = .directional
        if let light {
            lamp.color = light.sun
            lamp.intensity = light.sunStrength
        }
        sun.light = lamp
        sun.simdPosition = SIMD3<Float>(-5, 7, 4)
        sun.simdLook(at: SIMD3<Float>(0, 0, 0))
        scene.rootNode.addChildNode(sun)
        let lens = SCNCamera()
        lens.projectionDirection = .horizontal
        lens.fieldOfView = 74
        lens.zNear = 0.5
        lens.zFar = 6000
        let eye = SCNNode()
        eye.camera = lens
        // Standing height, looking a little down, so the horizon sits near the phone camera's eye line.
        eye.simdPosition = SIMD3<Float>(0, 1.8, 6)
        eye.simdEulerAngles = SIMD3<Float>(-2 * Float.pi / 180, 0, 0)
        scene.rootNode.addChildNode(eye)
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = eye
        // Three to one, the shape of the sheet behind the window.
        let drawn = renderer.snapshot(atTime: 0, with: CGSize(width: 1536, height: 512), antialiasingMode: .multisampling4X)
        #if canImport(AppKit)
        let picture = drawn.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let picture = drawn.cgImage
        #endif
        taken[key] = picture
        return picture
    }
}

/// Soft patches of sun on the floor below the window.
@MainActor
enum RealityOfficeSun {
    private static var texture: TextureResource?

    static func patches(below opening: BoundingBox) -> Entity? {
        guard let soft = texture ?? drawn() else { return nil }
        texture = soft
        var light = UnlitMaterial()
        light.color = .init(tint: .white, texture: .init(soft))
        light.blending = .transparent(opacity: 0.999)
        let group = Entity()
        group.name = "window-patch"
        for x: Float in [-1.25, 0.55] {
            let patch = ModelEntity(mesh: .generatePlane(width: 1.15, depth: 1.9), materials: [light])
            patch.position = SIMD3(x, OfficeInterior.floor + 0.002, opening.max.z + 1.15)
            patch.orientation = simd_quatf(angle: 0.22, axis: SIMD3(0, 1, 0))
            group.addChild(patch)
        }
        return group
    }

    /// Thin layers of warm light, each a little smaller than the last, so the edge is soft.
    private static func drawn() -> TextureResource? {
        let side = 128
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.setFillColor(CGColor(srgbRed: 1, green: 0.9, blue: 0.66, alpha: 0.032))
        for i in 0..<8 {
            let inset = CGFloat(i * 3)
            c.fill(CGRect(x: inset, y: inset, width: CGFloat(side) - inset * 2, height: CGFloat(side) - inset * 2))
        }
        guard let image = c.makeImage() else { return nil }
        return try? TextureResource.generate(from: image, options: .init(semantic: .color))
    }
}

/// Turns a SceneKit model into RealityKit meshes, so both offices draw the same furniture. RealityKit has no colour per
/// point, so the triangles are sorted by their colour and each colour gets its own surface.
@MainActor
enum RealityModel {
    private static var textures: [String: TextureResource] = [:]

    static func entity(_ node: SCNNode) -> Entity? {
        let holder = SCNNode()
        holder.addChildNode(node)
        let root = Entity()
        for one in holder.childNodes(passingTest: { _, _ in true }) {
            guard let geometry = one.geometry, let material = geometry.firstMaterial else { continue }
            for part in parts(of: geometry, on: one, in: holder, material: material) { root.addChild(part) }
        }
        return root.children.isEmpty ? nil : root
    }

    /// The numbers of one source, vector by vector.
    private static func vectors(_ source: SCNGeometrySource) -> [[Float]] {
        guard source.usesFloatComponents else { return [] }
        let wide = source.bytesPerComponent
        guard wide == 4 || wide == 8 else { return [] }
        return source.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [[Float]] in
            (0..<source.vectorCount).map { (i: Int) -> [Float] in
                (0..<source.componentsPerVector).map { (c: Int) -> Float in
                    let offset = source.dataOffset + i * source.dataStride + c * wide
                    if wide == 4 { return raw.loadUnaligned(fromByteOffset: offset, as: Float.self) }
                    return Float(raw.loadUnaligned(fromByteOffset: offset, as: Double.self))
                }
            }
        }
    }

    private static func triangles(_ geometry: SCNGeometry) -> [Int] {
        var all: [Int] = []
        for element in geometry.elements where element.primitiveType == .triangles {
            let wide = element.bytesPerIndex
            guard wide == 2 || wide == 4 else { continue }
            element.data.withUnsafeBytes { raw in
                for i in 0..<(element.primitiveCount * 3) {
                    if wide == 2 {
                        all.append(Int(raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)))
                    } else {
                        all.append(Int(raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
                    }
                }
            }
        }
        return all
    }

    private static func parts(of geometry: SCNGeometry, on node: SCNNode, in root: SCNNode, material: SCNMaterial) -> [ModelEntity] {
        guard let vertex = geometry.sources(for: .vertex).first, let normal = geometry.sources(for: .normal).first else { return [] }
        let points: [SIMD3<Float>] = vectors(vertex).map { (v: [Float]) -> SIMD3<Float> in
            let local = SIMD3<Float>(v[0], v[1], v[2])
            return node.simdConvertPosition(local, to: root)
        }
        let normals: [SIMD3<Float>] = vectors(normal).map { (v: [Float]) -> SIMD3<Float> in
            let local = SIMD3<Float>(v[0], v[1], v[2])
            let turned: SIMD3<Float> = node.simdConvertVector(local, to: root)
            return simd_normalize(turned)
        }
        guard normals.count == points.count else { return [] }
        let stretch = material.diffuse.contentsTransform
        let scale = SIMD2<Float>(Float(stretch.m11), Float(stretch.m22))
        var spots: [SIMD2<Float>] = geometry.sources(for: .texcoord).first.map { (source: SCNGeometrySource) -> [SIMD2<Float>] in
            return vectors(source).map { (v: [Float]) -> SIMD2<Float> in
                let across: Float = v[0] * scale.x
                let up: Float = v[1] * scale.y
                return SIMD2<Float>(across, Float(1) - up)
            }
        } ?? []
        if spots.count != points.count { spots = Array(repeating: SIMD2<Float>(0, 0), count: points.count) }
        let tints = geometry.sources(for: .color).first.map { vectors($0) } ?? []

        var order: [SIMD3<Int32>] = []
        var groups: [SIMD3<Int32>: [Int]] = [:]
        let all = triangles(geometry)
        for start in stride(from: 0, to: all.count - 2, by: 3) {
            let first = all[start]
            let tint: [Float] = first < tints.count ? tints[first] : [1, 1, 1]
            // Colours a twentieth apart look alike, and fewer surfaces are fewer draws.
            let key = SIMD3<Int32>(Int32((tint[0] * 20).rounded()), Int32((tint[1] * 20).rounded()), Int32((tint[2] * 20).rounded()))
            if groups[key] == nil { order.append(key) }
            groups[key, default: []] += [all[start], all[start + 1], all[start + 2]]
        }
        return order.compactMap { (key: SIMD3<Int32>) -> ModelEntity? in
            guard let list = groups[key] else { return nil }
            var remap: [Int: UInt32] = [:]
            var positions: [SIMD3<Float>] = [], facing: [SIMD3<Float>] = [], mapped: [SIMD2<Float>] = []
            var indices: [UInt32] = []
            for i in list where i < points.count {
                if let known = remap[i] {
                    indices.append(known)
                    continue
                }
                let next = UInt32(positions.count)
                remap[i] = next
                indices.append(next)
                positions.append(points[i])
                facing.append(normals[i])
                mapped.append(spots[i])
            }
            var mesh = MeshDescriptor(name: "model")
            mesh.positions = MeshBuffers.Positions(positions)
            mesh.normals = MeshBuffers.Normals(facing)
            mesh.textureCoordinates = MeshBuffers.TextureCoordinates(mapped)
            mesh.primitives = .triangles(indices)
            guard let resource = try? MeshResource.generate(from: [mesh]) else { return nil }
            let tint = SIMD3<Float>(Float(key.x), Float(key.y), Float(key.z)) / 20
            return ModelEntity(mesh: resource, materials: [surface(material, tint: tint)])
        }
    }

    private static func surface(_ material: SCNMaterial, tint: SIMD3<Float>) -> PhysicallyBasedMaterial {
        var made = PhysicallyBasedMaterial()
        if let picture = texture(material.diffuse.contents, .color, "color") {
            made.baseColor = .init(tint: OfficeColor(rgb: tint).platformColor, texture: .init(picture))
        } else {
            made.baseColor = .init(tint: OfficeColor(rgb: linear(material.diffuse.contents) * tint).platformColor)
        }
        if let bumps = texture(material.normal.contents, .normal, "normal") { made.normal = .init(texture: .init(bumps)) }
        if let coarse = texture(material.roughness.contents, .raw, "rough") {
            made.roughness = .init(texture: .init(coarse))
        } else {
            made.roughness = .init(floatLiteral: (material.roughness.contents as? NSNumber)?.floatValue ?? 0.7)
        }
        made.metallic = .init(floatLiteral: (material.metalness.contents as? NSNumber)?.floatValue ?? 0)
        if material.isDoubleSided { made.faceCulling = .none }
        return made
    }

    private static func texture(_ contents: Any?, _ semantic: TextureResource.Semantic, _ name: String) -> TextureResource? {
        guard let contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return nil }
        let image = contents as! CGImage
        let key = "\(name) \(ObjectIdentifier(image))"
        if let known = textures[key] { return known }
        let made = try? TextureResource.generate(from: image, options: .init(semantic: semantic))
        textures[key] = made
        return made
    }

    /// A colour of a SceneKit surface in linear light. White when it is not a colour.
    private static func linear(_ contents: Any?) -> SIMD3<Float> {
        guard let color = contents as? PlatformColor else { return SIMD3<Float>(1, 1, 1) }
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        #if canImport(UIKit)
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
        color.usingColorSpace(.sRGB)?.getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        func one(_ v: CGFloat) -> Float {
            let v = Float(v)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return SIMD3(one(r), one(g), one(b))
    }
}
#endif
