#include <metal_stdlib>
#include "SceneSurfaceResponse.metalh"
using namespace metal;

constant bool litPuppetAtlas [[function_constant(4)]];

// Project-owned bounded direct material response in world space.
// The source fragment preserves premultiplied coverage; this is not PBR parity.

struct SceneImageLayerVaryings {
    float4 position [[position]];
    float2 texcoord;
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
};

// Swift mirror: SceneLitImageLayerLightPayload in
// SceneLitImageLayerPipeline.swift. Fixed four point, spot and directional slots,
// zero-padded per type (the launch light snapshot already admits at most
// SceneLightSnapshot.maximumLightCount lights in authored order).
struct SceneLitImageLayerLightPayload {
    float4 pointPositionRadius0;
    float4 pointPositionRadius1;
    float4 pointPositionRadius2;
    float4 pointPositionRadius3;
    float4 pointColor0;
    float4 pointColor1;
    float4 pointColor2;
    float4 pointColor3;
    float4 spotPositionRadius0;
    float4 spotPositionRadius1;
    float4 spotPositionRadius2;
    float4 spotPositionRadius3;
    float4 spotDirectionCone0;
    float4 spotDirectionCone1;
    float4 spotDirectionCone2;
    float4 spotDirectionCone3;
    float4 spotColorIntensity0;
    float4 spotColorIntensity1;
    float4 spotColorIntensity2;
    float4 spotColorIntensity3;
    float4 spotOuterConeCosines;
    // rgb = ambient, w = hasNormal (0/1)
    float4 ambientHasNormal;
    // xyz = point/spot/directional count, w = prepared LightingV1 family
    float4 lightCounts;
    float4x4 modelMatrix;
    float4x4 normalBasis;
    float4 normalFrame0;
    float4 normalFrame1;
    uint4 normalSamplingEncoding;
    // w selects the SDR screen-tangent reflection response.
    float4 material;
    float4 view;
    float4 mapFrame0;
    float4 mapFrame1;
    uint4 mapSamplingComponents;
    float4 emission;
    float4x4 sceneViewProjection;
    float4 reflection;
    float4 directionalDirectionIntensity0;
    float4 directionalDirectionIntensity1;
    float4 directionalDirectionIntensity2;
    float4 directionalDirectionIntensity3;
    float4 directionalColor0;
    float4 directionalColor1;
    float4 directionalColor2;
    float4 directionalColor3;
    float4 pointFalloffExponents;
    float4 spotFalloffExponents;
};

// Texture-frame affine transform uses the common source uniform ABI.
static float2 sceneLitImageLayerTextureFrameUV(
    float2 uv,
    constant SceneImageLayerFragmentUniforms &uniforms
) {
    return uniforms.textureFrame0.xy
        + uv.x * uniforms.textureFrame0.zw
        + uv.y * uniforms.textureFrame1.xy;
}

// Finite author coordinates can overflow a squared length or subtraction.
// An undefined geometric direction closes only that direct-light term.
static float3 sceneLitDirection(float3 delta) {
    const float scale = max(max(abs(delta.x), abs(delta.y)), abs(delta.z));
    if (!(scale > 0.0) || !isfinite(scale)) return float3(0.0);
    return normalize(delta / scale);
}

static float3 sceneLitScreenReflection(texture2d<float> environment, sampler sampling,
    constant SceneLitImageLayerLightPayload& payload, float3 world, float2 normalXY,
    float2 metallicRoughness, float strength) {
    const float depth = sqrt(max(0.0, 1.0 - dot(normalXY, normalXY)));
    const float reflectedStrength = strength * (1.0 - depth);
    if (!(reflectedStrength > 0.0)) return float3(0.0);

    const float4 clip = payload.sceneViewProjection * float4(world, 1.0);
    if (!all(isfinite(clip)) || clip.w <= 0.0) return float3(0.0);
    const float2 base = float2(0.5) + float2(0.5, -0.5) * (clip.xy / clip.w);
    if (!all(isfinite(base))) return float3(0.0);

    // The orthographic world basis already points into texture Y-down space.
    const float2 tangent = sceneLitDirection(float3(payload.normalBasis[0].xy, 0.0)).xy;
    const float2 bitangent = sceneLitDirection(float3(payload.normalBasis[1].xy, 0.0)).xy;
    const float aspect = float(environment.get_width()) / float(environment.get_height());
    const float2 offset = sceneLitDirection(float3(normalXY, 0.0)).xy * (0.15 * depth);
    const float2 uv = base + tangent * offset.x + bitangent * (offset.y * aspect);
    const float lod = metallicRoughness.y * float(environment.get_num_mip_levels());
    const float3 reflected = environment.sample(sampling, uv, level(lod)).rgb;
    return pow(saturate(reflected * reflectedStrength), float3(2.0 - metallicRoughness.x));
}

static float sceneLitFalloff(float3 delta, float radius, float exponent) {
    const float scale = max(max(abs(delta.x), abs(delta.y)), abs(delta.z));
    if (!(scale > 0.0) || !isfinite(scale)) return 0.0;
    const float distance = scale * length(delta / scale);
    return sceneRadialFalloff(distance, radius, exponent);
}

// Complete covered/tinted contribution, before the rgba16f store. Factoring
// exponents prevents finite bright lamps times tiny opacity from overflowing
// before coverage. The result stays HDR; 65504 is storage, not tone mapping.
static float sceneLitStoredTerm(float response, float intensity, float lightColor,
    float falloff, float coveredColor, float tint, float opacity) {
    const float factors[7] = {response, intensity, lightColor, falloff,
        coveredColor, tint, opacity};
    float product = 1.0;
    bool needsScaling = false;
    for (uint i = 0; i < 7; ++i) {
        if (!(factors[i] > 0.0)) return 0.0;
        product *= factors[i];
        needsScaling = needsScaling || !isfinite(product) || product < 0x1p-126f;
    }
    if (!needsScaling) return min(65504.0, product);
    float mantissa = 1.0;
    int exponent = 0;
    for (uint i = 0; i < 7; ++i) {
        int componentExponent;
        mantissa *= frexp(factors[i], componentExponent);
        exponent += componentExponent;
    }
    int normalizationExponent;
    mantissa = frexp(mantissa, normalizationExponent);
    exponent += normalizationExponent;
    if (exponent > 16) return 65504.0;
    return min(65504.0, ldexp(mantissa, exponent));
}

static float3 sceneLitDirect(float3 normal, float3 view, float3 light,
    float4 source, float4 material, float3 lightColor, float intensity,
    float falloff, float3 tint, float opacity, bool usesLightingV1) {
    const float3 reflectance = material.z != 0.0
        ? clamp(source.rgb / source.a, 0.0, 1.0) : float3(0.0);
    const float noL = clamp(dot(normal, light), 0.0, 1.0);
    SceneSurfaceWeights weights = sceneSurfaceResponse(normal, view, light,
        reflectance, material.x, material.y, material.z != 0.0,
        usesLightingV1 ? SceneSurfaceAnalyticSchlick : SceneSurfaceCorrelatedSmith,
        noL, float3(noL));
    if (usesLightingV1) {
        weights.diffuse /= M_PI_F;
        weights.specular /= M_PI_F;
    }
    float3 result;
    for (uint channel = 0; channel < 3; ++channel) {
        const float diffuse = sceneLitStoredTerm(weights.diffuse[channel], intensity,
            lightColor[channel], falloff, source[channel], tint[channel], opacity);
        const float specular = sceneLitStoredTerm(weights.specular[channel], intensity,
            lightColor[channel], falloff, source.a, tint[channel], opacity);
        result[channel] = min(65504.0, diffuse + specular);
    }
    return result;
}

fragment float4 sceneLitImageLayerFrag(
    SceneImageLayerVaryings input [[stage_in]],
    texture2d<float> sourceTexture [[texture(0)]],
    texture2d<float> normalTexture [[texture(1)]],
    texture2d<float> materialMapTexture [[texture(2)]],
    texture2d<float> environmentTexture [[texture(3)]],
    constant SceneImageLayerFragmentUniforms &uniforms [[buffer(0)]],
    constant SceneLitImageLayerLightPayload &payload [[buffer(1)]]
) {
    constexpr sampler linearClampSampler(
        min_filter::linear,
        mag_filter::linear,
        mip_filter::linear,
        address::clamp_to_edge
    );
    constexpr sampler linearRepeatSampler(
        min_filter::linear,
        mag_filter::linear,
        mip_filter::linear,
        address::repeat
    );
    constexpr sampler nearestClampSampler(
        min_filter::nearest,
        mag_filter::nearest,
        mip_filter::nearest,
        address::clamp_to_edge
    );
    constexpr sampler nearestRepeatSampler(
        min_filter::nearest,
        mag_filter::nearest,
        mip_filter::nearest,
        address::repeat
    );

    const float2 sourceUV = sceneLitImageLayerTextureFrameUV(
        clamp(input.texcoord, 0.0, 1.0),
        uniforms
    );
    float4 color;
    switch (uniforms.sourceSampling.x) {
    case 1u:
        color = sourceTexture.sample(linearRepeatSampler, sourceUV);
        break;
    case 2u:
        color = sourceTexture.sample(nearestClampSampler, sourceUV);
        break;
    case 3u:
        color = sourceTexture.sample(nearestRepeatSampler, sourceUV);
        break;
    default:
        color = sourceTexture.sample(linearClampSampler, sourceUV);
        break;
    }

    const bool atlas = litPuppetAtlas;
    const bool straightAtlas = atlas && (uniforms.sourceSampling.y & 2u) != 0u;
    const float opacity = straightAtlas ? 1.0 : uniforms.alpha;
    const float4 local = atlas ? float4(input.modelPosition, input.modelZ, 1.0)
        : float4(input.texcoord.x - 0.5, 0.5 - input.texcoord.y, 0.0, 1.0);
    const float3 world = (payload.modelMatrix * local).xyz;
    float3 atlasTangent, atlasBitangent, atlasNormal;
    if (atlas) {
        const float2 dx = dfdx(input.texcoord), dy = dfdy(input.texcoord);
        const float3 px = dfdx(world), py = dfdy(world);
        const float area = dx.x * dy.y - dx.y * dy.x;
        const float orientation = area < 0.0 ? -1.0 : 1.0;
        const float3 tangent = orientation * (px * dy.y - py * dx.y);
        const float3 up = orientation * (px * dy.x - py * dx.x);
        atlasTangent = sceneLitDirection(tangent);
        atlasNormal = sceneLitDirection(cross(atlasTangent, sceneLitDirection(up)));
        atlasNormal *= dot(atlasNormal, payload.normalBasis[2].xyz) < 0.0 ? -1.0 : 1.0;
        atlasBitangent = cross(atlasNormal, atlasTangent);
        atlasBitangent *= dot(atlasBitangent, up) < 0.0 ? -1.0 : 1.0;
        if (!(color.a > 0.0 && abs(area) > 0.0 && dot(atlasNormal, atlasNormal) > 0.0)) discard_fragment();
    }
    if ((uniforms.sourceSampling.y & 1u) != 0u) color.rgb *= color.a;
    if (color.a <= 0.0) return float4(0.0);
    const float coverage = color.a * uniforms.tint.a * opacity;

    const bool hasNormal = payload.ambientHasNormal.w != 0.0;
    float4 material = payload.material;
    float4 mapped = float4(0.0);
    const uint components = payload.mapSamplingComponents.y;
    if (components != 0u) {
        const float2 localUV = clamp(input.texcoord, 0.0, 1.0);
        const float2 mapUV = payload.mapFrame0.xy
            + localUV.x * payload.mapFrame0.zw + localUV.y * payload.mapFrame1.xy;
        switch (payload.mapSamplingComponents.x) {
        case 1u: mapped = materialMapTexture.sample(linearRepeatSampler, mapUV); break;
        case 2u: mapped = materialMapTexture.sample(nearestClampSampler, mapUV); break;
        case 3u: mapped = materialMapTexture.sample(nearestRepeatSampler, mapUV); break;
        default: mapped = materialMapTexture.sample(linearClampSampler, mapUV); break;
        }
        if ((components & 1u) != 0u) material.x = mapped.r;
        if ((components & 2u) != 0u) material.y = mapped.g;
    }

    float3 normal = float3(0.0, 0.0, 1.0);
    if (hasNormal) {
        const float2 normalLocalUV = clamp(input.texcoord, 0.0, 1.0);
        const float2 normalUV = payload.normalFrame0.xy
            + normalLocalUV.x * payload.normalFrame0.zw
            + normalLocalUV.y * payload.normalFrame1.xy;
        float3 sampled;
        switch (payload.normalSamplingEncoding.x) {
        case 1u: sampled = normalTexture.sample(linearRepeatSampler, normalUV).xyz; break;
        case 2u: sampled = normalTexture.sample(nearestClampSampler, normalUV).xyz; break;
        case 3u: sampled = normalTexture.sample(nearestRepeatSampler, normalUV).xyz; break;
        default: sampled = normalTexture.sample(linearClampSampler, normalUV).xyz; break;
        }
        if (payload.normalSamplingEncoding.y == 0u) {
            // Full RGB retains authored Z, including the negative hemisphere.
            normal = sampled * 2.0 - 1.0;
            // Opposing encoded directions can cancel under linear filtering.
            if (dot(normal, normal) == 0.0) normal = float3(0, 0, 1);
        } else {
            const float2 xy = payload.normalSamplingEncoding.y == 1u
                ? sampled.xy * 2.0 - 1.0 : sampled.xy;
            normal = float3(xy, sqrt(max(0.0, 1.0 - dot(xy, xy))));
        }
    }
    const float2 normalXY = normal.xy;
    normal = atlas ? atlasTangent * normal.x + atlasBitangent * normal.y + atlasNormal * normal.z
        : (payload.normalBasis * float4(normal, 0)).xyz;
    normal /= max(length(normal), 1e-6);

    float4 pointPositionRadius[4] = {
        payload.pointPositionRadius0,
        payload.pointPositionRadius1,
        payload.pointPositionRadius2,
        payload.pointPositionRadius3,
    };
    float4 pointColor[4] = {
        payload.pointColor0,
        payload.pointColor1,
        payload.pointColor2,
        payload.pointColor3,
    };
    float4 spotPositionRadius[4] = {
        payload.spotPositionRadius0,
        payload.spotPositionRadius1,
        payload.spotPositionRadius2,
        payload.spotPositionRadius3,
    };
    float4 spotDirectionCone[4] = {
        payload.spotDirectionCone0,
        payload.spotDirectionCone1,
        payload.spotDirectionCone2,
        payload.spotDirectionCone3,
    };
    float4 spotColorIntensity[4] = {
        payload.spotColorIntensity0,
        payload.spotColorIntensity1,
        payload.spotColorIntensity2,
        payload.spotColorIntensity3,
    };
    float4 directionalDirectionIntensity[4] = {
        payload.directionalDirectionIntensity0,
        payload.directionalDirectionIntensity1,
        payload.directionalDirectionIntensity2,
        payload.directionalDirectionIntensity3,
    };
    float4 directionalColor[4] = {
        payload.directionalColor0,
        payload.directionalColor1,
        payload.directionalColor2,
        payload.directionalColor3,
    };
    const bool usesLightingV1 = payload.lightCounts.w != 0.0;

    const float3 view = sceneLitDirection(payload.view.xyz - world * payload.view.w);
    float3 radiance;
    for (uint channel = 0; channel < 3; ++channel) {
        radiance[channel] = sceneLitStoredTerm(1.0, payload.ambientHasNormal[channel],
            1.0, 1.0, color[channel], uniforms.tint[channel], opacity);
    }
    if (payload.reflection.w == 0.0) {
        for (uint channel = 0; channel < 3; ++channel) {
            radiance[channel] = sceneLitStoredTerm(1.0, 1.0, 1.0, 1.0,
                color[channel], uniforms.tint[channel], opacity);
        }
    }
    // Legacy image materials amplify authored point intensity by ~1.85 and
    // attenuate with the planar (X/Y) distance only — the light's Z height
    // never enters the falloff (own-fixture ratio fit over two radii,
    // 2026-10-06; k in [1.75, 1.92] with planar (1-d/R)^2).
    const float sceneLitImagePointEnergyScale = 1.85;
    for (int index = 0; index < 4; index++) {
        if (float(index) >= payload.lightCounts.x) {
            break;
        }
        const float3 delta = pointPositionRadius[index].xyz - world;
        float falloff;
        if (usesLightingV1) {
            falloff = sceneLitFalloff(
                delta, pointPositionRadius[index].w, payload.pointFalloffExponents[index]);
        } else {
            // Keep the legacy under-light maximum and arithmetic order.
            const float planarRatio = saturate(
                length(delta.xy) / max(pointPositionRadius[index].w, 1e-4)
            );
            const float remaining = max(0.0, 1.0 - planarRatio);
            falloff = remaining * remaining;
        }
        if (falloff <= 0.0) {
            continue;
        }
        const float3 towardLight = sceneLitDirection(delta);
        radiance = min(float3(65504.0), radiance + sceneLitDirect(normal, view,
            towardLight, color, material, pointColor[index].rgb,
            pointColor[index].w * (usesLightingV1 ? 1.0 : sceneLitImagePointEnergyScale), falloff,
            uniforms.tint.rgb, opacity, usesLightingV1));
    }
    for (int index = 0; index < 4; index++) {
        if (float(index) >= payload.lightCounts.y) {
            break;
        }
        const float3 delta = spotPositionRadius[index].xyz - world;
        const float falloff = sceneLitFalloff(
            delta,
            spotPositionRadius[index].w,
            payload.spotFalloffExponents[index]
        );
        if (falloff <= 0.0) {
            continue;
        }
        const float3 receiverDirection = -sceneLitDirection(delta);
        const float cosAngle = dot(receiverDirection, spotDirectionCone[index].xyz);
        const float innerCosine = spotDirectionCone[index].w;
        const float outerCosine = payload.spotOuterConeCosines[index];
        const float cone = saturate(
            (cosAngle - outerCosine) / max(innerCosine - outerCosine, 1e-4)
        );
        if (cone <= 0.0) {
            continue;
        }
        const float3 towardLight = sceneLitDirection(delta);
        radiance = min(float3(65504.0), radiance + sceneLitDirect(normal, view,
            towardLight, color, material, spotColorIntensity[index].rgb,
            spotColorIntensity[index].w, falloff * cone, uniforms.tint.rgb, opacity, false));
    }
    for (int index = 0; usesLightingV1 && index < 4; index++) {
        if (float(index) >= payload.lightCounts.z) break;
        radiance = min(float3(65504.0), radiance + sceneLitDirect(normal, view,
            directionalDirectionIntensity[index].xyz, color, material,
            directionalColor[index].rgb, directionalDirectionIntensity[index].w,
            1.0, uniforms.tint.rgb, opacity, true));
    }

    if (payload.reflection.z != 0.0) {
        const float weight = (components & 4u) != 0u ? mapped.b : 1.0;
        if (material.w != 0.0) {
            const float3 reflected = sceneLitScreenReflection(environmentTexture, linearClampSampler,
                payload, world, normalXY, material.xy, weight * payload.reflection.x);
            radiance = min(float3(65504.0), radiance + reflected * coverage);
        } else {
            const SceneImageEnvironmentResponse response = sceneImageEnvironmentResponse(environmentTexture, linearClampSampler,
                payload.sceneViewProjection, world, normal, view, payload.reflection.y,
                material.y, color.rgb / color.a, material.x);
            for (uint channel = 0; channel < 3; ++channel) {
                const float contribution = sceneLitStoredTerm(response.fresnel[channel] * weight, payload.reflection.x,
                    response.color[channel], 1.0, color.a, uniforms.tint[channel], opacity);
                radiance[channel] = min(65504.0, radiance[channel] + contribution);
            }
        }
    }

    if ((components & 8u) != 0u) {
        for (uint channel = 0; channel < 3; ++channel) {
            // Emission preserves the authored base color. RGB already carries
            // coverage, including straight sources associated at entry.
            const float emission = sceneLitStoredTerm(mapped.a, payload.emission.w,
                payload.emission[channel], 1.0, color[channel], uniforms.tint[channel], opacity);
            radiance[channel] = min(65504.0, radiance[channel] + emission);
        }
    }

    // Emission and lighting share coverage; neither changes alpha.
    return float4(straightAtlas ? radiance / color.a : radiance, coverage);
}
