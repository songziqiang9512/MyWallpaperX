#define MWX_SCENE_IMAGE_LAYER_FRAGMENT_HELPERS_ONLY
#include "SceneImageLayer.metal"
#include "SceneSurfaceResponse.metalh"

struct ScenePuppetReflectionUniforms {
    float4x4 model;
    float4x4 viewProjection;
    float4 normalAxis;
    float4 view;
    float4 normalFrame0;
    float4 normalFrame1;
    float4 mapFrame0;
    float4 mapFrame1;
    float4 material;
    uint4 sampling;
};

static float3 scenePuppetReflection(
    SceneImageLayerVaryings input, float4 color,
    constant ScenePuppetReflectionUniforms &payload,
    texture2d<float> normalTexture, texture2d<float> mapTexture, texture2d<float> environment
) {
    const float3 world = (payload.model * float4(input.modelPosition, 0.0, 1.0)).xyz;
    const float2 uv = input.texcoord;
    const float2 dx = dfdx(uv), dy = dfdy(uv);
    const float3 px = dfdx(world), py = dfdy(world);
    const float area = dx.x * dy.y - dx.y * dy.x;
    const float orientation = area < 0.0 ? -1.0 : 1.0;
    const float3 tangent = orientation * (px * dy.y - py * dx.y);
    const float3 up = orientation * (px * dy.x - py * dx.x);
    const float3 n = payload.normalAxis.xyz;
    const float3 across = cross(n, tangent);
    const float2 logicalUV = clamp(uv, 0.0, 1.0);
    const float2 normalUV = payload.normalFrame0.xy + logicalUV.x * payload.normalFrame0.zw
        + logicalUV.y * payload.normalFrame1.xy;
    const float3 encoded = sceneImageLayerSample(normalTexture, normalUV, payload.sampling.x).xyz;
    float3 localNormal = encoded * 2.0 - 1.0;
    if (payload.sampling.y != 0u) {
        const float2 xy = payload.sampling.y == 1u ? localNormal.xy : encoded.xy;
        localNormal = float3(xy, sqrt(max(0.0, 1.0 - dot(xy, xy))));
    }
    float3 material = float3(payload.material.xy, 1.0);
    if (payload.sampling.w != 0u) {
        const float2 mapUV = payload.mapFrame0.xy + logicalUV.x * payload.mapFrame0.zw
            + logicalUV.y * payload.mapFrame1.xy;
        const float3 map = sceneImageLayerSample(mapTexture, mapUV, payload.sampling.z).xyz;
        if ((payload.sampling.w & 1u) != 0u) material.x = map.r;
        if ((payload.sampling.w & 2u) != 0u) material.y = map.g;
        if ((payload.sampling.w & 4u) != 0u) material.z = map.b;
    }
    if (!(color.a > 0.0 && abs(area) > 0.0 && dot(tangent, tangent) > 0.0
          && dot(across, across) > 0.0 && dot(localNormal, localNormal) > 0.0)) return float3(0.0);
    const float3 bitangent = normalize(across) * (dot(across, up) < 0.0 ? -1.0 : 1.0);
    const float3 normal = normalize(localNormal.x * normalize(tangent)
        + localNormal.y * bitangent + localNormal.z * n);
    constexpr sampler reflectionSampler(min_filter::linear, mag_filter::linear,
                                        mip_filter::linear, address::clamp_to_edge);
    const SceneImageEnvironmentResponse response = sceneImageEnvironmentResponse(
        environment, reflectionSampler, payload.viewProjection, world,
        normal, payload.view.xyz, payload.material.w, material.y, color.rgb / color.a, material.x);
    return response.color * response.fresnel * (payload.material.z * material.z * color.a);
}

fragment float4 scenePuppetReflectionFrag(
    SceneImageLayerVaryings input [[stage_in]],
    texture2d<float> source [[texture(0)]],
    texture2d<float> clipMask [[texture(2)]],
    texture2d<float> normalMap [[texture(3)]],
    texture2d<float> materialMap [[texture(4)]],
    texture2d<float> environment [[texture(5)]],
    constant SceneImageLayerFragmentUniforms &uniforms [[buffer(0)]],
    constant float4 &clipTransform [[buffer(1)]],
    constant ScenePuppetReflectionUniforms &reflection [[buffer(2)]]
) {
    const float2 uv = sceneImageLayerTextureFrameUV(clamp(input.texcoord, 0.0, 1.0), uniforms);
    const float4 color = sceneImageLayerSample(source, uv, uniforms.sourceSampling.x);
    float4 associated = color;
    if ((uniforms.sourceSampling.y & 3u) == 1u) associated.rgb *= color.a;
    const float3 contribution = scenePuppetReflection(input, associated, reflection,
        normalMap, materialMap, environment);
    return sceneImageLayerCompose(input, color, source, clipMask, uniforms, clipTransform, true, contribution);
}

vertex SceneImageLayerVaryings scenePuppetAtlasReflectionVert(
    uint vertexID [[vertex_id]],
    constant SceneImageLayerQuadVertex *vertices [[buffer(0)]]
) {
    const SceneImageLayerQuadVertex v = vertices[vertexID];
    SceneImageLayerVaryings result;
    // Logical UV places the reflection in the atlas; the pose still locates the receiver.
    result.position = float4(v.texcoord * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
    result.texcoord = v.texcoord;
    result.vertexCoverage = 1.0;
    result.modelPosition = v.position;
    result.modelZ = v.modelZ;
    return result;
}

fragment float4 scenePuppetAtlasReflectionFrag(
    SceneImageLayerVaryings input [[stage_in]],
    texture2d<float> source [[texture(0)]],
    texture2d<float> normalMap [[texture(3)]],
    texture2d<float> materialMap [[texture(4)]],
    texture2d<float> environment [[texture(5)]],
    constant SceneImageLayerFragmentUniforms &uniforms [[buffer(0)]],
    constant ScenePuppetReflectionUniforms &reflection [[buffer(2)]]
) {
    const float2 uv = sceneImageLayerTextureFrameUV(clamp(input.texcoord, 0.0, 1.0), uniforms);
    float4 associated = sceneImageLayerSample(source, uv, uniforms.sourceSampling.x);
    if ((uniforms.sourceSampling.y & 1u) != 0u) associated.rgb *= associated.a;
    float3 contribution = scenePuppetReflection(input, associated, reflection,
        normalMap, materialMap, environment);
    if ((uniforms.sourceSampling.y & 2u) == 0u) {
        contribution *= uniforms.alpha;
    } else if (associated.a > 0.0) {
        contribution /= associated.a;
    }
    return float4(contribution * uniforms.tint.rgb, 0.0);
}
