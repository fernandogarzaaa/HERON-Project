import Foundation

/// Custom Metal surface shaders, compiled at runtime with `MTLDevice.makeLibrary(source:)`.
public enum VisitMetal {
    public static let frostName = "heronFrostedGlass"
    public static let aluminumName = "heronAnodizedAluminum"
    public static let woodName = "heronWarmWood"
    public static let ceramicName = "heronCeramic"
    public static let shadowName = "heronContactShadow"
    public static let postName = "heronVisitPost"

    public static let names = [frostName, aluminumName, woodName, ceramicName, shadowName, postName]

    private static let postTile = 16

    public static func postThreadgroupSide(maxThreads: Int) -> Int {
        var side = postTile
        while side > 1 && side * side > maxThreads { side /= 2 }
        return side
    }

    /// One library: studio PBR surfaces and a soft contact shadow.
    public static let source = """
    #include <metal_stdlib>
    using namespace metal;

    #if __has_include(<RealityKit/RealityKit.h>)
    #include <RealityKit/RealityKit.h>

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

    [[visible]]
    void heronFrostedGlass(realitykit::surface_parameters params) {
        float frost = heronNoise(params.geometry().world_position().xz * 18.0) * 0.12;
        auto surface = params.surface();
        surface.set_base_color(half3(params.material_constants().base_color_tint()));
        surface.set_roughness(half(params.material_constants().roughness_scale() + frost));
        surface.set_metallic(half(params.material_constants().metallic_scale()));
        surface.set_opacity(half(0.28));
        surface.set_clearcoat(half(0.90));
    }

    [[visible]]
    void heronAnodizedAluminum(realitykit::surface_parameters params) {
        float grain = heronNoise(params.geometry().world_position().xy * 42.0) * 0.04;
        auto surface = params.surface();
        surface.set_base_color(half3(params.material_constants().base_color_tint()));
        surface.set_roughness(half(params.material_constants().roughness_scale() + grain));
        surface.set_metallic(half(params.material_constants().metallic_scale()));
        surface.set_clearcoat(half(0.40));
    }

    [[visible]]
    void heronWarmWood(realitykit::surface_parameters params) {
        float3 world = params.geometry().world_position();
        float grain = heronNoise(float2(world.x * 2.4, world.z * 28.0));
        auto surface = params.surface();
        surface.set_base_color(half3(mix(float3(0.55, 0.38, 0.24), float3(0.72, 0.54, 0.34), grain)));
        surface.set_roughness(half(0.52 + grain * 0.08));
        surface.set_clearcoat(half(0.12));
    }

    [[visible]]
    void heronCeramic(realitykit::surface_parameters params) {
        float glaze = heronNoise(params.geometry().world_position().xz * 6.0) * 0.03;
        auto surface = params.surface();
        surface.set_base_color(half3(0.91, 0.89, 0.85));
        surface.set_roughness(half(0.18 + glaze));
        surface.set_clearcoat(half(0.62));
    }

    [[visible]]
    void heronContactShadow(realitykit::surface_parameters params) {
        float2 p = params.geometry().uv0() * 2.0 - 1.0;
        auto surface = params.surface();
        surface.set_base_color(half3(0.0));
        surface.set_opacity(half((1.0 - smoothstep(0.12, 0.85, length(p))) * 0.38));
    }
    #endif

    inline float3 heronShoulder(float3 rgb) {
        const float knee = 0.82f;
        float3 excess = max(rgb - knee, 0.0f);
        return min(rgb, knee) + excess / (1.0f + excess / (1.0f - knee));
    }

    inline float3 heronHighlights(float3 rgb) {
        float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
        return rgb * smoothstep(0.72, 1.15, luma);
    }

    inline float3 heronBloomLine(threadgroup const float3 *p, uint stride) {
        const float w1 = exp(-0.35f), w2 = exp(-1.40f), w3 = exp(-3.15f);
        float3 sum = p[3 * stride] + w1 * (p[2 * stride] + p[4 * stride])
                   + w2 * (p[stride] + p[5 * stride]) + w3 * (p[0] + p[6 * stride]);
        return sum / (1.0f + 2.0f * (w1 + w2 + w3));
    }

    /// Warm golden-hour bloom, ACES filmic tonemap, and a gentle vignette. Reads the RealityKit frame and writes the display target.
    kernel void heronVisitPost(texture2d<float, access::read> source [[texture(0)]],
                               texture2d<float, access::write> target [[texture(1)]],
                               uint2 gid [[thread_position_in_grid]],
                               uint2 tid [[thread_position_in_threadgroup]],
                               uint2 groupSize [[threads_per_threadgroup]]) {
        constexpr uint side = \(postTile);
        constexpr int radius = 3;
        constexpr uint span = side + 2 * radius;
        threadgroup float3 highlights[span * span];
        threadgroup float3 rows[span * side];
        uint2 srcSize = uint2(source.get_width(), source.get_height());
        uint2 dstSize = uint2(target.get_width(), target.get_height());
        uint2 src = gid;
        float3 bloom = float3(0.0);
        if (all(srcSize == dstSize) && all(groupSize == uint2(side))) {
            int2 origin = int2(gid - tid) - radius;
            for (uint i = tid.y * side + tid.x; i < span * span; i += side * side) {
                int2 p = origin + int2(i % span, i / span);
                uint2 samplePos = uint2(clamp(p, int2(0), int2(srcSize) - 1));
                highlights[i] = heronHighlights(source.read(samplePos).rgb);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            for (uint y = tid.y; y < span; y += side) {
                rows[y * side + tid.x] = heronBloomLine(highlights + y * span + tid.x, 1);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            // Padded threads must help their neighbours through both barriers.
            if (any(gid >= dstSize)) return;
            bloom = heronBloomLine(rows + tid.y * side + tid.x, side);
        } else {
            if (any(gid >= dstSize)) return;
            src = gid * srcSize / dstSize;
            float weight = 0.0;
            for (int y = -radius; y <= radius; y++) {
                for (int x = -radius; x <= radius; x++) {
                    uint2 p = uint2(clamp(int2(src) + int2(x, y), int2(0), int2(srcSize) - 1));
                    float w = exp(-0.35 * float(x * x + y * y));
                    bloom += heronHighlights(source.read(p).rgb) * w;
                    weight += w;
                }
            }
            bloom /= weight;
        }
        float3 color = source.read(src).rgb;
        color = heronShoulder(color + bloom * 0.12f);
        float2 uv = (float2(gid) + 0.5) / float2(target.get_width(), target.get_height());
        float2 vc = uv * 2.0 - 1.0;
        float vig = saturate(1.0 - dot(vc, vc) * 0.05);
        color *= vig;
        color = mix(color, color * float3(1.06, 1.01, 0.92), 0.08);
        target.write(float4(color, 1.0), gid);
    }
    """

    public static var isWhole: Bool {
        names.allSatisfy { source.contains($0) } && source.contains("[[visible]]") && source.contains("kernel void heronVisitPost")
    }
}
