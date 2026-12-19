#include <metal_stdlib>
#include "SceneDistanceFog.metalh"
using namespace metal;

constant bool weightsSourceAlpha [[function_constant(0)]];
constant bool discardsEmptyDepthWrites [[function_constant(1)]];
constant bool overwritesStraightRGB [[function_constant(2)]];

// Fixed product shader for the sole image/source compositor. The Swift mirror
// is SceneLayerFragmentUniforms in SceneMetalPipeline.swift.
struct SceneImageLayerQuadVertex {
    float2 position;
    float2 texcoord;
    float vertexCoverage;
    float modelZ;
};

struct SceneImageLayerVaryings {
    float4 position [[position]];
    float2 texcoord;
    float vertexCoverage;
    float2 modelPosition;
    float modelZ;
};

struct SceneImageLayerFragmentUniforms {
    float time;
    float alpha;
    uint dependencyBlendMode;
    uint usesDependencyBlend;
    float2 cursorUV;  // Reserved; authored shaders receive their own pointer uniforms.
    uint2 sourceSampling;
    float4 tint;
    float4 textureFrame0;
    float4 textureFrame1;
    SceneImageDistanceFogUniforms distanceFog;
    float4x4 sourceCaptureProjection;
};

static float2 sceneImageLayerTextureFrameUV(
    float2 uv,
    constant SceneImageLayerFragmentUniforms &uniforms
) {
    return uniforms.textureFrame0.xy
        + uv.x * uniforms.textureFrame0.zw
        + uv.y * uniforms.textureFrame1.xy;
}

static float2 sceneImageLayerProjectedUV(float4 clip) {
    return clip.xy / clip.w * float2(0.5, -0.5) + 0.5;
}

// Preserve ordinary arithmetic, but do not let intermediate overflow or
// underflow erase a finite HDR contribution after opacity/coverage. Unlike the lit storage
// calculation this product is signed and has no radiance clamp.
static float4 sceneImageLayerModulation(float4 color, float4 sourceCoverage,
    float4 tint, float alpha, float vertexCoverage, float clipCoverage,
    bool preservesStraightRGB) {
    const float4 alphaFactors = preservesStraightRGB ? float4(1, 1, 1, alpha) : float4(alpha);
    const float4 vertexFactors = preservesStraightRGB ? float4(1, 1, 1, vertexCoverage) : float4(vertexCoverage);
    const float4 clipFactors = preservesStraightRGB ? float4(1, 1, 1, clipCoverage) : float4(clipCoverage);
    float4 result = color * sourceCoverage * tint * alphaFactors * vertexFactors * clipFactors;
    for (uint channel = 0; channel < 4; ++channel) {
        if (isfinite(result[channel]) && (result[channel] != 0.0
            || color[channel] == 0.0 || sourceCoverage[channel] == 0.0
            || tint[channel] == 0.0 || alphaFactors[channel] == 0.0
            || vertexFactors[channel] == 0.0 || clipFactors[channel] == 0.0)) continue;
        const float factors[6] = {color[channel], sourceCoverage[channel],
            tint[channel], alphaFactors[channel], vertexFactors[channel], clipFactors[channel]};
        float mantissa = 1.0;
        int exponent = 0;
        bool finiteInputs = true;
        for (uint index = 0; index < 6; ++index) {
            if (!isfinite(factors[index])) {
                finiteInputs = false;
                break;
            }
            int componentExponent;
            mantissa *= frexp(factors[index], componentExponent);
            exponent += componentExponent;
        }
        if (finiteInputs) result[channel] = ldexp(mantissa, exponent);
    }
    return result;
}

static float4 sceneImageLayerSample(texture2d<float> texture, float2 uv, uint mode) {
    constexpr sampler linearClamp(min_filter::linear, mag_filter::linear, mip_filter::linear, address::clamp_to_edge);
    constexpr sampler linearRepeat(min_filter::linear, mag_filter::linear, mip_filter::linear, address::repeat);
    constexpr sampler nearestClamp(min_filter::nearest, mag_filter::nearest, mip_filter::nearest, address::clamp_to_edge);
    constexpr sampler nearestRepeat(min_filter::nearest, mag_filter::nearest, mip_filter::nearest, address::repeat);
    switch (mode) {
    case 1u: return texture.sample(linearRepeat, uv);
    case 2u: return texture.sample(nearestClamp, uv);
    case 3u: return texture.sample(nearestRepeat, uv);
    default: return texture.sample(linearClamp, uv);
    }
}

static float4 sceneImageLayerCompose(
    SceneImageLayerVaryings input, float4 color,
    texture2d<float> dependencyTexture, texture2d<float> clipMask,
    constant SceneImageLayerFragmentUniforms &uniforms, float4 clipTransform,
    bool reflecting = false, float3 reflectionContribution = float3(0.0), bool associated = false
) {
    constexpr sampler linearClampSampler(min_filter::linear, mag_filter::linear, mip_filter::linear,
                                         address::clamp_to_edge);
    constexpr sampler linearClipSampler(filter::linear, address::clamp_to_zero);
    const float clipCoverage = clipTransform.z == 0.0 ? 1.0
        : clipMask.sample(linearClipSampler, input.modelPosition * clipTransform.zw + clipTransform.xy).r;
    if (is_function_constant_defined(overwritesStraightRGB) && overwritesStraightRGB) {
        return float4(color.rgb * uniforms.tint.rgb, 0.0);
    }

    if (uniforms.usesDependencyBlend != 0u) {
        const float3 target = dependencyTexture.sample(
            linearClampSampler,
            clamp(input.texcoord, 0.0, 1.0)
        ).rgb;
        if (uniforms.dependencyBlendMode == 0u) {
            color.rgb = mix(color.rgb, target, color.a);
        } else if (uniforms.dependencyBlendMode == 5u) {
            color.rgb = min(color.rgb, target);
        }
    }

    // Storage representation and additive weighting are separate boundaries.
    // Association happens here for a straight final draw; source capture
    // keeps straight RGB and applies opacity only to coverage. True PMA
    // producers already carried their authored coverage into RGB.
    if (!associated && (uniforms.sourceSampling.y & 3u) == 1u) color.rgb *= color.a;

    if (reflecting) color.rgb += reflectionContribution;

    // Keep layer opacity linear: source coverage belongs to the authored
    // effect output, while uniforms.alpha belongs to the final layer.
    const float4 sourceCoverage =
        is_function_constant_defined(weightsSourceAlpha) && weightsSourceAlpha
        ? float4(color.aaa, 1.0) : float4(1.0);
    float4 result = sceneImageLayerModulation(color, sourceCoverage, uniforms.tint,
        uniforms.alpha, input.vertexCoverage, clipCoverage, (uniforms.sourceSampling.y & 2u) != 0u);
    result.rgb = sceneImageDistanceFog(result.rgb, input.modelPosition,
        uniforms.distanceFog, result.a * sourceCoverage.x);
    if ((uniforms.sourceSampling.y & 4u) != 0u) {
        const float4 prefixClip = uniforms.sourceCaptureProjection
            * float4(input.modelPosition, 0.0, 1.0);
        const float2 prefixUV = sceneImageLayerProjectedUV(prefixClip);
        result.rgb += dependencyTexture.sample(linearClampSampler, prefixUV).rgb * (1.0 - result.a);
        // The captured alpha blends the glyph's own coverage over transparent alpha.
        result.a *= result.a;
    }
    if (is_function_constant_defined(discardsEmptyDepthWrites)
        && discardsEmptyDepthWrites && all(result == float4(0.0))) {
        discard_fragment();
    }
    return result;
}

#ifndef MWX_SCENE_IMAGE_LAYER_FRAGMENT_HELPERS_ONLY
vertex SceneImageLayerVaryings sceneImageLayerVert(
    uint vertexID [[vertex_id]],
    constant SceneImageLayerQuadVertex *vertices [[buffer(0)]],
    constant float4x4 &modelViewProjection [[buffer(1)]]
) {
    SceneImageLayerVaryings result;
    result.position = modelViewProjection
        * float4(vertices[vertexID].position, 0.0, 1.0);
    result.texcoord = vertices[vertexID].texcoord;
    result.vertexCoverage = vertices[vertexID].vertexCoverage;
    result.modelPosition = vertices[vertexID].position;
    result.modelZ = 0.0;
    return result;
}

fragment float4 sceneMainColorSeed(
    float4 position [[position]],
    texture2d<float, access::read> prefix [[texture(0)]],
    constant uint2 &origin [[buffer(0)]]
) {
    return prefix.read(uint2(position.xy) + origin);
}

// Grow each screen axis independently, limiting the reach on steeply folded triangles.
static float2 sceneMeshSampleOffset(float2 axis, float2 extent) {
    const float span = length(axis * extent);
    return axis * min(0.25 * saturate(span - 1.0), 1.0 / max(span, 1.0));
}

fragment float4 sceneImageLayerFrag(
    SceneImageLayerVaryings input [[stage_in]],
    texture2d<float> sourceTexture [[texture(0)]],
    texture2d<float> dependencyTexture [[texture(1)]],
    texture2d<float> clipMask [[texture(2)]],
    constant SceneImageLayerFragmentUniforms &uniforms [[buffer(0)]],
    constant float4 &clipTransform [[buffer(1)]]
) {
    float2 sourceUV;
    if ((uniforms.sourceSampling.y & 8u) != 0u) {
        const float4 clip = uniforms.sourceCaptureProjection * float4(input.modelPosition, 0, 1);
        if (clip.w <= 0.0) return float4(0.0);
        sourceUV = sceneImageLayerProjectedUV(clip);
    } else {
        sourceUV = sceneImageLayerTextureFrameUV(clamp(input.texcoord, 0.0, 1.0), uniforms);
    }
    if (uniforms.sourceSampling.x == 4u) {
        const float2 size(sourceTexture.get_width(), sourceTexture.get_height());
        const float2 dx = sceneMeshSampleOffset(dfdx(input.texcoord), size);
        const float2 dy = sceneMeshSampleOffset(dfdy(input.texcoord), size);
        constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
        const bool shrinkX = any(dx != 0.0), shrinkY = any(dy != 0.0);
        const uint count = shrinkX && shrinkY ? 4u : (shrinkX || shrinkY ? 2u : 1u);
        float4 sum = 0.0;
        for (uint i = 0; i < count; ++i) {
            const float2 offset = i < 2u ? dx + dy : dx - dy;
            const float2 uv = (i & 1u) ? sourceUV - offset : sourceUV + offset;
            float4 tap = sourceTexture.sample(linearClamp, uv, level(0));
            if (uniforms.sourceSampling.y == 1u) tap.rgb *= tap.a;
            sum += tap / float(count);
        }
        return sceneImageLayerCompose(input, sum, dependencyTexture, clipMask, uniforms,
                                      clipTransform, false, float3(0.0), true);
    }
    const float4 color = sceneImageLayerSample(sourceTexture, sourceUV, uniforms.sourceSampling.x);
    return sceneImageLayerCompose(input, color, dependencyTexture, clipMask, uniforms, clipTransform);
}
#endif
