#include <metal_stdlib>
using namespace metal;

struct SceneScriptModelVertex {
    packed_float3 position;
    packed_float4 color;
};

struct SceneScriptModelVarying {
    float4 position [[position]];
    float4 color;
};

vertex SceneScriptModelVarying sceneScriptModelVertex(
    uint vertexID [[vertex_id]],
    const device SceneScriptModelVertex *vertices [[buffer(0)]],
    constant float4x4 &mvp [[buffer(1)]]
) {
    const device SceneScriptModelVertex &value = vertices[vertexID];
    return {mvp * float4(float3(value.position), 1), float4(value.color)};
}

fragment float4 sceneScriptModelFragment(
    SceneScriptModelVarying input [[stage_in]],
    constant float4 &tint [[buffer(0)]]
) {
    return input.color * tint;
}
