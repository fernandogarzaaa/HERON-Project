#if canImport(Metal)
import Foundation
import HeronAvatar
import Metal

#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#endif

/// Compiles the embedded Metal library once. Drawing uses PBR numbers from `PBRFinish`.
public enum VisitShaders {
    private static let library = MTLCreateSystemDefaultDevice().flatMap {
        try? $0.makeLibrary(source: VisitMetal.source, options: nil)
    }
    private static let post: MTLComputePipelineState? = {
        guard let library, let function = library.makeFunction(name: VisitMetal.postName) else { return nil }
        return try? library.device.makeComputePipelineState(function: function)
    }()

    public static var compiled: Bool { library != nil }
    public static func prepare() { _ = library }

    public static func postPipeline(for device: MTLDevice) -> MTLComputePipelineState? {
        guard let post, post.device.registryID == device.registryID else { return nil }
        return post
    }

    #if (os(iOS) || os(macOS)) && canImport(RealityKit)
    static func material(color: OfficeColor, finish: PBRFinish) -> any Material {
        if finish == .glass, let custom = custom(named: VisitMetal.frostName, color: color, finish: finish) { return custom }
        if finish == .anodized, let custom = custom(named: VisitMetal.aluminumName, color: color, finish: finish) { return custom }
        var pbr = PhysicallyBasedMaterial()
        pbr.baseColor = .init(tint: color.platformColor)
        pbr.roughness = .init(floatLiteral: finish.roughness)
        pbr.metallic = .init(floatLiteral: finish.metallic)
        pbr.clearcoat = .init(floatLiteral: finish.clearcoat)
        pbr.blending = finish == .glass ? .transparent(opacity: .init(floatLiteral: finish.opacity)) : .opaque
        return pbr
    }

    /// Soft feather PBR with high roughness so plumage stays matte.
    static func feather(color: OfficeColor, finish: PBRFinish) -> PhysicallyBasedMaterial? {
        var pbr = PhysicallyBasedMaterial()
        pbr.baseColor = .init(tint: color.platformColor)
        pbr.roughness = .init(floatLiteral: max(finish.roughness, 0.62))
        pbr.metallic = .init(floatLiteral: 0)
        pbr.clearcoat = .init(floatLiteral: 0.08)
        pbr.specular = .init(floatLiteral: finish.specular)
        // Warm golden rim and subsurface feather warmth. emissiveIntensity alone stays black without a colour.
        pbr.emissiveColor = .init(color: VisitPaint.rgb(1, 0.84, 0.48))
        pbr.emissiveIntensity = max(finish.rim, finish.subsurface) * 0.35
        if #available(iOS 18.0, macOS 15.0, *) {
            pbr.sheen = .init(tint: VisitPaint.rgb(1, 0.86, 0.62, CGFloat(0.25 + finish.subsurface * 0.5)))
        }
        return pbr
    }

    /// CustomMaterial needs a RealityKit surface shader. When the compiled library cannot supply one, PBR still draws.
    private static func custom(named: String, color: OfficeColor, finish: PBRFinish) -> CustomMaterial? {
        // The runtime compiler may expose Metal without the RealityKit surface headers.
        guard let library, library.functionNames.contains(named) else { return nil }
        do {
            let shader = CustomMaterial.SurfaceShader(named: named, in: library)
            var material = try CustomMaterial(surfaceShader: shader, lightingModel: .lit)
            material.baseColor = .init(tint: color.platformColor)
            material.roughness = .init(floatLiteral: finish.roughness)
            material.metallic = .init(floatLiteral: finish.metallic)
            if finish == .glass { material.blending = .transparent(opacity: .init(floatLiteral: 1)) }
            return material
        } catch {
            return nil
        }
    }
    #endif
}
#endif
