#!/usr/bin/env python3

"""Source-independent generated straight RGBA crosses one premultiplied boundary."""

from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SCENE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
sys.path.insert(0, str(REPOSITORY_ROOT / "script"))

from script.scene.scene_swift_source_sets import scene_swift_sources  # noqa: E402


SWIFT_SOURCES = [
    *scene_swift_sources("authored_shader_frontend_core"),
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderProgramArtifact.swift",
    *scene_swift_sources("generic_shader_compiler_preparation_implementation"),
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderRouteProfile.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderRouteAuthority.swift",
]


HARNESS = r'''
import Foundation

nonisolated enum SceneResolvedMaterialTemplate {
    static let samplerSlots = 0..<10
}


private let vertex = """
uniform mat4 g_ModelViewProjectionMatrix;
attribute vec3 a_Position;
attribute vec2 a_TexCoord;
varying vec4 v_TexCoord;
void main() {
    gl_Position = mul(vec4(a_Position, 1.0), g_ModelViewProjectionMatrix);
    v_TexCoord.xy = a_TexCoord;
}
"""

private let authored = """
uniform sampler2D g_Texture0;
uniform vec4 g_Texture0Resolution;
uniform float u_ypos;
uniform float u_grot;
uniform float u_opacity;
uniform vec3 u_col1;
uniform vec3 u_col2;
varying vec4 v_TexCoord;
vec2 rotateVec2(vec2 value, float angle) { return value + vec2(angle); }
void main() {
    vec2 uv = ((v_TexCoord.xy - 0.5) * g_Texture0Resolution.xy) / g_Texture0Resolution.y;
    vec2 cuv = rotateVec2(uv, 3.1415926 * u_grot);
    vec3 col = mix(u_col1, u_col2, cuv.y + u_ypos + 0.5);
    gl_FragColor = vec4(col, u_opacity);
}
"""

private let accumulated = """
uniform sampler2D g_Texture0;
uniform vec3 u_tint;
varying vec4 v_TexCoord;
void main() {
    vec3 paint = u_tint;
    float coverage = 0.0;
    [loop]
    for (int tap = 0; tap < 8; tap++) {
        float candidate = max(0.0, min(1.0, float(tap) / 8.0 + v_TexCoord.x));
        coverage = max(coverage, candidate);
    }
    gl_FragColor = vec4(paint, coverage);
}
"""

private let mutableGenerated = """
uniform sampler2D g_Texture0;
uniform vec3 u_fill;
uniform vec3 u_line;
uniform float u_fillOpacity;
uniform float u_lineOpacity;
varying vec4 v_TexCoord;
void main() {
    vec4 unusedFramebuffer = texSample2D(g_Texture0, v_TexCoord.xy);
    float distance = length(v_TexCoord.xy - vec2(0.5));
    float fill = smoothstep(0.5, 0.45, distance);
    float stroke = smoothstep(0.4, 0.35, abs(distance - 0.45));
    vec3 paint = vec3(0.0);
    float coverage = 0.0;
    paint = mix(paint, u_fill, fill * u_fillOpacity);
    coverage = max(coverage, fill * u_fillOpacity);
    paint = mix(paint, u_line, stroke * u_lineOpacity);
    coverage = max(coverage, stroke * u_lineOpacity);
    if (distance < 0.25) {
        paint = mix(paint, u_line, 0.25 * u_lineOpacity);
        coverage = max(coverage, 0.25 * u_lineOpacity);
    }
    gl_FragColor = vec4(paint, coverage);
}
"""

private let msl = """
#include <metal_stdlib>
using namespace metal;
struct FragmentOut { float4 mwxFragColor [[color(0)]]; };
fragment FragmentOut mwxGenericFragment() {
    FragmentOut out = {};
    float3 col = mix(float3(1.0), float3(0.0), 0.5);
    out.mwxFragColor = float4(col, 0.75);
    return out;
}
"""

private let deadSampleMSL = """
#include <metal_stdlib>
using namespace metal;
struct MWXUniforms { float2 mwxRenderSize; };
struct FragmentOut { float4 mwxFragColor [[color(0)]]; };
struct FragmentIn { float2 v_TexCoord [[user(locn0)]]; };
static inline float2 mwxTexture0Coordinate(
    thread const float2& value,
    constant MWXUniforms& uniforms
) {
    return value + uniforms.mwxRenderSize * 0.0;
}
fragment FragmentOut mwxGenericFragment(
    FragmentIn in [[stage_in]],
    constant MWXUniforms& uniforms [[buffer(8)]],
    texture2d<float> g_Texture0 [[texture(0)]],
    sampler g_Texture0Smplr [[sampler(0)]]
) {
    FragmentOut out = {};
    float2 param = in.v_TexCoord;
    float4 origColor = g_Texture0.sample(g_Texture0Smplr, mwxTexture0Coordinate(param, uniforms));
    float3 col = mix(float3(1.0), float3(0.0), 0.5);
    out.mwxFragColor = float4(col, 0.75);
    return out;
}
"""

private let directSampleMSL = """
#include <metal_stdlib>
using namespace metal;
struct FragmentOut { float4 mwxFragColor [[color(0)]]; };
struct FragmentIn { float2 v_TexCoord [[user(locn0)]]; };
fragment FragmentOut mwxGenericFragment(
    FragmentIn in [[stage_in]],
    texture2d<float> g_Texture0 [[texture(0)]],
    sampler g_Texture0Smplr [[sampler(0)]]
) {
    FragmentOut out = {};
    float4 origColor = g_Texture0.sample(g_Texture0Smplr, in.v_TexCoord);
    float3 col = mix(float3(1.0), float3(0.0), 0.5);
    out.mwxFragColor = float4(col, 0.75);
    return out;
}
"""

private func directSampleChecks() -> [String: Bool] {
    func accepts(_ source: String) -> Bool {
        let prepared = try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
            msl: source, authoredSource: mutableGenerated)
        return prepared?.transfer.kind == "generated-straight-alpha"
            && prepared?.msl.contains("out.mwxFragColor = mwxGenericPremultiply(float4(col, 0.75));") == true
    }
    func rejects(_ source: String) -> Bool {
        (try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
            msl: source, authoredSource: mutableGenerated)) == nil
    }
    return [
        "accepted": accepts(directSampleMSL),
        "renamed": accepts(directSampleMSL.replacingOccurrences(of: "v_TexCoord", with: "uvInput")),
        "reuseRejected": rejects(directSampleMSL.replacingOccurrences(
            of: "float3 col =", with: "float readBack = origColor.x;\n    float3 col =")),
        "sideEffectRejected": rejects(directSampleMSL.replacingOccurrences(
            of: "g_Texture0Smplr, in.v_TexCoord", with: "g_Texture0Smplr, mutate(in.v_TexCoord)")),
        "wrongTextureBindingRejected": rejects(directSampleMSL.replacingOccurrences(
            of: "[[texture(0)]]", with: "[[texture(1)]]")),
        "wrongSamplerBindingRejected": rejects(directSampleMSL.replacingOccurrences(
            of: "[[sampler(0)]]", with: "[[sampler(1)]]")),
        "missingStageInputRejected": rejects(directSampleMSL.replacingOccurrences(
            of: "[[stage_in]]", with: "")),
        "wrongMemberTypeRejected": rejects(directSampleMSL.replacingOccurrences(
            of: "float2 v_TexCoord", with: "float3 v_TexCoord")),
        "missingMemberRejected": rejects(directSampleMSL.replacingOccurrences(
            of: "float2 v_TexCoord [[user(locn0)]];", with: "")),
    ]
}

private struct Output: Codable {
    let directSampleChecks: [String: Bool]
    let transfer: String
    let factRGB: String?
    let factAlpha: String?
    let renamedAccepted: Bool
    let alphaDrivesRGBRejected: Bool
    let sampledHelperRejected: Bool
    let lodSampledHelperRejected: Bool
    let directGenericSampleRejected: Bool
    let helperAlphaConsumptionRejected: Bool
    let rgbMutationRejected: Bool
    let alphaAliasRejected: Bool
    let secondOutputRejected: Bool
    let boundedAccepted: Bool
    let boundedPremultiplies: Bool
    let artifactAccepted: Bool
    let artifactKind: String?
    let artifactPremultiplies: Bool
    let artifactBindingAccepted: Bool
    let resolutionDependencyAccepted: Bool
    let missingResolutionSamplerRejected: Bool
    let compilerSampleDriftRejected: Bool
    let deadCompilerSampleAccepted: Bool
    let deadCompilerSamplePremultiplies: Bool
    let deadCompilerSampleReuseRejected: Bool
    let deadCompilerSampleExtraRejected: Bool
    let deadCompilerSampleWrongSlotRejected: Bool
    let deadCompilerSampleProjectionRejected: Bool
    let deadCompilerSampleNonDeclarationRejected: Bool
    let deadCompilerSampleSideEffectRejected: Bool
    let deadAuthoredSampleSideEffectRejected: Bool
    let deadCompilerSampleUnprovenAlphaRejected: Bool
    let compilerMemberOutputRejected: Bool
    let compilerDuplicateOutputRejected: Bool
    let compilerHelperConflictRejected: Bool
    let routeProfile: String
    let routeState: String
    let rollbackOwner: String
    let externalProviderRejected: Bool
    let graphInputRejected: Bool
    let accumulatedFactAlpha: String
    let accumulatedTransferAccepted: Bool
    let accumulatedBoundedAccepted: Bool
    let accumulatedPremultiplies: Bool
    let accumulatedLoopHintRemoved: Bool
    let accumulatedArtifactAccepted: Bool
    let accumulatedSampleRejected: Bool
    let accumulatedNonzeroSeedRejected: Bool
    let accumulatedSecondWriteRejected: Bool
    let accumulatedRGBDependencyRejected: Bool
    let accumulatedRGBUniformDependencyRejected: Bool
    let accumulatedEarlyContinueRejected: Bool
    let accumulatedRuntimeBoundRejected: Bool
    let accumulatedRuntimeBoundArrays: [String]
    let accumulatedRuntimeBoundDiagnostics: [String]
    let accumulatedNonMaxRejected: Bool
    let accumulatedDiagnostics: [String]
    let mutableGeneratedAccepted: Bool
    let mutableGeneratedTransferAccepted: Bool
    let mutableGeneratedBoundedAccepted: Bool
    let mutableGeneratedPremultiplies: Bool
    let mutableGeneratedArtifactAccepted: Bool
    let mutableGeneratedSampleReuseRejected: Bool
    let mutableGeneratedSamplePredicateRejected: Bool
    let mutableGeneratedSampleCarrierRejected: Bool
    let mutableGeneratedAlphaRGBDependencyRejected: Bool
    let mutableGeneratedRGBAlphaDependencyRejected: Bool
    let mutableGeneratedDiagnostics: [String]
}

private func fact(_ source: String) ->
    SceneAuthoredShaderGeneratedStraightRGBAAnalyzer.Fact? {
    SceneAuthoredShaderGeneratedStraightRGBAAnalyzer.analyze(
        fragmentSource: source
    )
}

private func profile(
    source: String,
    provider: Bool = false,
    graphInputs: Set<Int> = [0]
) -> SceneGenericShaderCapabilityProfile {
    SceneGenericShaderCapabilityProfile(
        fragmentSource: source,
        colorTransfer: SceneAuthoredShaderColorTransferAnalyzer.analyze(
            fragmentSource: source
        ),
        alphaAttenuationSourceSlot: nil,
        colorBlendSourceSlot: nil,
        conditionalStraightUnionSourceSlot: nil,
        singleSamplerAlphaMutationSourceSlot: nil,
        sameSlotChannelReconstructionSourceSlot: nil,
        auxiliaryRGBMixSourceSlot: nil,
        normalizedSampleSumSourceSlot: nil,
        alphaWeightedSampleAverageSourceSlot: nil,
        preservedAlphaRGBFilterSourceSlot: nil,
        preservedAlphaRGBFilterTextureSlots: [],
        hasExternalProviderTexture: provider,
        producesScalarRedOutput: false,
        isSourceIndependentPremultipliedOutput: false,
        graphTextureSlots: [0],
        graphInputTextureSlots: graphInputs,
        r8TextureSlots: [],
        hasDefaultedOpacityMaskSampler: false,
        hasOnlyGraphInputSampler: true,
        hasStageScopedUniformBindings: false,
        hasStereoAudioSpectrumArrays: false
    )
}

@main
private enum GeneratedStraightRGBAHarness {
    static func main() throws {
        let proven = fact(authored)
        let bounded = SceneAuthoredShaderFrontend.compile(
            vertexSource: vertex,
            fragmentSource: authored
        ).program
        let artifact = try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
            msl: msl,
            authoredSource: authored
        )
        let accumulatedCompilation = SceneAuthoredShaderFrontend.compile(
            vertexSource: vertex,
            fragmentSource: accumulated
        )
        let accumulatedProgram = accumulatedCompilation.program
        let accumulatedArtifact = try? SceneGenericShaderArtifactBuilder
            .prepareColorTransfer(
                msl: msl,
                authoredSource: accumulated
            )
        let mutableGeneratedCompilation = SceneAuthoredShaderFrontend.compile(
            vertexSource: vertex,
            fragmentSource: mutableGenerated
        )
        let mutableGeneratedProgram = mutableGeneratedCompilation.program
        let mutableGeneratedArtifact = try? SceneGenericShaderArtifactBuilder
            .prepareColorTransfer(
                msl: msl,
                authoredSource: mutableGenerated
            )
        let deadCompilerSampleArtifact = try? SceneGenericShaderArtifactBuilder
            .prepareColorTransfer(
                msl: deadSampleMSL,
                authoredSource: mutableGenerated
            )
        let runtimeBounded = accumulated
            .replacingOccurrences(
                of: "uniform vec3 u_tint;",
                with: "uniform vec3 u_tint;\nuniform float u_lower;\nuniform float u_limit;\nuniform float u_signal[64];"
            )
            .replacingOccurrences(of: "int tap = 0", with: "int tap = u_lower")
            .replacingOccurrences(of: "tap < 8", with: "tap < u_limit")
            .replacingOccurrences(
                of: "max(0.0, min(1.0, float(tap) / 8.0 + v_TexCoord.x))",
                with: "u_signal[tap]"
            )
        let runtimeBoundedSyntax = SceneAuthoredShaderSyntaxAnalyzer.analyze(
            lexerOutput: SceneAuthoredShaderLexer.lex(
                source: runtimeBounded,
                stage: .fragment
            ),
            stage: .fragment,
            provenRuntimeLoopBounds: SceneAuthoredShaderRuntimeLoopBounds(
                vertex: [:],
                fragment: ["u_lower": 0, "u_limit": 8]
            ).fragment
        )
        let expected = SceneGenericShaderCapabilityProfile.ordinaryShader
        let route = profile(source: authored)
        let transfer = SceneAuthoredShaderColorTransferAnalyzer.analyze(
            fragmentSource: authored
        )
        let transferName = switch transfer {
        case .generatedStraightAlpha: "generated-straight-alpha"
        default: "unexpected"
        }
        let renamed = authored
            .replacingOccurrences(of: "vec3 col", with: "vec3 gradient")
            .replacingOccurrences(of: "vec4(col,", with: "vec4(gradient,")
            .replacingOccurrences(of: "u_opacity", with: "surfaceAlpha")
        let sampled = authored.replacingOccurrences(
            of: "vec2 rotateVec2(vec2 value, float angle) { return value + vec2(angle); }",
            with: [
                "vec2 rotateVec2(vec2 value, float angle) {",
                "    return value + texSample2D(g_Texture0, value).rg + vec2(angle);",
                "}",
            ].joined(separator: "\n")
        )
        let lodSampled = authored.replacingOccurrences(
            of: "return value + vec2(angle);",
            with: "return value + texSample2DLod(g_Texture0, value, 0.0).rg + vec2(angle);"
        )
        let directGenericSample = authored.replacingOccurrences(
            of: "mix(u_col1, u_col2, cuv.y + u_ypos + 0.5)",
            with: "mix(u_col1, u_col2, cuv.y + u_ypos + 0.5) + texture(g_Texture0, cuv).rgb"
        )
        let helperAlphaConsumption = authored.replacingOccurrences(
            of: "return value + vec2(angle);",
            with: "return value * u_opacity + vec2(angle);"
        )
        let resolutionLayout = SceneGenericShaderArtifactBuilder.ReflectedLayout(
            fields: [.init(
                name: "g_Texture0Resolution",
                authoredName: "g_Texture0Resolution",
                type: "float4",
                offset: 0
            )],
            byteSize: 16
        )
        let resolutionDependencies = SceneGenericShaderArtifactBuilder
            .resolutionTextureDependencySlots(
                layout: resolutionLayout,
                authoredSources: [authored]
            )
        let output = Output(
            directSampleChecks: directSampleChecks(),
            transfer: transferName,
            factRGB: proven?.rgbName,
            factAlpha: proven?.alphaName,
            renamedAccepted: fact(renamed) != nil,
            alphaDrivesRGBRejected: fact(authored.replacingOccurrences(
                of: "mix(u_col1, u_col2, cuv.y + u_ypos + 0.5)",
                with: "mix(u_col1, u_col2, cuv.y + u_ypos + 0.5) * u_opacity"
            )) == nil,
            sampledHelperRejected: fact(sampled) == nil,
            lodSampledHelperRejected: fact(lodSampled) == nil,
            directGenericSampleRejected: fact(directGenericSample) == nil,
            helperAlphaConsumptionRejected: fact(helperAlphaConsumption) == nil,
            rgbMutationRejected: fact(authored.replacingOccurrences(
                of: "    gl_FragColor = vec4(col, u_opacity);",
                with: "    col *= 0.5;\n    gl_FragColor = vec4(col, u_opacity);"
            )) == nil,
            alphaAliasRejected: fact(authored.replacingOccurrences(
                of: "gl_FragColor = vec4(col, u_opacity);",
                with: "float alpha = u_opacity;\n    gl_FragColor = vec4(col, alpha);"
            )) == nil,
            secondOutputRejected: fact(authored.replacingOccurrences(
                of: "    gl_FragColor = vec4(col, u_opacity);",
                with: "    gl_FragColor = vec4(col, u_opacity);\n    gl_FragColor = vec4(col, u_opacity);"
            )) == nil,
            boundedAccepted: bounded != nil,
            boundedPremultiplies: bounded?.metalSource.contains(
                "return mwxPremultiply(mwxFragColor);"
            ) == true,
            artifactAccepted: artifact != nil,
            artifactKind: artifact?.transfer.kind,
            artifactPremultiplies: artifact?.msl.contains(
                "out.mwxFragColor = mwxGenericPremultiply(float4(col, 0.75));"
            ) == true,
            artifactBindingAccepted: SceneGenericShaderArtifactBuilder.colorTransfer(
                .init(kind: "generated-straight-alpha", slot: nil, slots: nil),
                isBoundBy: []
            ),
            resolutionDependencyAccepted:
                resolutionDependencies == [0],
            missingResolutionSamplerRejected: SceneGenericShaderArtifactBuilder
                .resolutionTextureDependencySlots(
                    layout: resolutionLayout,
                    authoredSources: [authored.replacingOccurrences(
                        of: "uniform sampler2D g_Texture0;",
                        with: ""
                    )]
                ).isEmpty,
            compilerSampleDriftRejected:
                (try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
                    msl: msl.replacingOccurrences(
                        of: "float3 col =",
                        with: "float4 hidden = g_Texture0.sample(sampler(), float2(0.5));\n    float3 col ="
                    ),
                    authoredSource: authored
                )) == nil,
            deadCompilerSampleAccepted:
                deadCompilerSampleArtifact?.transfer.kind
                    == "generated-straight-alpha",
            deadCompilerSamplePremultiplies:
                deadCompilerSampleArtifact?.msl.contains(
                    "out.mwxFragColor = mwxGenericPremultiply(float4(col, 0.75));"
                ) == true,
            deadCompilerSampleReuseRejected:
                (try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
                    msl: deadSampleMSL.replacingOccurrences(
                        of: "    float3 col =",
                        with: "    float sink = origColor.x;\n    float3 col ="
                    ),
                    authoredSource: mutableGenerated
                )) == nil,
            deadCompilerSampleExtraRejected:
                (try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
                    msl: deadSampleMSL.replacingOccurrences(
                        of: "    float3 col =",
                        with: [
                            "    float2 extraCoordinate = in.v_TexCoord;",
                            "    float4 extraColor = g_Texture0.sample(g_Texture0Smplr, mwxTexture0Coordinate(extraCoordinate, uniforms));",
                            "    float3 col =",
                        ].joined(separator: "\n")
                    ),
                    authoredSource: mutableGenerated
                )) == nil,
            deadCompilerSampleWrongSlotRejected:
                (try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
                    msl: deadSampleMSL.replacingOccurrences(
                        of: "Texture0",
                        with: "Texture1"
                    ),
                    authoredSource: mutableGenerated
                )) == nil,
            deadCompilerSampleProjectionRejected:
                (try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
                    msl: deadSampleMSL.replacingOccurrences(
                        of: "float4 origColor = g_Texture0.sample(g_Texture0Smplr, mwxTexture0Coordinate(param, uniforms));",
                        with: "float3 origColor = g_Texture0.sample(g_Texture0Smplr, mwxTexture0Coordinate(param, uniforms)).xyz;"
                    ),
                    authoredSource: mutableGenerated
                )) == nil,
            deadCompilerSampleNonDeclarationRejected:
                (try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
                    msl: deadSampleMSL.replacingOccurrences(
                        of: "float4 origColor = g_Texture0.sample(g_Texture0Smplr, mwxTexture0Coordinate(param, uniforms));",
                        with: "g_Texture0.sample(g_Texture0Smplr, mwxTexture0Coordinate(param, uniforms));"
                    ),
                    authoredSource: mutableGenerated
                )) == nil,
            deadCompilerSampleSideEffectRejected:
                (try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
                    msl: deadSampleMSL.replacingOccurrences(
                        of: "mwxTexture0Coordinate(param, uniforms));",
                        with: "mwxTexture0Coordinate(sideEffect(), uniforms));"
                    ),
                    authoredSource: mutableGenerated
                )) == nil,
            deadAuthoredSampleSideEffectRejected:
                SceneGenericShaderGeneratedStraightRGBALowering.prepare(
                    msl,
                    authoredSource: mutableGenerated.replacingOccurrences(
                        of: "texSample2D(g_Texture0, v_TexCoord.xy)",
                        with: "texSample2D(g_Texture0, mutateCoordinate())"
                    )
                ) == nil,
            deadCompilerSampleUnprovenAlphaRejected:
                SceneGenericShaderGeneratedStraightRGBALowering.prepare(
                    deadSampleMSL,
                    authoredSource: mutableGenerated.replacingOccurrences(
                        of: "max(coverage, fill * u_fillOpacity)",
                        with: "max(coverage, paint.r)"
                    )
                ) == nil,
            compilerMemberOutputRejected:
                (try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
                    msl: msl.replacingOccurrences(
                        of: "out.mwxFragColor = float4(col, 0.75);",
                        with: "out.mwxFragColor.xyz = col;"
                    ),
                    authoredSource: authored
                )) == nil,
            compilerDuplicateOutputRejected:
                (try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
                    msl: msl.replacingOccurrences(
                        of: "    return out;",
                        with: "    out.mwxFragColor = float4(col, 1.0);\n    return out;"
                    ),
                    authoredSource: authored
                )) == nil,
            compilerHelperConflictRejected:
                (try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
                    msl: msl.replacingOccurrences(
                        of: "using namespace metal;",
                        with: "using namespace metal;\nfloat4 mwxGenericPremultiply(float4 value);"
                    ),
                    authoredSource: authored
                )) == nil,
            routeProfile: route.rawValue,
            routeState: route.defaultRouteState.rawValue,
            rollbackOwner: route.validatedRollbackOwner.rawValue,
            externalProviderRejected:
                profile(source: authored, provider: true) == expected,
            graphInputRejected:
                profile(source: authored, graphInputs: [0]) == expected,
            accumulatedFactAlpha: fact(accumulated)?.alphaName ?? "unresolved",
            accumulatedTransferAccepted:
                SceneAuthoredShaderColorTransferAnalyzer.analyze(
                    fragmentSource: accumulated
                ) == .generatedStraightAlpha,
            accumulatedBoundedAccepted: accumulatedProgram != nil,
            accumulatedPremultiplies: accumulatedProgram?.metalSource.contains(
                "return mwxPremultiply(mwxFragColor);"
            ) == true,
            accumulatedLoopHintRemoved:
                accumulatedProgram?.metalSource.contains("[ loop ]") == false
                && accumulatedProgram?.metalSource.contains(
                    "for ( int tap = 0 ; tap < 8 ; tap ++ )"
                ) == true,
            accumulatedArtifactAccepted:
                accumulatedArtifact?.transfer.kind == "generated-straight-alpha"
                && accumulatedArtifact?.msl.contains(
                    "out.mwxFragColor = mwxGenericPremultiply(float4(col, 0.75));"
                ) == true,
            accumulatedSampleRejected: fact(accumulated.replacingOccurrences(
                of: "max(0.0, min(1.0, float(tap) / 8.0 + v_TexCoord.x))",
                with: "texture2D(g_Texture0, v_TexCoord.xy).a"
            )) == nil,
            accumulatedNonzeroSeedRejected: fact(
                accumulated.replacingOccurrences(
                    of: "float coverage = 0.0;",
                    with: "float coverage = 0.25;"
                )
            ) == nil,
            accumulatedSecondWriteRejected: fact(
                accumulated.replacingOccurrences(
                    of: "coverage = max(coverage, candidate);",
                    with: "coverage = candidate;\n        coverage = max(coverage, candidate);"
                )
            ) == nil,
            accumulatedRGBDependencyRejected: fact(
                accumulated.replacingOccurrences(
                    of: "max(0.0, min(1.0, float(tap) / 8.0 + v_TexCoord.x))",
                    with: "max(0.0, paint.r)"
                )
            ) == nil,
            accumulatedRGBUniformDependencyRejected: fact(
                accumulated.replacingOccurrences(
                    of: "max(0.0, min(1.0, float(tap) / 8.0 + v_TexCoord.x))",
                    with: "max(0.0, u_tint.r)"
                )
            ) == nil,
            accumulatedEarlyContinueRejected: fact(
                accumulated.replacingOccurrences(
                    of: "float candidate =",
                    with: "if (tap < 2) { continue; }\n        float candidate ="
                )
            ) == nil,
            accumulatedRuntimeBoundRejected:
                runtimeBoundedSyntax.diagnostics.isEmpty
                && runtimeBoundedSyntax.unit.flatMap {
                    SceneAuthoredShaderGeneratedStraightRGBAAnalyzer.analyze($0)
                } == nil,
            accumulatedRuntimeBoundArrays: Array(
                runtimeBoundedSyntax.unit?.exactRuntimeLoopUniformArrays ?? []
            ).sorted(),
            accumulatedRuntimeBoundDiagnostics:
                runtimeBoundedSyntax.diagnostics.map {
                    "\($0.code.rawValue):\($0.message)"
                },
            accumulatedNonMaxRejected: fact(
                accumulated.replacingOccurrences(
                    of: "coverage = max(coverage, candidate);",
                    with: "coverage = min(coverage, candidate);"
                )
            ) == nil,
            accumulatedDiagnostics: accumulatedCompilation.diagnostics.map {
                "\($0.code.rawValue):\($0.message)"
            },
            mutableGeneratedAccepted: fact(mutableGenerated) != nil,
            mutableGeneratedTransferAccepted:
                SceneAuthoredShaderColorTransferAnalyzer.analyze(
                    fragmentSource: mutableGenerated
                ) == .generatedStraightAlpha,
            mutableGeneratedBoundedAccepted: mutableGeneratedProgram != nil,
            mutableGeneratedPremultiplies:
                mutableGeneratedProgram?.metalSource.contains(
                    "return mwxPremultiply(mwxFragColor);"
                ) == true,
            mutableGeneratedArtifactAccepted:
                mutableGeneratedArtifact?.transfer.kind
                    == "generated-straight-alpha",
            mutableGeneratedSampleReuseRejected: fact(
                mutableGenerated.replacingOccurrences(
                    of: "float distance = length(v_TexCoord.xy - vec2(0.5));",
                    with: "float distance = unusedFramebuffer.r;"
                )
            ) == nil,
            mutableGeneratedSamplePredicateRejected: fact(
                mutableGenerated.replacingOccurrences(
                    of: "float distance = length(v_TexCoord.xy - vec2(0.5));",
                    with: "if (texSample2D(g_Texture0, v_TexCoord.xy).r > 0.0) { }\n    float distance = length(v_TexCoord.xy - vec2(0.5));"
                )
            ) == nil,
            mutableGeneratedSampleCarrierRejected: fact(
                mutableGenerated.replacingOccurrences(
                    of: "mix(paint, u_fill, fill * u_fillOpacity)",
                    with: "mix(paint, texSample2D(g_Texture0, v_TexCoord.xy).rgb, fill * u_fillOpacity)"
                )
            ) == nil,
            mutableGeneratedAlphaRGBDependencyRejected: fact(
                mutableGenerated.replacingOccurrences(
                    of: "mix(paint, u_fill, fill * u_fillOpacity)",
                    with: "mix(paint, u_fill, coverage)"
                )
            ) == nil,
            mutableGeneratedRGBAlphaDependencyRejected: fact(
                mutableGenerated.replacingOccurrences(
                    of: "max(coverage, fill * u_fillOpacity)",
                    with: "max(coverage, paint.r)"
                )
            ) == nil,
            mutableGeneratedDiagnostics:
                mutableGeneratedCompilation.diagnostics.map {
                    "\($0.code.rawValue):\($0.message)"
                }
        )
        FileHandle.standardOutput.write(try JSONEncoder().encode(output))
    }
}
'''


class SceneGeneratedStraightRGBATests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.temporary = tempfile.TemporaryDirectory(
            prefix="mwx-generated-straight-rgba-"
        )
        root = Path(cls.temporary.name)
        harness = root / "Harness.swift"
        harness.write_text(HARNESS, encoding="utf-8")
        cls.binary = root / "generated-straight-rgba-test"
        environment = os.environ.copy()
        environment["CLANG_MODULE_CACHE_PATH"] = str(root / "clang-cache")
        environment["SWIFT_MODULECACHE_PATH"] = str(root / "swift-cache")
        completed = subprocess.run(
            [
                "swiftc",
                "-parse-as-library",
                *(str(path) for path in SWIFT_SOURCES),
                str(harness),
                "-framework",
                "Security",
                "-o",
                str(cls.binary),
            ],
            cwd=REPOSITORY_ROOT,
            env=environment,
            capture_output=True,
            text=True,
        )
        if completed.returncode != 0:
            raise AssertionError(completed.stderr)
        executed = subprocess.run(
            [str(cls.binary)],
            cwd=REPOSITORY_ROOT,
            capture_output=True,
            text=True,
        )
        if executed.returncode != 0:
            raise AssertionError(executed.stderr)
        cls.result = json.loads(executed.stdout)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary.cleanup()

    def test_unused_direct_stage_input_sample_preserves_color_boundary(self) -> None:
        for name, passed in self.result["directSampleChecks"].items():
            with self.subTest(name=name):
                self.assertTrue(passed)

    def test_source_and_both_backends_conserve_generated_straight_rgba(self) -> None:
        self.assertEqual(self.result["transfer"], "generated-straight-alpha")
        self.assertEqual(self.result["factRGB"], "col")
        self.assertEqual(self.result["factAlpha"], "u_opacity")
        for key in (
            "renamedAccepted",
            "boundedAccepted",
            "boundedPremultiplies",
            "artifactAccepted",
            "artifactPremultiplies",
            "artifactBindingAccepted",
            "resolutionDependencyAccepted",
            "missingResolutionSamplerRejected",
        ):
            self.assertTrue(self.result[key], key)
        self.assertEqual(self.result["artifactKind"], "generated-straight-alpha")
        self.assertEqual(
            self.result["routeProfile"],
            "ordinary-shader",
        )
        self.assertEqual(self.result["routeState"], "generic-only")
        self.assertEqual(self.result["rollbackOwner"], "bounded-frontend")

    def test_source_compiler_and_route_drift_fail_closed(self) -> None:
        for key in (
            "alphaDrivesRGBRejected",
            "sampledHelperRejected",
            "lodSampledHelperRejected",
            "directGenericSampleRejected",
            "helperAlphaConsumptionRejected",
            "rgbMutationRejected",
            "alphaAliasRejected",
            "secondOutputRejected",
            "compilerSampleDriftRejected",
            "compilerMemberOutputRejected",
            "compilerDuplicateOutputRejected",
            "compilerHelperConflictRejected",
            "externalProviderRejected",
            "graphInputRejected",
        ):
            self.assertTrue(self.result[key], key)

    def test_compiler_retained_dead_sample_is_exactly_source_correlated(self) -> None:
        for key in (
            "deadCompilerSampleAccepted",
            "deadCompilerSamplePremultiplies",
            "deadCompilerSampleReuseRejected",
            "deadCompilerSampleExtraRejected",
            "deadCompilerSampleWrongSlotRejected",
            "deadCompilerSampleProjectionRejected",
            "deadCompilerSampleNonDeclarationRejected",
            "deadCompilerSampleSideEffectRejected",
            "deadAuthoredSampleSideEffectRejected",
            "deadCompilerSampleUnprovenAlphaRejected",
        ):
            self.assertTrue(self.result[key], key)

    def test_bounded_max_accumulator_uses_the_same_color_boundary(self) -> None:
        self.assertEqual(self.result["accumulatedFactAlpha"], "coverage")
        self.assertEqual(self.result["accumulatedDiagnostics"], [])
        self.assertEqual(self.result["accumulatedRuntimeBoundArrays"], ["u_signal"])
        self.assertEqual(self.result["accumulatedRuntimeBoundDiagnostics"], [])
        for key in (
            "accumulatedTransferAccepted",
            "accumulatedBoundedAccepted",
            "accumulatedPremultiplies",
            "accumulatedLoopHintRemoved",
            "accumulatedArtifactAccepted",
            "accumulatedSampleRejected",
            "accumulatedNonzeroSeedRejected",
            "accumulatedSecondWriteRejected",
            "accumulatedRGBDependencyRejected",
            "accumulatedRGBUniformDependencyRejected",
            "accumulatedEarlyContinueRejected",
            "accumulatedRuntimeBoundRejected",
            "accumulatedNonMaxRejected",
        ):
            self.assertTrue(self.result[key], key)

    def test_bounded_mutable_generated_carriers_ignore_only_dead_samples(self) -> None:
        self.assertEqual(self.result["mutableGeneratedDiagnostics"], [])
        for key in (
            "mutableGeneratedAccepted",
            "mutableGeneratedTransferAccepted",
            "mutableGeneratedBoundedAccepted",
            "mutableGeneratedPremultiplies",
            "mutableGeneratedArtifactAccepted",
            "mutableGeneratedSampleReuseRejected",
            "mutableGeneratedSamplePredicateRejected",
            "mutableGeneratedSampleCarrierRejected",
            "mutableGeneratedAlphaRGBDependencyRejected",
            "mutableGeneratedRGBAlphaDependencyRejected",
        ):
            self.assertTrue(self.result[key], key)


if __name__ == "__main__":
    unittest.main()
