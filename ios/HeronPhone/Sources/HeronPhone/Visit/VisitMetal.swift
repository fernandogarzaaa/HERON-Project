import Foundation

/// Custom Metal surface shaders, compiled at runtime with `MTLDevice.makeLibrary(source:)`.
/// RealityKit reads the `[[visible]]` entry points; tests only check that the source is whole.
public enum VisitMetal {
    public static let frostName = "heronFrostedGlass"
    public static let aluminumName = "heronAnodizedAluminum"
    public static let woodName = "heronWarmWood"
    public static let ceramicName = "heronCeramic"
    public static let shadowName = "heronContactShadow"

    public static let names = [frostName, aluminumName, woodName, ceramicName, shadowName]

    /// One library: studio PBR surfaces and a soft contact shadow.
    public static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct HeronSurface {
        float3 base;
        float roughness;
        float metallic;
        float opacity;
        float clearcoat;
    };

    inline float heronHash(float2 p) {
        return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
    }

    inline float heronNoise(float2 p) {
        float2 i = floor(p), f = fract(p);
        float a = heronHash(i), b = heronHash(i + float2(1, 0));
        float c = heronHash(i + float2(0, 1)), d = heronHash(i + float2(1, 1));
        float2 u = f * f * (3.0 - 2.0 * f);
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    /// Frosted glass: high clearcoat, broken roughness, low opacity.
    [[visible]]
    void heronFrostedGlass(float3 world, thread float3 &base, thread float &roughness, thread float &metallic, thread float &opacity, thread float &clearcoat) {
        float frost = heronNoise(world.xz * 18.0) * 0.12;
        base = float3(0.86, 0.91, 0.95);
        roughness = 0.10 + frost;
        metallic = 0.02;
        opacity = 0.30;
        clearcoat = 0.92;
    }

    /// Anodized aluminum: metal, tight highlight, faint grain.
    [[visible]]
    void heronAnodizedAluminum(float3 world, thread float3 &base, thread float &roughness, thread float &metallic, thread float &opacity, thread float &clearcoat) {
        float grain = heronNoise(world.xy * 42.0) * 0.04;
        base = float3(0.62, 0.65, 0.68);
        roughness = 0.26 + grain;
        metallic = 0.94;
        opacity = 1.0;
        clearcoat = 0.38;
    }

    /// Warm architectural wood: long grain, satin roughness.
    [[visible]]
    void heronWarmWood(float3 world, thread float3 &base, thread float &roughness, thread float &metallic, thread float &opacity, thread float &clearcoat) {
        float grain = heronNoise(float2(world.x * 2.4, world.z * 28.0));
        base = mix(float3(0.55, 0.38, 0.24), float3(0.72, 0.54, 0.34), grain);
        roughness = 0.52 + grain * 0.08;
        metallic = 0.0;
        opacity = 1.0;
        clearcoat = 0.12;
    }

    /// Ceramic: low roughness, soft clearcoat, almost no metal.
    [[visible]]
    void heronCeramic(float3 world, thread float3 &base, thread float &roughness, thread float &metallic, thread float &opacity, thread float &clearcoat) {
        float glaze = heronNoise(world.xz * 6.0) * 0.03;
        base = float3(0.91, 0.89, 0.85);
        roughness = 0.18 + glaze;
        metallic = 0.0;
        opacity = 1.0;
        clearcoat = 0.62;
    }

    /// Soft contact shadow: darker toward the feet, gone at the edge.
    [[visible]]
    void heronContactShadow(float2 uv, thread float &opacity) {
        float2 p = uv * 2.0 - 1.0;
        float d = length(p);
        opacity = saturate(1.0 - smoothstep(0.15, 1.0, d)) * 0.38;
    }
    """

    public static var isWhole: Bool {
        names.allSatisfy { source.contains($0) } && source.contains("[[visible]]")
    }
}
