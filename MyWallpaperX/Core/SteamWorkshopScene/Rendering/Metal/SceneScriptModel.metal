#include <metal_stdlib>
using namespace metal;

struct SceneScriptModelVarying {
    float4 position [[position]];
    float4 color;
    float2 uv;
};

vertex SceneScriptModelVarying sceneScriptModelVertex(
    uint vertexID [[vertex_id]],
    const device float *vertices [[buffer(0)]],
    constant float4x4 &mvp [[buffer(1)]],
    constant uint2 &layout [[buffer(2)]]
) {
    const device float *v = vertices + vertexID * layout.x;
    float4 color = 1;
    if (layout.y && layout.x != 8) {
        const device float *c = v + layout.x - 4;
        color = float4(c[0], c[1], c[2], c[3]);
    }
    return {mvp * float4(v[0], v[1], v[2], 1), color, layout.x == 7 ? float2(0) : float2(v[6], v[7])};
}

fragment float4 sceneScriptModelFragment(
    SceneScriptModelVarying input [[stage_in]],
    constant float4 &tint [[buffer(0)]],
    texture2d<float> albedo [[texture(0)]]
) {
    constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
    float4 color = input.color * tint;
    return is_null_texture(albedo) ? color : albedo.sample(linearSampler, input.uv) * color;
}
