import Foundation
import ImageIO
import SceneKit
import simd

/// The surfaces of the characters: feathers, fur, wool, skin, shell and glass. The numbers come from
/// `Characters/characters.js` (`MATERIALS`). SceneKit shows more of the room in a shine than three.js does, so horn, glass
/// and the inside of a mouth shine less here.
@MainActor
enum CharacterSurface {
    private struct Kind {
        var map: String?
        var alpha: String?
        var normal: String?
        var bump: Float = 1
        var rough: Float = 0.6
        var metal: Float = 0
        var coat: Float = 0
        var opacity: Float = 1
        var twoSided = false
        var lit = true
    }

    private static let kinds: [String: Kind] = [
        "coat": Kind(map: "feather", alpha: "featherAlpha", normal: "featherNormal", bump: 0.55, rough: 0.74, twoSided: true),
        "down": Kind(map: "down", alpha: "downAlpha", normal: "downNormal", bump: 0.55, rough: 0.92, twoSided: true),
        "fur": Kind(map: "fur", alpha: "furAlpha", normal: "furNormal", bump: 0.4, rough: 0.88, twoSided: true),
        "under": Kind(rough: 1), "soft": Kind(rough: 0.62), "felt": Kind(rough: 0.95),
        "cloth": Kind(normal: "weave", bump: 0.35, rough: 0.85, twoSided: true),
        "wool": Kind(map: "knit", normal: "knitNormal", bump: 1.1, rough: 0.95, twoSided: true),
        "scales": Kind(normal: "scalesNormal", bump: 0.8, rough: 0.42, coat: 0.35), "legs": Kind(normal: "platesNormal", bump: 0.55, rough: 0.55, coat: 0.2),
        "horn": Kind(rough: 0.42, coat: 0.15), "shell": Kind(rough: 0.3, coat: 0.8), "wet": Kind(rough: 0.28, coat: 0.9), "metal": Kind(rough: 0.32, metal: 0.9),
        "eye": Kind(map: "iris", rough: 0.12, coat: 1), "glass": Kind(opacity: 0.12, lit: false), "mouth": Kind(rough: 1), "dark": Kind(rough: 0.08, coat: 1),
        "straw": Kind(normal: "weave", bump: 0.9, rough: 0.8, twoSided: true), "glow": Kind(lit: false),
    ]

    /// The names that the script's surfaces go by.
    static var names: Set<String> { Set(kinds.keys) }

    static func castsShadow(_ name: String) -> Bool { name != "glass" && name != "glow" }

    /// The neck bends on the graphics chip, so thousands of feathers move for free. `heronBend` holds turn, nod, tilt and
    /// breath; `heronNeck` where the bend starts, where it ends and where the chest is.
    private static let bending = """
    #pragma arguments
    float4 heronBend;
    float4 heronNeck;
    #pragma body
    float3 heronP = _geometry.position.xyz;
    float heronW = smoothstep(heronNeck.x, heronNeck.y, heronP.y);
    float heronA = heronBend.x * heronW, heronB = heronBend.y * heronW, heronC = heronBend.z * heronW;
    float3x3 heronY = float3x3(float3(cos(heronA), 0.0, -sin(heronA)), float3(0.0, 1.0, 0.0), float3(sin(heronA), 0.0, cos(heronA)));
    float3x3 heronX = float3x3(float3(1.0, 0.0, 0.0), float3(0.0, cos(heronB), sin(heronB)), float3(0.0, -sin(heronB), cos(heronB)));
    float3x3 heronZ = float3x3(float3(cos(heronC), sin(heronC), 0.0), float3(-sin(heronC), cos(heronC), 0.0), float3(0.0, 0.0, 1.0));
    float3x3 heronR = heronY * heronX * heronZ;
    float heronUp = (heronP.y - heronNeck.z) * 4.2;
    heronP.xz *= 1.0 + heronBend.w * exp(-heronUp * heronUp);
    float3 heronMiddle = float3(0.0, mix(heronNeck.x, heronNeck.y, 0.35), 0.0);
    _geometry.position.xyz = heronMiddle + heronR * (heronP - heronMiddle) + float3(0.0, heronBend.w * 0.35 * heronW, 0.0);
    _geometry.normal = heronR * _geometry.normal;
    _geometry.tangent.xyz = heronR * _geometry.tangent.xyz;
    """

    /// Cuts feathers and fur out of the leaves they are drawn on.
    private static let cutting = """
    #pragma arguments
    texture2d<float> heronCut;
    #pragma body
    constexpr sampler heronS(filter::linear, mip_filter::linear, address::clamp_to_edge);
    if (heronCut.sample(heronS, _surface.diffuseTexcoord).r < 0.38) { discard_fragment(); }
    """

    /// The browser's film-like colours (ACES), and grey for somebody who can't be reached.
    static func finish(film: Bool) -> String {
        """
        #pragma arguments
        float heronGrey;
        #pragma body
        float3 heronC1 = _output.color.rgb;
        \(film ? """
        heronC1 = float3x3(float3(0.59719, 0.07600, 0.02840), float3(0.35458, 0.90834, 0.13383), float3(0.04823, 0.01566, 0.83777)) * (heronC1 / 0.6);
        heronC1 = (heronC1 * (heronC1 + 0.0245786) - 0.000090537) / (heronC1 * (0.983729 * heronC1 + 0.4329510) + 0.238081);
        heronC1 = clamp(float3x3(float3(1.60475, -0.10208, -0.00327), float3(-0.53108, 1.10813, -0.07276), float3(-0.07367, -0.00605, 1.07602)) * heronC1, 0.0, 1.0);
        """ : "")
        _output.color.rgb = mix(heronC1, float3(dot(heronC1, float3(0.2126, 0.7152, 0.0722))) * 0.9, heronGrey);
        """
    }

    static func material(_ name: String, bends: Bool, film: Bool, cuts: Bool) -> SCNMaterial {
        let kind = kinds[name] ?? Kind(), m = SCNMaterial()
        m.name = name
        m.lightingModel = kind.lit ? .physicallyBased : .constant
        m.diffuse.contents = kind.map.flatMap(picture) ?? PlatformColor.white
        m.roughness.contents = NSNumber(value: kind.rough)
        m.metalness.contents = NSNumber(value: kind.metal)
        if let normal = kind.normal.flatMap(picture) {
            m.normal.contents = normal
            m.normal.intensity = CGFloat(kind.bump)
        }
        if kind.coat > 0 {
            m.clearCoat.contents = NSNumber(value: kind.coat)
            m.clearCoatRoughness.contents = NSNumber(value: kind.rough < 0.2 ? 0.03 : 0.4)
        }
        for property in [m.diffuse, m.normal] {
            property.wrapS = .repeat
            property.wrapT = .repeat
            property.mipFilter = .linear
            property.maxAnisotropy = 8
        }
        m.isDoubleSided = kind.twoSided
        if kind.opacity < 1 {
            m.transparency = CGFloat(kind.opacity)
            m.writesToDepthBuffer = false
        }
        var steps: [SCNShaderModifierEntryPoint: String] = [.fragment: finish(film: film)]
        if bends { steps[.geometry] = bending }
        if cuts, let alpha = kind.alpha.flatMap(picture) {
            steps[.surface] = cutting
            let cut = SCNMaterialProperty(contents: alpha)
            cut.mipFilter = .linear
            m.setValue(cut, forKey: "heronCut")
        }
        m.shaderModifiers = steps
        m.setValue(NSNumber(value: 0), forKey: "heronGrey")
        return m
    }

    // MARK: Pictures

    private static let addresses: [String: String] =
        (try? JSONDecoder().decode([String: String].self, from: Data(CharacterFiles.pictures.utf8))) ?? [:]
    private static var opened: [String: CGImage] = [:]

    static func picture(_ name: String) -> CGImage? {
        if let known = opened[name] { return known }
        guard let address = addresses[name], let comma = address.firstIndex(of: ","), let data = Data(base64Encoded: String(address[address.index(after: comma)...])),
              let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        opened[name] = image
        return image
    }

    // MARK: The room that shines in eyes and beaks

    /// Three soft lamps in a pale room, as six pictures. The browser builds the same room (`room` in `assets/office/figure.js`).
    static let room: [CGImage] = {
        struct Lamp {
            let at: SIMD3<Float>, light: SIMD3<Float>, across: SIMD3<Float>, up: SIMD3<Float>, out: SIMD3<Float>
            let width: Float, height: Float
            init(_ at: SIMD3<Float>, _ width: Float, _ height: Float, _ color: UInt32, _ strength: Float) {
                self.at = at
                self.width = width
                self.height = height
                light = OfficeColor(color).rgb * strength
                out = simd_normalize(v3(0, 1, 0) - at)
                across = simd_normalize(simd_cross(v3(0, 1, 0), out))
                up = simd_cross(out, across)
            }
        }
        let lamps = [Lamp(v3(4, 5, 5), 4, 4, 0xFFF1DC, 7), Lamp(v3(-6, 3, 1), 2, 5, 0xD7E6F5, 3.4), Lamp(v3(0, 8, -2), 5, 2, 0xFFD7A0, 3.2)]
        func seen(_ d: SIMD3<Float>) -> SIMD3<Float> {
            for lamp in lamps {
                let slope = simd_dot(d, lamp.out)
                guard abs(slope) > 1e-4 else { continue }
                let far = simd_dot(lamp.at, lamp.out) / slope
                guard far > 0 else { continue }
                let spot = d * far - lamp.at
                if abs(simd_dot(spot, lamp.across)) < lamp.width / 2, abs(simd_dot(spot, lamp.up)) < lamp.height / 2 { return lamp.light }
            }
            let t = min(1, max(0, (d.y + 0.5) / 1.2)), k = t * t * (3 - 2 * t)
            return v3(0.34, 0.26, 0.18) + (v3(0.78, 0.70, 0.58) - v3(0.34, 0.26, 0.18)) * k
        }
        let side = 64
        func face(_ direction: (Float, Float) -> SIMD3<Float>) -> CGImage? {
            var bytes: [UInt8] = []
            for y in 0..<side {
                for x in 0..<side {
                    let u: Float = (Float(x) + 0.5) / Float(side) * 2 - 1, v: Float = 1 - (Float(y) + 0.5) / Float(side) * 2
                    let light = seen(simd_normalize(direction(u, v))) / brightest
                    for part in [light.x, light.y, light.z] {
                        let shown: Float = part <= 0.0031308 ? part * 12.92 : 1.055 * pow(part, 1 / 2.4) - 0.055
                        bytes.append(UInt8(min(255, max(0, shown * 255))))
                    }
                    bytes.append(255)
                }
            }
            guard let data = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        return [face { v3(1, $1, -$0) }, face { v3(-1, $1, $0) }, face { v3($0, 1, -$1) }, face { v3($0, -1, $1) }, face { v3($0, $1, 1) }, face { v3(-$0, $1, -1) }].compactMap { $0 }
    }()
    private nonisolated static let brightest: Float = 7

    /// Lets a scene's characters shine. Only their own surfaces take this light, so a room around them stays as it was.
    /// In a 3D place they shine with that place's `light` instead of the studio's.
    static func light(_ scene: SCNScene, place: PlaceScenery.Light? = nil) {
        if let place {
            scene.lightingEnvironment.contents = place.environment
            scene.lightingEnvironment.intensity = place.environmentStrength
            return
        }
        guard room.count == 6 else { return }
        scene.lightingEnvironment.contents = room
        scene.lightingEnvironment.intensity = CGFloat(brightest * 0.62)
    }
}
