import SceneKit

@MainActor
struct CompanionPalette {
    let body: CompanionBody
    let look: AgentLook
    let film: Bool
    /// For several at once and small sizes.
    var light = false

    func apply(to material: SCNMaterial, accessory: CompanionAccessory? = nil, tiled: Bool = false) {
        let name = material.name ?? ""
        let role = accessory == nil ? body.colorRole(name) : accessory?.colorRole(name)
        var steps = material.shaderModifiers ?? [:]
        steps[.fragment] = CharacterSurface.finish(film: film)
        let dye = role.flatMap { body.dye($0, look: look, accessory: accessory) }
        if dye != nil { steps[.surface] = role == .skin ? Self.tone : Self.dye }
        for property in [material.diffuse, material.normal] {
            if light { property.contents = CompanionPictures.small(property.contents, color: property === material.diffuse) }
            if accessory != nil || tiled {
                property.wrapS = .repeat
                property.wrapT = .repeat
            }
            property.mipFilter = .linear
            property.maxAnisotropy = 4
        }
        material.shaderModifiers = steps
        material.setValue(NSNumber(value: 0), forKey: "heronGrey")
        if let dye { material.setValue(NSValue(scnVector4: SCNVector4(dye.x, dye.y, dye.z, dye.w)), forKey: "heronDye") }
    }

    /// Skin keeps less of the sculpture's shading, so light tones stay clean instead of going grey.
    private static let tone = dye.replacingOccurrences(of: "clamp(heronLuma / heronDye.w, 0.07, 2.4)", with: "clamp(pow(heronLuma / heronDye.w, 0.5) * 0.92, 0.32, 1.0)")

    private static let dye = """
    #pragma arguments
    float4 heronDye;
    #pragma body
    float heronLuma = dot(_surface.diffuse.rgb, float3(0.2126, 0.7152, 0.0722));
    float heronValue = clamp(heronLuma / heronDye.w, 0.07, 2.4);
    _surface.diffuse.rgb = clamp(heronValue * heronDye.xyz, 0.0, 1.0);
    """
}
