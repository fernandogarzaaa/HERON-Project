#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import CoreImage
import HeronAvatar
import Metal
import RealityKit
import os

@MainActor
enum VisitFabric {
    private static let log = Logger(subsystem: "HeronVisit", category: "Fabric")
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let colors = CGColorSpace(name: CGColorSpace.sRGB)
    private static let device = MTLCreateSystemDefaultDevice()
    private static let swatches: NSCache<NSString, TextureResource> = {
        let cache = NSCache<NSString, TextureResource>()
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 12
        return cache
    }()

    static func dress(_ node: Entity, body: CompanionBody, wardrobe: StageWardrobe, accessory: CompanionAccessory? = nil, tiled: Bool = false) {
        if var model = node.components[ModelComponent.self] {
            let names = accessory.map { body.ownsArt($0) && body != .heron && body != .bear ? ["Silk"] : $0.materialNames } ?? body.materialNames
            let count = model.materials.count
            var dyedMaps: [String: TextureResource] = [:]
            let hidden = accessory == nil ? body.hiddenMaterial(wardrobe.look) : nil
            model.materials = model.materials.enumerated().map { index, item -> any Material in
                guard var material = item as? PhysicallyBasedMaterial else { return item }
                let name: String
                if #available(macOS 15, iOS 18, *), let imported = item.name, !imported.isEmpty {
                    name = imported
                } else if tiled {
                    name = "CoatHair"
                } else if names.count == count {
                    name = names[index]
                } else {
                    return item
                }
                if name == hidden {
                    material.blending = .transparent(opacity: .init(floatLiteral: 0))
                    material.opacityThreshold = 0.5
                    return material
                }
                if name == "FaceChestnut" || name == "FinchChestnut" {
                    material.roughness = 0.20
                    material.specular = 0.73
                    material.clearcoat = 0.87
                    material.clearcoatRoughness = 0.11
                    return material
                }
                if accessory != nil || tiled {
                    material.baseColor.texture = repeating(material.baseColor.texture)
                    material.normal.texture = repeating(material.normal.texture)
                }
                let role = accessory == nil ? body.colorRole(name) : accessory?.colorRole(name)
                guard let role else { return material }
                if let dye = body.dye(role, look: wardrobe.look, accessory: accessory) {
                    if var texture = material.baseColor.texture {
                        // Heron's and Cocoa's coats each use one picture. The others can use one for cloth and one for its nap.
                        let shared = accessory == nil && (body == .heron || body == .bear)
                        let key = "\(body.rawValue):\(accessory?.rawValue ?? "-"):\(shared ? String(describing: role) : tiled ? name + (body.hair(wardrobe.look) ?? "") : name):\(dye)"
                        let slot = shared || accessory != nil ? key : "\(ObjectIdentifier(texture.resource)):\(dye)"
                        if #available(macOS 15, iOS 18, *),
                           let dyed = dyedMaps[slot] ?? swatch(texture.resource, dye: dye, soft: role == .skin, key: key as NSString) {
                            dyedMaps[slot] = dyed
                            texture.resource = dyed
                            material.baseColor = .init(tint: .white, texture: texture)
                        } else {
                            material.baseColor.tint = OfficeColor(rgb: SIMD3(dye.x, dye.y, dye.z)).platformColor
                        }
                    } else {
                        material.baseColor.tint = OfficeColor(rgb: SIMD3(dye.x, dye.y, dye.z)).platformColor
                    }
                }
                if role != .outfit, wardrobe.finish != .satin {
                    let finish = wardrobe.finish
                    material.roughness = .init(floatLiteral: finish.plumageRoughness)
                    material.metallic = .init(floatLiteral: finish.metallic)
                    material.specular = .init(floatLiteral: finish.specular)
                    material.clearcoat = .init(floatLiteral: min(0.18, finish.clearcoat))
                    material.clearcoatRoughness = .init(floatLiteral: finish.clearcoatRoughness)
                    if finish == .glass {
                        material.blending = .transparent(opacity: .init(floatLiteral: finish.figureOpacity))
                    }
                }
                return material
            }
            node.components.set(model)
        }
        for child in node.children { dress(child, body: body, wardrobe: wardrobe, accessory: accessory, tiled: tiled) }
    }

    private static func repeating(_ input: MaterialParameters.Texture?) -> MaterialParameters.Texture? {
        guard var texture = input else { return nil }
        texture.sampler.modify {
            $0.sAddressMode = .repeat
            $0.tAddressMode = .repeat
        }
        return texture
    }

    @available(macOS 15, iOS 18, *)
    private static func swatch(_ source: TextureResource, dye: SIMD4<Float>, soft: Bool, key: NSString) -> TextureResource? {
        if let existing = swatches.object(forKey: key) { return existing }
        guard let device, let colors, source.textureType == .type2D, dye.w > 0 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: source.pixelFormat, width: source.width, height: source.height, mipmapped: source.mipmapLevelCount > 1
        )
        descriptor.mipmapLevelCount = source.mipmapLevelCount
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget, .pixelFormatView]
        descriptor.storageMode = .private
        guard let buffer = device.makeTexture(descriptor: descriptor) else { return nil }
        do {
            try source.copy(to: buffer)
            guard let original = CIImage(mtlTexture: buffer, options: [.colorSpace: colors]) else { return nil }
            let relative = CGFloat(1 / dye.w)
            let luma = CIVector(x: 0.2126 * relative, y: 0.7152 * relative, z: 0.0722 * relative, w: 0)
            // Skin keeps less of the sculpture's shading, as in CompanionPalette.
            let low: CGFloat = soft ? 0.32 : 0.07, high: CGFloat = soft ? 1.0 : 2.4
            var shade = original.oriented(.downMirrored)
                .applyingFilter("CIColorMatrix", parameters: ["inputRVector": luma, "inputGVector": luma, "inputBVector": luma])
            if soft {
                let ease = CIVector(x: 0.92, y: 0, z: 0, w: 0)
                shade = shade.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.5])
                    .applyingFilter("CIColorMatrix", parameters: ["inputRVector": ease, "inputGVector": ease, "inputBVector": ease])
            }
            let texture = shade
                .applyingFilter("CIColorClamp", parameters: [
                    "inputMinComponents": CIVector(x: low, y: low, z: low, w: 0),
                    "inputMaxComponents": CIVector(x: high, y: high, z: high, w: 1)
                ])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: CGFloat(dye.x), y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: CGFloat(dye.y), z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(dye.z), w: 0)
                ])
            guard let pixels = context.createCGImage(texture, from: texture.extent, format: .RGBA8, colorSpace: colors) else {
                return nil
            }
            let result = try TextureResource.generate(from: pixels, options: .init(semantic: .color))
            swatches.setObject(result, forKey: key, cost: source.width * source.height * 16 / 3)
            return result
        } catch {
            log.error("Texture conversion failed \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }
}
#endif
