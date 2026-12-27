import Foundation

/// Custom Metal surface shaders, compiled at runtime with `MTLDevice.makeLibrary(source:)`.
/// RealityKit reads the `[[visible]]` entry points; tests only check that the source is whole.
public enum VisitMetal {
    public static let frostName = "heronFrostedGlass"
    public static let aluminumName = "heronAnodizedAluminum"
    public static let woodName = "heronWarmWood"
    public static let ceramicName = "heronCeramic"
    public static let shadowName = "heronContactShadow"
    public static let postName = "heronVisitPost"
    public static let featherName = "heronDreamWorksFeather"

    public static let names = [frostName, aluminumName, woodName, ceramicName, shadowName, postName, featherName]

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

    /// Warm golden Fresnel rim: brighter at grazing angles, like Octane feature-film wrap.
    inline float heronFresnelRim(float3 normal, float3 view, float power) {
        float ndotv = saturate(dot(normalize(normal), normalize(view)));
        return pow(1.0 - ndotv, power);
    }

    /// Soft subsurface feather warmth: cream light bleeds through thin plumage.
    inline float3 heronFeatherWarmth(float3 base, float wrap) {
        float3 cream = float3(1.0, 0.86, 0.62);
        return mix(base, base * cream, saturate(wrap) * 0.35);
    }

    /// DreamWorks feather: satin plumage, golden rim, and a little subsurface warmth.
    [[visible]]
    void heronDreamWorksFeather(float3 world, thread float3 &base, thread float &roughness, thread float &metallic, thread float &opacity, thread float &clearcoat) {
        float nap = heronNoise(world.xy * 22.0) * 0.06;
        float3 slate = float3(0.36, 0.44, 0.53);
        float3 warm = heronFeatherWarmth(slate, 0.55 + nap);
        float rim = heronFresnelRim(float3(0.0, 0.2, 1.0), float3(0.15, 0.35, 1.0), 2.4);
        base = mix(warm, float3(1.0, 0.84, 0.48), rim * 0.28);
        roughness = 0.58 + nap;
        metallic = 0.0;
        opacity = 1.0;
        clearcoat = 0.10;
    }

    /// Soft contact shadow: darker toward the feet, gone at the edge.
    [[visible]]
    void heronContactShadow(float2 uv, thread float &opacity) {
        float2 p = uv * 2.0 - 1.0;
        float d = length(p);
        opacity = saturate(1.0 - smoothstep(0.15, 1.0, d)) * 0.38;
    }

    inline float3 heronACES(float3 x) {
        const float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
        return saturate((x * (a * x + b)) / (x * (c * x + d) + e));
    }

    /// Warm golden-hour bloom, ACES filmic tonemap, and a gentle vignette. Reads the RealityKit frame and writes the display target.
    kernel void heronVisitPost(texture2d<float, access::read> source [[texture(0)]],
                               texture2d<float, access::write> target [[texture(1)]],
                               uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= target.get_width() || gid.y >= target.get_height()) return;
        uint2 srcSize = uint2(source.get_width(), source.get_height());
        uint2 src = uint2(min(gid.x * srcSize.x / max(target.get_width(), 1u), srcSize.x - 1),
                          min(gid.y * srcSize.y / max(target.get_height(), 1u), srcSize.y - 1));
        float3 color = source.read(src).rgb;
        float3 bloom = float3(0.0);
        float weight = 0.0;
        for (int y = -3; y <= 3; y++) {
            for (int x = -3; x <= 3; x++) {
                uint2 p = uint2(clamp(int(src.x) + x, 0, int(srcSize.x) - 1),
                                clamp(int(src.y) + y, 0, int(srcSize.y) - 1));
                float3 s = source.read(p).rgb;
                float luma = dot(s, float3(0.2126, 0.7152, 0.0722));
                float bright = smoothstep(0.72, 1.15, luma);
                float w = exp(-0.35 * float(x * x + y * y));
                bloom += s * bright * w;
                weight += w;
            }
        }
        bloom /= max(weight, 0.001);
        color += bloom * 0.32;
        color = heronACES(color * 1.02);
        float2 uv = (float2(gid) + 0.5) / float2(target.get_width(), target.get_height());
        float2 vc = uv * 2.0 - 1.0;
        float vig = saturate(1.0 - dot(vc, vc) * 0.12);
        color *= vig;
        color = mix(color, color * float3(1.06, 1.01, 0.92), 0.22);
        target.write(float4(color, 1.0), gid);
    }
    """

    public static var isWhole: Bool {
        names.allSatisfy { source.contains($0) } && source.contains("[[visible]]") && source.contains("kernel void heronVisitPost") && source.contains("heronFresnelRim") && source.contains("heronFeatherWarmth")
    }
}
