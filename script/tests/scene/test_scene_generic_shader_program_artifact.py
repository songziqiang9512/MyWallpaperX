#!/usr/bin/env python3

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
SCENE_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene"
sys.path.insert(0, str(REPOSITORY_ROOT / "script"))

from script.scene.scene_swift_source_sets import scene_swift_sources
from script.scene.scene_shader_compiler_artifact import build_program_artifact
from script.tests.support.scene_generic_shader_provider_test_support import (
    assert_independent_signal_request_contract,
    assert_provider_backed_spatial_weighted_profile,
    assert_python_worker_rejects_typed_input_without_compatible_transfer,
    assert_sampling_semantics_request_and_cache_namespaces,
)


SWIFT_SOURCES = [
    *scene_swift_sources("authored_shader_frontend_core"),
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderProgramArtifact.swift",
    *scene_swift_sources("generic_shader_compiler_preparation_implementation"),
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderRouteProfile.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderRouteAuthority.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderRequest.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/ScenePersistentCacheSupport.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderArtifactCache.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderArtifactCache+Diagnostics.swift",
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderPreparationCoordination.swift",
    (Path(__file__).resolve().parents[1] / "fixtures")
    / "scene/material/SceneGenericShaderRouteResolutionSupport.swift",
]
CACHE_SOURCE = (
    REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderArtifactCache.swift"
)

HARNESS = r'''
import Foundation

nonisolated enum SceneResolvedMaterialTemplate {
    static let samplerSlots = 0..<10
}

private typealias Output = SceneGenericShaderRouteFixtureOutput

private struct NumericExpressionOutput: Codable {
    let additiveBeforeShift: Double?
    let shiftBeforeBitwiseAnd: Double?
    let parenthesizedShift: Double?
    let invalidFractionalShiftRejected: Bool
}

private struct CoordinatorOutput: Codable {
    let operationCount: Int
    let firstSource: String
    let repeatedSource: String
    let independentSource: String
    let firstFailed: Bool
    let repeatedFailed: Bool
    let independentSucceeded: Bool
}

private struct ResolutionCacheOutput: Codable {
    let acceptedOperationCount: Int
    let firstAcceptedCacheHit: Bool
    let repeatedAcceptedCacheHit: Bool
    let rejectedOperationCount: Int
    let firstRejectedCacheHit: Bool
    let repeatedRejectedCacheHit: Bool
}

private struct BuilderOutput: Codable {
    let positiveKind: String?
    let positiveSlots: [Int]?
    let unprovenOutputChannelUse: String?
    let positiveFailure: String?
    let vectorWeightRejected: Bool
    let mutatedColorRejected: Bool
}

private struct IndependentSignalUNormBuilderOutput: Codable {
    let positiveKind: String?
    let positiveSlot: Int?
    let nestedProductAccepted: Bool
    let memberCarrierRejected: Bool
    let secondCarrierRejected: Bool
    let wrongSlotRejected: Bool
}

private struct PreservedChannelUseOutput: Codable {
    let directRedGreen: String?
    let mixedSubset: String?
    let greenOnly: String?
    let wholeVector: String?
    let unsafeBlue: String?
}

private struct PreservedRGBADataBuilderOutput: Codable {
    let outputSemantics: String?
    let colorTransfer: String?
    let wholeOutputAccepted: Bool
    let helperOutputRejected: Bool
    let rawMetalPreserved: Bool
}

private struct RedGreenDataBuilderOutput: Codable {
    let outputSemantics: String?
    let colorTransfer: String?
    let scalarOutputAccepted: Bool
    let constantOutputAccepted: Bool
    let helperOutputRejected: Bool
    let rawMetalPreserved: Bool
}

private struct NormalizedSampleSumOutput: Codable {
    let analyzedTransfer: String
    let positiveKind: String?
    let positiveSlot: Int?
    let renamedHelperAccepted: Bool
    let immutableAliasAccepted: Bool
    let mutatedAliasRejected: Bool
    let reusedAliasRejected: Bool
    let conditionalAliasRejected: Bool
    let nonNormalizedRejected: Bool
    let negativeWeightRejected: Bool
    let zeroWeightRejected: Bool
    let mixedSlotRejected: Bool
    let hiddenSampleRejected: Bool
    let branchingHelperRejected: Bool
}

private struct AlphaWeightedSampleAverageOutput: Codable {
    let analyzedTransfer: String
    let sourceSlot: Int?
    let sampleCount: Int?
    let renamedLocalsAccepted: Bool
    let threeSampleCombinationAccepted: Bool
    let boundedFrontendAccepted: Bool
    let boundedSampleUnpremultipliedCount: Int
    let boundedOutputPremultiplied: Bool
    let positiveKind: String?
    let positiveSlot: Int?
    let genericSampleUnpremultipliedCount: Int
    let genericOutputPremultiplied: Bool
    let denominatorMismatchRejected: Bool
    let hiddenSampleRejected: Bool
    let wrongWeightRejected: Bool
    let wrongNormalizationRejected: Bool
    let earlyNormalizationRejected: Bool
    let compilerDriftRejected: Bool
    let helperConflictRejected: Bool
}

private struct StraightPreservingBuilderOutput: Codable {
    let positiveKind: String?
    let positiveSlot: Int?
    let sampleUnpremultiplied: Bool
    let outputPremultiplied: Bool
    let helperPairPresent: Bool
    let wrongSlotRejected: Bool
    let helperConflictRejected: Bool
    let composedKind: String?
    let composedFailure: String?
    let composedSampleCount: Int
    let composedOutputPremultiplied: Bool
    let composedMetal: String?
    let unrelatedAlphaRejected: Bool
    let mixedSlotRejected: Bool
    let directKind: String?
    let directFailure: String?
    let directSampleCount: Int
    let directOutputPremultiplied: Bool
    let directAlphaWriteRejected: Bool
    let directHiddenSampleRejected: Bool
    let directWrongSlotRejected: Bool
    let nonAudioVectorArrayRejected: Bool
    let singleSampleComputedRGBAAccepted: Bool
    let singleSampleScalarizedRGBAAccepted: Bool
    let singleSampleBuilderAccepted: Bool
    let singleSampleBuilderFailure: String?
    let singleSampleSourceTransfer: String
    let singleSampleUnpremultiplied: Bool
    let singleSampleOutputPremultiplied: Bool
    let singleSampleExtraReadRejected: Bool
    let singleSampleDuplicateSampleRejected: Bool
    let singleSampleConstantAlphaRejected: Bool
    let singleSampleRGBAlphaRejected: Bool
    let singleSampleDetachedSampleRejected: Bool
    let singleSampleSpacedSampleRejected: Bool
    let singleSampleTextureReadRejected: Bool
}

private struct StraightAttenuationBuilderOutput: Codable {
    let analyzedTransfer: String
    let positiveKind: String?
    let positiveSlot: Int?
    let sampleUnpremultiplied: Bool
    let alphaOnlyMutationPreserved: Bool
    let outputPremultiplied: Bool
    let unrelatedAlphaReadRejected: Bool
    let wholeVectorUseRejected: Bool
    let rgbWriteRejected: Bool
}

private struct StraightRGBScalarAlphaBuilderOutput: Codable {
    let analyzedTransfer: String
    let positiveKind: String?
    let positiveSlot: Int?
    let sourceSampleUnpremultiplied: Bool
    let auxiliarySamplePreserved: Bool
    let outputPremultiplied: Bool
    let missingAuxiliaryRejected: Bool
    let duplicateAuxiliaryRejected: Bool
    let rgbWriteRejected: Bool
    let outputShapeRejected: Bool
    let maskedAccepted: Bool
    let maskedSourceSampleUnpremultiplied: Bool
    let maskedDataSamplesPreserved: Bool
    let maskedOutputPremultiplied: Bool
    let maskedCompilerTransformRejected: Bool
    let maskedCompilerOrderRejected: Bool
    let maskedCompilerControlFlowRejected: Bool
    let maskedCompilerMixRejected: Bool
}

private struct DefaultStraightBoundaryBuilderOutput: Codable {
    let positiveKind: String?
    let positiveSlots: [Int]?
    let builderFailure: String?
    let decodedBackend: String?
    let colorBoundaryPreserved: Bool
    let sourceSampleAdaptationCount: Int
    let maskSampleUntouched: Bool
    let bothReturnsAdapted: Bool
    let helperAndDynamicUniformPreserved: Bool
    let renamedHelperProgramAccepted: Bool
    let missingReturnRejected: Bool
    let helperConflictRejected: Bool
    let alphaOnlyMisuseRejected: Bool
    let dataOutputBoundaryRejected: Bool
    let signalExpectationStaysRejected: Bool
}

private struct StraightOutputBuilderOutput: Codable {
    let analyzedTransfer: String
    let positiveKind: String?
    let positiveSlot: Int?
    let sampleUnpremultiplied: Bool
    let outputPremultiplied: Bool
    let wrongSlotRejected: Bool
    let duplicateOutputRejected: Bool
    let helperConflictRejected: Bool
}

private struct ConditionalStraightBuilderOutput: Codable {
    let positiveKind: String?
    let positiveSlot: Int?
    let unpremultipliedSamples: Int
    let terminalPremultiply: Bool
    let missingSampleRejected: Bool
    let wrongAlphaWriteRejected: Bool
    let outputReadRejected: Bool
    let helperConflictRejected: Bool
}

private struct CompilerSpilledOverlayBuilderOutput: Codable {
    let positiveKind: String?
    let sourceSampleUnpremultiplied: Bool
    let providerSampleUnpremultiplied: Bool
    let outputPremultiplied: Bool
    let swappedInputRejected: Bool
    let wrongComponentRejected: Bool
    let zeroWeightRejected: Bool
    let hiddenSampleRejected: Bool
}

private struct PositionInputOutput: Codable {
    let directUsesClipSpace: Bool
    let directAvoidsTargetPixels: Bool
    let projectedUsesTargetPixels: Bool
    let typedPositionFacts: Bool
}

private struct VaryingLinkOutput: Codable {
    let puppetUsesMeshInputs: Bool
    let uvGeneratedMeshKeepsLayerPosition: Bool
    let deadMismatchAccepted: Bool
    let deadFragmentInterfaceRemoved: Bool
    let liveMismatchRejected: Bool
    let commentedLocalDeclarationDoesNotHideLiveVarying: Bool
    let commentOnlyDeclarationDoesNotRevokeShader: Bool
    let commentOnlyDeclarationPruned: Bool
    let strictPrefixAccepted: Bool
    let textureCoordinateBoundedAccepted: Bool
    let textureCoordinateBoundedSlot3: Bool
    let textureCoordinateGenericAccepted: Bool
    let textureCoordinateGenericSlot3: Bool
    let declaredHelperPrefixAccepted: Bool
    let undefinedHelperRejected: Bool
    let suffixReadRejected: Bool
    let zeroFillGenericAccepted: Bool
    let reversePrefixBoundedAccepted: Bool
    let reversePrefixGenericAccepted: Bool
    let reversePrefixSuffixRejectedByBoth: Bool
}

private struct Vector2ArithmeticOutput: Codable {
    let interfaceOperandNarrowed: Bool
    let localOperandNarrowed: Bool
    let compoundOperandNarrowed: Bool
}

private struct MutableFragmentVaryingOutput: Codable {
    let mainMutationLowered: Bool
    let interfacePreserved: Bool
    let helperMutationRejected: Bool
    let arrayMutationRejected: Bool
    let readOnlyPreserved: Bool
}

private struct TypedMixNormalizationOutput: Codable {
    let firstWideArgumentNarrowed: Bool
    let secondWideArgumentNarrowed: Bool
    let vec2ArgumentNarrowed: Bool
    let explicitSwizzlePreserved: Bool
    let userDefinedMixPreserved: Bool
    let invalidWeightPreserved: Bool
    let scalarFirstBroadcasted: Bool
    let scalarSecondBroadcasted: Bool
    let scalarLiteralBroadcasted: Bool
    let compoundScalarPreserved: Bool
    let userDefinedScalarMixPreserved: Bool
    let integerLiteralPreserved: Bool
    let unsignedLiteralPreserved: Bool
    let signedIntegerSwizzlePreserved: Bool
    let unsignedIntegerSwizzlePreserved: Bool
}

private struct ScalarVectorAssignmentOutput: Codable {
    let projectedComponentPreserved: Bool
    let scalarFunctionPreserved: Bool
    let vectorIndexPreserved: Bool
    let commaDeclarationPreserved: Bool
    let bareVectorArithmeticNarrowed: Bool
    let componentWiseExpressionNarrowed: Bool
    let numericBoolCompoundNormalized: Bool
    let numericCompoundPreserved: Bool
    let controlFlowPreserved: Bool
    let floatingModuloNormalized: Bool
    let integerModuloPreserved: Bool
    let scalarBuiltInEndpointsNormalized: Bool
    let arithmeticRewriteIdempotent: Bool
}

private struct DirectFunctionVectorArgumentOutput: Codable {
    let widerDirectArgumentNarrowed: Bool
    let multipleFunctionsNarrowed: Bool
    let explicitSwizzlePreserved: Bool
    let sameWidthPreserved: Bool
    let localAliasPreserved: Bool
    let overloadedFunctionPreserved: Bool
    let scalarArgumentTruncated: Bool
    let scalarArgumentPreserved: Bool
    let untypedArgumentPreserved: Bool
    let mixedWidthArgumentPreserved: Bool
}

private struct LooseBuiltinCompatOutput: Codable {
    let accepted: Bool
    let log10DefineEmitted: Bool
    let vectorLog10Accepted: Bool
    let compoundLiteralBroadcast: Bool
    let scalarSiblingSpelled: Bool
    let untypedCompoundPreserved: Bool
    let intCompoundBroadcast: Bool
    let lerpRewrittenToMix: Bool
    let rsqrtDefineEmitted: Bool
    let exp10DefineEmitted: Bool
    let hlslCallSitesPreserved: Bool
    let fmodDefineEmitted: Bool
    let fmodCallSitesPreserved: Bool
}

private struct MetalReservedTokensOutput: Codable {
    let accepted: Bool
    let orRenamedWithUses: Bool
    let andFamilyRenamed: Bool
    let noWholeWordLeft: Bool
    let cleanInputUntouched: Bool
    let collisionExtended: Bool
}

private struct DirectTextureSampleAssignmentOutput: Codable {
    let vec3Narrowed: Bool
    let nestedVec2Narrowed: Bool
    let scalarLodNarrowed: Bool
    let explicitSwizzlePreserved: Bool
    let compoundExpressionPreserved: Bool
    let localOverloadPreserved: Bool
}

private struct CanonicalizerOutput: Codable {
    let arraysCompacted: Bool
    let loopsUnrolled: Bool
    let boundedFrontendAccepted: Bool
    let genericNormalizerAccepted: Bool
    let assignmentNarrowed: Bool
    let smallArrayLoopUnrolled: Bool
    let smallArrayBoundedFrontendAccepted: Bool
    let smallArrayGenericNormalizerAccepted: Bool
    let smallArrayDynamicBoundPreserved: Bool
    let smallArrayOutOfBoundsPreserved: Bool
    let dynamicBoundPreserved: Bool
    let controlFlowPreserved: Bool
    let outOfPrefixPreserved: Bool
    let packedAudioArrayCompacted: Bool
    let packedAudioLoopsUnrolled: Bool
    let packedAudioFrontendAccepted: Bool
    let packedAudioGenericNormalizerAccepted: Bool
    let unresolvedPackedIndexPreserved: Bool
    let mutatedPackedIndexPreserved: Bool
    let helperMutatedPackedIndexPreserved: Bool
    let partialPackedWritePreserved: Bool
    let strictPackedShiftLowered: Bool
    let strictPackedShiftFrontendAccepted: Bool
    let strictPackedDynamicBoundPreserved: Bool
    let crossComponentPackedMismatchPreserved: Bool
}

private func colorTransferName(_ transfer: SceneShaderColorTransfer) -> String {
    switch transfer {
    case .passthrough: return "passthrough"
    case .interpolatedColor: return "interpolatedColor"
    case .straightAlpha: return "straightAlpha"
    case .straightAlphaPreserving: return "straightAlphaPreserving"
    case .premultipliedAlpha: return "premultipliedAlpha"
    case .opaque: return "opaque"
    case .unresolved: return "unresolved"
    default: return "other"
    }
}

@main
private struct GenericShaderArtifactHarness {
    static func main() throws {
        if CommandLine.arguments[1] == "--remainder-request-key-golden" {
            let expected = SceneGenericShaderExpectedColorTransfer(
                .independentAlphaSignalPreserving(textureSlot: 1)
            )!
            let key = SceneResolvedMaterialGenericShaderRequest.key(
                vertexSource: "void main() { /* 顶点 */ }",
                fragmentSource: "void main() { /* fragment */ }",
                outputSemantics: .color, expectedColorTransfer: expected,
                premultipliedColorInputSlots: [2], defaultBoundaryColorSlots: [0, 3],
                colorBoundary: .init(colorInputSlots: [0, 3],
                    outputRepresentation: .premultipliedAlpha, signalPassthroughSlot: 0),
                boundTextureSlots: [0, 3, 7]
            )
            FileHandle.standardOutput.write(Data(key.utf8))
            return
        }
        if CommandLine.arguments[1] == "--numeric-expression" {
            func evaluate(_ source: String) -> Double? {
                var expression = SceneAuthoredShaderConstantNumericExpression(
                    source
                ) { _ in nil }
                return expression.parse()
            }
            let output = NumericExpressionOutput(
                additiveBeforeShift: evaluate("1 + 2 << 1"),
                shiftBeforeBitwiseAnd: evaluate("7 & 3 + 1"),
                parenthesizedShift: evaluate("(1 + 2) << 1"),
                invalidFractionalShiftRejected: evaluate("1.5 << 1") == nil
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--backend-canonicalizer" {
            let vertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 v_TexCoord;",
                "varying vec3 v_Mask;",
                "varying vec3 v_Colors[24];",
                "varying vec3 v_Settings[24];",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_TexCoord = a_TexCoord;",
                "    v_Mask = vec3(a_TexCoord, 1.0);",
                "    for (int i = 0; i < int(float(24) * 0.25); ++i) v_Settings[i] = vec3(0.0);",
                "    v_Colors[0] = vec3(0.0); v_Colors[1] = vec3(0.1);",
                "    v_Colors[2] = vec3(0.2); v_Colors[3] = vec3(0.3);",
                "    v_Colors[4] = vec3(0.4); v_Colors[5] = vec3(0.5);",
                "}",
            ].joined(separator: "\n")
            let fragment = [
                "varying vec2 v_TexCoord;",
                "varying vec3 v_Mask;",
                "varying vec3 v_Colors[24];",
                "varying vec3 v_Settings[24];",
                "void main() {",
                "    float nColors = float(24) * 0.25;",
                "    vec3 color = vec3(0.0);",
                "    for (int i = 0; i < int(nColors); ++i) {",
                "        /* A comment brace } must not terminate the loop body. */",
                "        color += v_Colors[i] + v_Settings[i] * float(i);",
                "    }",
                "    vec2 norm = step(0.5, abs(v_Mask - 0.5));",
                "    gl_FragColor = vec4(color + vec3(norm, 0.0), 1.0);",
                "}",
            ].joined(separator: "\n")
            let canonical = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: vertex,
                fragment: fragment
            )
            let bounded = SceneAuthoredShaderFrontend.compile(
                vertexSource: canonical.vertex,
                fragmentSource: canonical.fragment
            )
            let normalized: SceneGenericShaderSourceNormalizer.Pair?
            switch SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: canonical.vertex,
                fragmentSource: canonical.fragment,
                maximumStageSourceBytes: 64 * 1_024
            ) {
            case let .success(pair): normalized = pair
            case .failure: normalized = nil
            }
            let dynamicVertex = vertex.replacingOccurrences(
                of: "int(float(24) * 0.25)",
                with: "g_Count"
            ).replacingOccurrences(
                of: "attribute vec3 a_Position;",
                with: "uniform int g_Count;\nattribute vec3 a_Position;"
            )
            let dynamic = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: dynamicVertex,
                fragment: fragment
            )
            let controlVertex = vertex.replacingOccurrences(
                of: "v_Settings[i] = vec3(0.0);",
                with: "{ v_Settings[i] = vec3(0.0); break; }"
            )
            let controlled = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: controlVertex,
                fragment: fragment
            )
            let prefixVertex = vertex.replacingOccurrences(
                of: "v_Colors[5] = vec3(0.5);",
                with: "v_Colors[5] = vec3(0.5); v_Colors[20] = vec3(1.0);"
            )
            let prefix = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: prefixVertex,
                fragment: fragment
            )
            let smallVertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 v_Samples[4];",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_Samples[0] = a_TexCoord - vec2(0.1);",
                "    v_Samples[1] = a_TexCoord + vec2(0.1, -0.1);",
                "    v_Samples[2] = a_TexCoord + vec2(-0.1, 0.1);",
                "    v_Samples[3] = a_TexCoord + vec2(0.1);",
                "}",
            ].joined(separator: "\n")
            let smallFragment = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_Samples[4];",
                "void main() {",
                "    vec4 total = vec4(0.0);",
                "    for (int i = 0; i < 4; ++i) {",
                "        total += texSample2D(g_Texture0, v_Samples[i]) * 0.25;",
                "    }",
                "    gl_FragColor = total;",
                "}",
            ].joined(separator: "\n")
            let small = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: smallVertex,
                fragment: smallFragment
            )
            let smallBounded = SceneAuthoredShaderFrontend.compile(
                vertexSource: small.vertex,
                fragmentSource: small.fragment
            )
            let smallNormalized: SceneGenericShaderSourceNormalizer.Pair?
            switch SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: small.vertex,
                fragmentSource: small.fragment,
                maximumStageSourceBytes: 64 * 1_024
            ) {
            case let .success(pair): smallNormalized = pair
            case .failure: smallNormalized = nil
            }
            let smallDynamicSource = smallFragment.replacingOccurrences(
                of: "i < 4", with: "i < g_Count"
            ).replacingOccurrences(
                of: "uniform sampler2D g_Texture0;",
                with: "uniform int g_Count;\nuniform sampler2D g_Texture0;"
            )
            let smallDynamic = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: smallVertex,
                fragment: smallDynamicSource
            )
            let smallOutOfBoundsSource = smallFragment.replacingOccurrences(
                of: "i < 4", with: "i < 5"
            )
            let smallOutOfBounds = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: smallVertex,
                fragment: smallOutOfBoundsSource
            )
            let packedVertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec4 audioValue[32];",
                "void main() {",
                "    int i;",
                "    for (i = 0; i < 32; i += 4) {",
                "        audioValue[uint(i) / uint(4)] = vec4(float(i));",
                "    }",
                "    gl_Position = vec4(a_Position, 1.0);",
                "}",
            ].joined(separator: "\n")
            let packedFragment = [
                "varying vec4 audioValue[32];",
                "void main() {",
                "    float f; float amp = 0.0;",
                "    if (amp >= 0.0) {",
                "    for (int i = 0; i < 32; i += 1) {",
                "        f = float(i);",
                "        amp += audioValue[int(f * 0.25)][i % int(4)];",
                "    }",
                "    }",
                "    gl_FragColor = vec4(amp);",
                "}",
            ].joined(separator: "\n")
            let packed = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: packedVertex,
                fragment: packedFragment
            )
            let packedFrontend = SceneAuthoredShaderFrontend.compile(
                vertexSource: packed.vertex,
                fragmentSource: packed.fragment
            )
            let packedNormalized: SceneGenericShaderSourceNormalizer.Pair?
            switch SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: packed.vertex,
                fragmentSource: packed.fragment,
                maximumStageSourceBytes: 64 * 1_024
            ) {
            case let .success(pair): packedNormalized = pair
            case .failure: packedNormalized = nil
            }
            let strictPackedVertex = [
                "attribute vec3 a_Position;",
                "varying vec4 audioValue[32];",
                "void main() {",
                "    for (int i = 0; i < 32; i += 4) {",
                "        audioValue[i >> 2] = vec4(float(i));",
                "    }",
                "    gl_Position = vec4(a_Position, 1.0);",
                "}",
            ].joined(separator: "\n")
            let strictPackedFragment = [
                "varying vec4 audioValue[32];",
                "void main() {",
                "    float amp = 0.0;",
                "    for (int i = 0; i < 32; i++) {",
                "        amp += audioValue[i >> 2][i & 3];",
                "    }",
                "    gl_FragColor = vec4(amp);",
                "}",
            ].joined(separator: "\n")
            let strictPacked = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: strictPackedVertex,
                fragment: strictPackedFragment
            )
            let strictPackedFrontend = SceneAuthoredShaderFrontend.compile(
                vertexSource: strictPacked.vertex,
                fragmentSource: strictPacked.fragment
            )
            let strictPackedDynamic = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: strictPackedVertex,
                fragment: strictPackedFragment
                    .replacingOccurrences(of: "i < 32", with: "i < g_Count")
                    .replacingOccurrences(
                        of: "varying vec4 audioValue[32];",
                        with: "uniform int g_Count;\nvarying vec4 audioValue[32];"
                    )
            )
            // A packed interface element is a vec4. Writing only `.x` in the
            // vertex stage must not authorize a fragment read of `.y`; the
            // canonicalizer must retain the original wide array and loops.
            let crossComponentVertex = [
                "attribute vec3 a_Position;",
                "varying vec4 audioValue[32];",
                "void main() {",
                "    for (int i = 0; i < 32; i += 4) {",
                "        audioValue[i >> 2].x = float(i);",
                "    }",
                "    gl_Position = vec4(a_Position, 1.0);",
                "}",
            ].joined(separator: "\n")
            let crossComponentFragment = [
                "varying vec4 audioValue[32];",
                "void main() {",
                "    float amp = 0.0;",
                "    for (int i = 0; i < 32; i++) {",
                "        amp += audioValue[i >> 2].y;",
                "    }",
                "    gl_FragColor = vec4(amp);",
                "}",
            ].joined(separator: "\n")
            let crossComponent = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: crossComponentVertex,
                fragment: crossComponentFragment
            )
            let unresolvedPacked = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: packedVertex,
                fragment: packedFragment.replacingOccurrences(
                    of: "f = float(i);",
                    with: "f = float(i) + g_Offset;"
                ).replacingOccurrences(
                    of: "varying vec4 audioValue[32];",
                    with: "uniform float g_Offset;\nvarying vec4 audioValue[32];"
                )
            )
            let mutatedPacked = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: packedVertex,
                fragment: packedFragment.replacingOccurrences(
                    of: "f = float(i);",
                    with: "f = float(i); f += 1.0;"
                )
            )
            let helperMutatedPacked = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: packedVertex,
                fragment: packedFragment.replacingOccurrences(
                    of: "void main() {",
                    with: "void bump(inout float value) { value += 1.0; }\nvoid main() {"
                ).replacingOccurrences(
                    of: "f = float(i);",
                    with: "f = float(i); bump(f);"
                )
            )
            let partialPacked = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: packedVertex.replacingOccurrences(
                    of: "i < 32", with: "i < 28"
                ),
                fragment: packedFragment
            )
            let output = CanonicalizerOutput(
                arraysCompacted:
                    canonical.vertex.contains("v_Colors[6]")
                    && canonical.fragment.contains("v_Settings[6]"),
                loopsUnrolled:
                    !canonical.vertex.contains("for (")
                    && !canonical.fragment.contains("for ("),
                boundedFrontendAccepted:
                    bounded.diagnostics.isEmpty && bounded.program != nil,
                genericNormalizerAccepted: normalized != nil,
                assignmentNarrowed:
                    normalized?.fragment.contains(").xy") == true,
                smallArrayLoopUnrolled:
                    !small.fragment.contains("for (")
                    && (0 ..< 4).allSatisfy {
                        small.fragment.contains("v_Samples[\($0)]")
                    },
                smallArrayBoundedFrontendAccepted:
                    smallBounded.diagnostics.isEmpty && smallBounded.program != nil,
                smallArrayGenericNormalizerAccepted: smallNormalized != nil,
                smallArrayDynamicBoundPreserved:
                    smallDynamic.fragment.contains("v_Samples[i]")
                    && smallDynamic.fragment.contains("g_Count"),
                smallArrayOutOfBoundsPreserved:
                    smallOutOfBounds.fragment.contains("v_Samples[i]")
                    && smallOutOfBounds.fragment.contains("i < 5"),
                dynamicBoundPreserved:
                    dynamic.vertex.contains("v_Settings[24]")
                    && dynamic.vertex.contains("g_Count"),
                controlFlowPreserved:
                    controlled.vertex.contains("break")
                    && controlled.vertex.contains("v_Settings[24]"),
                outOfPrefixPreserved:
                    prefix.vertex.contains("v_Colors[24]")
                    && prefix.vertex.contains("v_Colors[20]"),
                packedAudioArrayCompacted:
                    packed.vertex.contains("audioValue[8]")
                    && packed.fragment.contains("audioValue[8]"),
                packedAudioLoopsUnrolled:
                    !packed.vertex.contains("for (")
                    && !packed.fragment.contains("for ("),
                packedAudioFrontendAccepted:
                    packedFrontend.diagnostics.isEmpty && packedFrontend.program != nil,
                packedAudioGenericNormalizerAccepted: packedNormalized != nil,
                unresolvedPackedIndexPreserved:
                    unresolvedPacked.fragment.contains("audioValue[32]")
                    && unresolvedPacked.fragment.contains("for ("),
                mutatedPackedIndexPreserved:
                    mutatedPacked.fragment.contains("audioValue[32]")
                    && mutatedPacked.fragment.contains("for ("),
                helperMutatedPackedIndexPreserved:
                    helperMutatedPacked.fragment.contains("audioValue[32]")
                    && helperMutatedPacked.fragment.contains("for ("),
                partialPackedWritePreserved:
                    partialPacked.vertex.contains("audioValue[32]")
                    && partialPacked.fragment.contains("audioValue[32]"),
                strictPackedShiftLowered:
                    strictPacked.vertex.contains("audioValue[8]")
                    && strictPacked.fragment.contains("audioValue[8]")
                    && strictPacked.fragment.contains("audioValue[0].x")
                    && strictPacked.fragment.contains("audioValue[7].w")
                    && !strictPacked.fragment.contains("for ("),
                strictPackedShiftFrontendAccepted:
                    strictPackedFrontend.diagnostics.isEmpty
                    && strictPackedFrontend.program != nil,
                strictPackedDynamicBoundPreserved:
                    strictPackedDynamic.fragment.contains("audioValue[32]")
                    && strictPackedDynamic.fragment.contains("i < g_Count")
                    && strictPackedDynamic.fragment.contains("for ("),
                crossComponentPackedMismatchPreserved:
                    crossComponent.vertex.contains("audioValue[32]")
                    && crossComponent.fragment.contains("audioValue[32]")
                    && crossComponent.vertex.contains("for (")
                    && crossComponent.fragment.contains("for (")
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if ["--normalizer-integer-rounding", "--normalizer-source"].contains(CommandLine.arguments[1]) {
            let defaultVertex = [
                "attribute vec3 a_Position;", "attribute vec2 a_TexCoord;",
                "varying vec2 v_TexCoord;",
                "void main() {", "gl_Position = vec4(a_Position, 1.0);",
                "v_TexCoord = a_TexCoord;", "}"
            ].joined(separator: "\n")
            let vertex = CommandLine.arguments.count > 3
                ? try String(contentsOfFile: CommandLine.arguments[3], encoding: .utf8)
                : defaultVertex
            let fragment = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
            let canonical = SceneAuthoredShaderBackendCanonicalizer.canonicalize(vertex: vertex, fragment: fragment)
            let normalized = SceneGenericShaderSourceNormalizer.normalize(vertexSource: canonical.vertex, fragmentSource: canonical.fragment, maximumStageSourceBytes: 64 * 1024)
            var output: [String: String] = ["canonical": canonical.fragment]
            let repeated = SceneAuthoredShaderBackendCanonicalizer.canonicalize(vertex: canonical.vertex, fragment: canonical.fragment)
            output["idempotent"] = String(repeated == canonical)
            switch normalized {
            case let .success(pair): output["vertex"] = pair.vertex; output["fragment"] = pair.fragment
            case let .failure(error): output["error"] = String(describing: error)
            }
            FileHandle.standardOutput.write(try JSONEncoder().encode(output)); return
        }
        if CommandLine.arguments[1] == "--normalizer-typed-mix" {
            let vertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_TexCoord = a_TexCoord;",
                "}",
            ].joined(separator: "\n")
            func normalized(_ expression: String, prelude: [String] = []) -> String {
                let fragment = ([
                    "varying vec2 v_TexCoord;",
                    "uniform sampler2D g_Texture0;",
                ] + prelude + [
                    "void main() {",
                    "    vec4 source = texSample2D(g_Texture0, v_TexCoord);",
                    "    vec3 replacement = vec3(0.25);",
                    "    vec2 replacement2 = vec2(0.5);",
                    "    float weight = 0.5;",
                    "    vec2 invalidWeight = vec2(0.5);",
                    "    \(expression)",
                    "    gl_FragColor = source;",
                    "}",
                ]).joined(separator: "\n")
                switch SceneGenericShaderSourceNormalizer.normalize(
                    vertexSource: vertex,
                    fragmentSource: fragment,
                    maximumStageSourceBytes: 64 * 1_024
                ) {
                case let .success(pair): return pair.fragment
                case .failure: return ""
                }
            }
            let first = normalized(
                "source.rgb = mix(source, replacement, weight);"
            )
            let second = normalized(
                "source.rgb = mix(replacement, source, weight);"
            )
            let vec2 = normalized(
                "source.rg = mix(source, replacement2, weight);"
            )
            let explicit = normalized(
                "source.rgb = mix(source.rgb, replacement, weight);"
            )
            let userDefined = normalized(
                "source.rgb = mix(source, replacement, weight);",
                prelude: [
                    "vec3 mix(vec4 base, vec3 replacement, float weight) {",
                    "    return replacement;",
                    "}",
                ]
            )
            let invalidWeight = normalized(
                "source.rgb = mix(source, replacement, invalidWeight);"
            )
            func canonicalized(_ expression: String, prelude: [String] = []) -> String {
                let fragment = ([
                    "varying vec2 v_TexCoord;",
                    "uniform sampler2D g_Texture0;",
                ] + prelude + [
                    "void main() {",
                    "    vec4 source = texSample2D(g_Texture0, v_TexCoord);",
                    "    vec3 replacement = vec3(0.25);",
                    "    float scalar = 0.5;",
                    "    float weight = 0.5;",
                    "    \(expression)",
                    "    gl_FragColor = source;",
                    "}",
                ]).joined(separator: "\n")
                let canonical = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                    vertex: vertex,
                    fragment: fragment
                )
                switch SceneGenericShaderSourceNormalizer.normalize(
                    vertexSource: canonical.vertex,
                    fragmentSource: canonical.fragment,
                    maximumStageSourceBytes: 64 * 1_024
                ) {
                case let .success(pair): return pair.fragment
                case .failure: return ""
                }
            }
            let scalarFirst = canonicalized(
                "source.rgb = mix(scalar, replacement, 1.0 + weight);"
            )
            let scalarSecond = canonicalized(
                "source.rgb = mix(replacement, scalar, 1.0 + weight);"
            )
            let scalarLiteral = canonicalized(
                "source.rgb = mix(0.25, replacement, weight);"
            )
            let compoundScalar = canonicalized(
                "source.rgb = mix(scalar + weight, replacement, weight);"
            )
            let userDefinedScalar = canonicalized(
                "source.rgb = mix(scalar, replacement, weight);",
                prelude: [
                    "vec3 mix(float base, vec3 replacement, float weight) {",
                    "    return replacement;",
                    "}",
                ]
            )
            let integerLiteral = canonicalized(
                "source.rgb = mix(1, replacement, weight);"
            )
            let unsignedLiteral = canonicalized(
                "source.rgb = mix(1u, replacement, weight);"
            )
            let signedIntegerSwizzle = canonicalized(
                "source.rgb = mix(signedFlags.x, replacement, weight);",
                prelude: ["uniform ivec3 signedFlags;"]
            )
            let unsignedIntegerSwizzle = canonicalized(
                "source.rgb = mix(unsignedFlags.x, replacement, weight);",
                prelude: ["uniform uvec3 unsignedFlags;"]
            )
            let output = TypedMixNormalizationOutput(
                firstWideArgumentNarrowed: first.contains(
                    "source . rgb = mix ( source . xyz , replacement , weight )"
                ) || first.contains(
                    "source.rgb = mix(source.xyz, replacement, weight)"
                ),
                secondWideArgumentNarrowed: second.contains(
                    "mix ( replacement , source . xyz , weight )"
                ) || second.contains(
                    "mix(replacement, source.xyz, weight)"
                ),
                vec2ArgumentNarrowed: vec2.contains(
                    "mix ( source . xy , replacement2 , weight )"
                ) || vec2.contains(
                    "mix(source.xy, replacement2, weight)"
                ),
                explicitSwizzlePreserved:
                    explicit.contains(
                        "source.rgb = mix(source.rgb, replacement, weight)"
                    )
                    && !explicit.contains("source.rgb.xyz"),
                userDefinedMixPreserved:
                    userDefined.contains("mix(source, replacement, weight)")
                    && !userDefined.contains("mix(source.xyz, replacement, weight)"),
                invalidWeightPreserved:
                    invalidWeight.contains("mix(source, replacement, invalidWeight)")
                    && !invalidWeight.contains("mix(source.xyz, replacement, invalidWeight)"),
                scalarFirstBroadcasted:
                    scalarFirst.contains("mix(vec3(scalar), replacement"),
                scalarSecondBroadcasted:
                    scalarSecond.contains("mix(replacement, vec3(scalar)"),
                scalarLiteralBroadcasted:
                    scalarLiteral.contains("mix(vec3(0.25), replacement"),
                compoundScalarPreserved:
                    compoundScalar.contains("mix(scalar + weight, replacement")
                    && !compoundScalar.contains("vec3(scalar + weight)"),
                userDefinedScalarMixPreserved:
                    userDefinedScalar.contains("mix(scalar, replacement, weight)")
                    && !userDefinedScalar.contains("mix(vec3(scalar), replacement"),
                integerLiteralPreserved:
                    integerLiteral.contains("mix(1, replacement, weight)")
                    && !integerLiteral.contains("mix(vec3(1), replacement"),
                unsignedLiteralPreserved:
                    unsignedLiteral.contains("mix(1u, replacement, weight)")
                    && !unsignedLiteral.contains("mix(vec3(1u), replacement"),
                signedIntegerSwizzlePreserved:
                    signedIntegerSwizzle.contains(
                        "mix(signedFlags.x, replacement, weight)"
                    ) && !signedIntegerSwizzle.contains(
                        "mix(vec3(signedFlags.x), replacement"
                    ),
                unsignedIntegerSwizzlePreserved:
                    unsignedIntegerSwizzle.contains(
                        "mix(unsignedFlags.x, replacement, weight)"
                    ) && !unsignedIntegerSwizzle.contains(
                        "mix(vec3(unsignedFlags.x), replacement"
                    )
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--canonicalizer-vector2-arithmetic" {
            let vertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec3 v_TexCoord;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_TexCoord.xy = a_TexCoord;",
                "    v_TexCoord.z = 0.0;",
                "}",
            ].joined(separator: "\n")
            let fragment = [
                "uniform float u_offset;",
                "varying vec3 v_TexCoord;",
                "void main() {",
                "    vec3 local = v_TexCoord;",
                "    float interfaceValue = length(v_TexCoord - CAST2(u_offset));",
                "    float localValue = length(local - CAST2(u_offset));",
                "    float compoundValue = length((v_TexCoord + vec3(0.0)) - CAST2(u_offset));",
                "    gl_FragColor = vec4(interfaceValue + localValue + compoundValue);",
                "}",
            ].joined(separator: "\n")
            let canonical = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: vertex,
                fragment: fragment
            ).fragment
            let output = Vector2ArithmeticOutput(
                interfaceOperandNarrowed:
                    canonical.replacingOccurrences(of: " ", with: "").contains("length((v_TexCoord).xy-CAST2(u_offset))"),
                localOperandNarrowed:
                    canonical.replacingOccurrences(of: " ", with: "").contains("length((local).xy-CAST2(u_offset))"),
                compoundOperandNarrowed:
                    canonical.replacingOccurrences(of: " ", with: "").contains("length(((v_TexCoord+vec3(0.0))).xy-CAST2(u_offset))")
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--canonicalizer-inactive-builtin-overload" {
            let vertexPrefix = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
            ]
            let main = [
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "}",
            ]
            let fragment = "void main() { gl_FragColor = vec4(1.0); }"
            func normalizedVertex(_ helpers: [String], mainBody: [String] = main) -> String? {
                let source = (helpers + vertexPrefix + mainBody).joined(separator: "\n")
                let canonical = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                    vertex: source,
                    fragment: fragment
                )
                switch SceneGenericShaderSourceNormalizer.normalize(
                    vertexSource: canonical.vertex,
                    fragmentSource: canonical.fragment,
                    maximumStageSourceBytes: 64 * 1_024
                ) {
                case let .success(pair): return pair.vertex
                case .failure: return nil
                }
            }
            let inactive = normalizedVertex([
                "mat3 inverse(mat3 value) { return value; }",
                "float retainedHelper(float value) { return value; }",
            ])
            let liveMain = [
                    "void main() {",
                    "    mat3 live = inverse(mat3(1.0));",
                    "    gl_Position = vec4(live[0][0] * a_Position, 1.0);",
                    "}",
                ]
            let live = normalizedVertex(
                ["mat3 inverse(mat3 value) { return value; }"],
                mainBody: liveMain
            )
            let liveSource = ([
                "mat3 inverse(mat3 value) { return value; }",
            ] + vertexPrefix + liveMain).joined(separator: "\n")
            let helperCall = normalizedVertex([
                "mat3 inverse(mat3 value) { return value; }",
                "mat3 retainedCaller(mat3 value) { return inverse(value); }",
            ])
            let nestedCall = normalizedVertex([
                "mat3 inverse(mat3 value) { return value; }",
                "mat3 squareToQuad(vec2 value) { return mat3(value.x); }",
            ], mainBody: [
                "void main() {",
                "    mat3 live = inverse(squareToQuad(a_TexCoord));",
                "    gl_Position = vec4(live[0][0] * a_Position, 1.0);",
                "}",
            ])
            let mixedMatrixCall = ([
                "mat3 inverse(mat3 value) { return value; }",
                "uniform mat4 g_Matrix;",
            ] + vertexPrefix + [
                "void main() {",
                "    mat4 live = inverse(g_Matrix);",
                "    gl_Position = live * vec4(a_Position, 1.0);",
                "}",
            ]).joined(separator: "\n")
            let commentOnly = normalizedVertex([
                "mat3 inverse(mat3 value) { return value; }",
                "// inverse(mat3(1.0)) is not an authored call.",
            ])
            let inactiveInvalidBody = [
                "mat3 inverse(mat3 value) {",
                "    return undefinedHelper(value);",
                "}",
            ].joined(separator: "\n")
            let directSource = ([
                "mat3 inverse(mat3 value) {",
                "    return value;",
                "}",
            ] + vertexPrefix + main).joined(separator: "\n")
            let directlyCanonical =
                SceneGenericShaderInactiveBuiltinOverloadCanonicalizer
                    .rewrite(directSource)
            let invalidBodyCanonical =
                SceneGenericShaderInactiveBuiltinOverloadCanonicalizer
                    .rewrite(inactiveInvalidBody)
            let nonTarget = "float inverse(float value) { return value; }"
            let nonExactParameter =
                "mat3 inverse(mat3 value[]) { return value[0]; }"
            let replacementCollision =
                "float mwxInactiveInverse = 0.0;\n" + directSource
            let directiveSource = "#define CALL inverse\n" + directSource
            let prototypeSource = "mat3 inverse(mat3 value);\n" + directSource
            let canonicalKey = SceneResolvedMaterialGenericShaderRequest.key(
                vertexSource: directlyCanonical,
                fragmentSource: fragment,
                outputSemantics: .color,
                expectedColorTransfer: nil,
                premultipliedColorInputSlots: []
            )
            let authoredKey = SceneResolvedMaterialGenericShaderRequest.key(
                vertexSource: directSource,
                fragmentSource: fragment,
                outputSemantics: .color,
                expectedColorTransfer: nil,
                premultipliedColorInputSlots: []
            )
            let output: [String: Bool] = [
                "inactiveDefinitionRenamed":
                    inactive?.contains("mat3 mwxInactiveInverse") == true
                    && inactive?.contains("mat3 inverse") == false,
                "unrelatedDeadHelperRetained":
                    inactive?.contains("retainedHelper") == true,
                "liveDefinitionAndCallRenamed":
                    live?.components(separatedBy: "mwxInactiveInverse").count == 3
                    && live?.contains("mat3 inverse") == false,
                "liveSourceRewritten":
                    SceneGenericShaderInactiveBuiltinOverloadCanonicalizer
                        .rewrite(liveSource) != liveSource,
                "typedHelperCallRenamed":
                    helperCall?.components(separatedBy: "mwxInactiveInverse").count == 3,
                "nestedMat3CallRenamed":
                    nestedCall?.components(separatedBy: "mwxInactiveInverse").count == 3,
                "mat4BuiltinCallPreservesSource":
                    SceneGenericShaderInactiveBuiltinOverloadCanonicalizer
                        .rewrite(mixedMatrixCall) == mixedMatrixCall,
                "commentCallDoesNotRetainAuthoredName":
                    commentOnly?.contains("mat3 mwxInactiveInverse") == true,
                "invalidBodyPreserved":
                    invalidBodyCanonical.contains("undefinedHelper(value)"),
                "nonTargetSignaturePreserved":
                    SceneGenericShaderInactiveBuiltinOverloadCanonicalizer
                        .rewrite(nonTarget) == nonTarget,
                "nonExactParameterPreserved":
                    SceneGenericShaderInactiveBuiltinOverloadCanonicalizer
                        .rewrite(nonExactParameter) == nonExactParameter,
                "replacementCollisionPreserved":
                    SceneGenericShaderInactiveBuiltinOverloadCanonicalizer
                        .rewrite(replacementCollision) == replacementCollision,
                "directivePreserved":
                    SceneGenericShaderInactiveBuiltinOverloadCanonicalizer
                        .rewrite(directiveSource) == directiveSource,
                "prototypePreserved":
                    SceneGenericShaderInactiveBuiltinOverloadCanonicalizer
                        .rewrite(prototypeSource) == prototypeSource,
                "lineCountPreserved": directlyCanonical.split(
                    separator: "\n",
                    omittingEmptySubsequences: false
                ).count == directSource.split(
                    separator: "\n",
                    omittingEmptySubsequences: false
                ).count,
                "requestIdentityChanged": canonicalKey != authoredKey,
            ]
            FileHandle.standardOutput.write(
                try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
            )
            return
        }
        if CommandLine.arguments[1] == "--normalizer-varying-link" {
            let vertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 v_Live;",
                "varying vec2 v_Optional;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_Live = a_TexCoord;",
                "    v_Optional = a_TexCoord;",
                "}",
            ].joined(separator: "\n")
            let deadFragment = [
                "varying vec2 v_Live;",
                "varying vec4 v_Optional;",
                "void main() { gl_FragColor = vec4(v_Live, 0.0, 1.0); }",
            ].joined(separator: "\n")
            let liveFragment = deadFragment.replacingOccurrences(
                of: "vec4(v_Live, 0.0, 1.0)",
                with: "v_Optional"
            )
            // A wider optional declaration that is only *mentioned* in a comment
            // must not count as a reference: the masked word probe keeps the
            // stage-shape admission from letting dead metadata revoke the shader.
            let commentOnlyFragment = [
                "varying vec2 v_Live;",
                "varying vec4 v_Optional;",
                "void main() {",
                "    // v_Optional drops out of the fragment interface",
                "    gl_FragColor = vec4(v_Live, 0.0, 1.0);",
                "}",
            ].joined(separator: "\n")
            let commentedLocalFragment = [
                "varying vec4 v_Commented;",
                "void main() {",
                "    // vec4 v_Commented = v_Commented;",
                "    gl_FragColor = v_Commented;",
                "}",
            ].joined(separator: "\n")
            let commentedLocalMismatchRejected: Bool
            switch SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: vertex.replacingOccurrences(
                    of: "varying vec2 v_Optional;",
                    with: "varying vec2 v_Optional;\nvarying vec2 v_Commented;"
                ).replacingOccurrences(
                    of: "v_Optional = a_TexCoord;",
                    with: "v_Optional = a_TexCoord;\n    v_Commented = a_TexCoord;"
                ),
                fragmentSource: commentedLocalFragment,
                maximumStageSourceBytes: 64 * 1_024
            ) {
            case .failure(.varyingUnsupported): commentedLocalMismatchRejected = true
            case .failure: commentedLocalMismatchRejected = false
            case .success: commentedLocalMismatchRejected = false
            }
            let dead: SceneGenericShaderSourceNormalizer.Pair?
            switch SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: vertex,
                fragmentSource: deadFragment,
                maximumStageSourceBytes: 64 * 1_024
            ) {
            case let .success(pair): dead = pair
            case .failure: dead = nil
            }
            let atlas = try? SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: vertex.replacingOccurrences(of: "v_Live = a_TexCoord;",
                    with: "v_Live = a_TexCoord + a_Position.xy;"),
                fragmentSource: deadFragment, maximumStageSourceBytes: 64 * 1024,
                usesPuppetAtlas: true
            ).get()
            let generated = try? SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: vertex.replacingOccurrences(of: "vec4(a_Position, 1.0)",
                    with: "/* a_Position */ vec4(a_TexCoord.xy * 2.0 - 1.0, 0.0, 1.0)"),
                fragmentSource: deadFragment, maximumStageSourceBytes: 64 * 1024,
                usesPuppetAtlas: true
            ).get()
            let skinSource = """
            uniform mat4x3 g_Bones[BONECOUNT];
            attribute uvec4 a_BlendIndices;
            attribute vec4 a_BlendWeights;

            """ + vertex.replacingOccurrences(of: "v_Live = a_TexCoord;", with:
                "vec3 warped = mul(vec4(a_Position, 1.0), g_Bones[a_BlendIndices.y]); v_Live = warped.xy * a_BlendWeights.y;")
            let skinned = try? SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: skinSource, fragmentSource: deadFragment, maximumStageSourceBytes: 65536,
                usesPuppetAtlas: true
            ).get()
            let nonMesh = try? SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: skinSource, fragmentSource: deadFragment, maximumStageSourceBytes: 65536
            ).get()
            let commentOnlyDeclarationAccepted: Bool
            let commentOnlyDeclarationPruned: Bool
            switch SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: vertex,
                fragmentSource: commentOnlyFragment,
                maximumStageSourceBytes: 64 * 1_024
            ) {
            case let .success(pair):
                commentOnlyDeclarationAccepted = true
                // Declaration presence, not name presence: the comment text stays
                // in the emitted source either way.
                commentOnlyDeclarationPruned = !pair.fragment.contains("in vec4 v_Optional")
            case .failure:
                commentOnlyDeclarationAccepted = false
                commentOnlyDeclarationPruned = false
            }
            let liveMismatchRejected: Bool
            switch SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: vertex,
                fragmentSource: liveFragment,
                maximumStageSourceBytes: 64 * 1_024
            ) {
            case .success: liveMismatchRejected = false
            case .failure(.varyingUnsupported): liveMismatchRejected = true
            case .failure: liveMismatchRejected = false
            }
            let prefixVertex = vertex
                .replacingOccurrences(of: "varying vec2 v_Live;", with: "varying vec4 v_Live;")
                .replacingOccurrences(of: "v_Live = a_TexCoord;", with: "v_Live = vec4(a_TexCoord, 0.0, 1.0);")
            let prefixFragment = [
                "varying vec2 v_Live;",
                "void main() { vec2 prefixCopy = v_Live; gl_FragColor = vec4(prefixCopy, 0.0, 1.0); }",
            ].joined(separator: "\n")
            let prefix = SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: prefixVertex,
                fragmentSource: prefixFragment,
                maximumStageSourceBytes: 64 * 1_024
            )
            let suffix = SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: prefixVertex,
                fragmentSource: prefixFragment.replacingOccurrences(
                    of: "vec2 prefixCopy = v_Live", with: "vec2 prefixCopy = v_Live.z"
                ),
                maximumStageSourceBytes: 64 * 1_024
            )
            let zeroFillVertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec4 v_Live;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_Live.xy = a_TexCoord;",
                "}",
            ].joined(separator: "\n")
            let zeroFillFragment = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_Live;",
                "void main() {",
                "    vec4 scene = texSample2D(g_Texture0, v_Live);",
                "    float mask = texSample2D(g_Texture0, v_Live.zw).r;",
                "    gl_FragColor = vec4(scene.rgb * mask, scene.a);",
                "}",
            ].joined(separator: "\n")
            let zeroFill = SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: zeroFillVertex,
                fragmentSource: zeroFillFragment,
                maximumStageSourceBytes: 64 * 1_024
            )
            let textureVertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec4 renamedCarrier;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    renamedCarrier.xy = a_TexCoord;",
                "}",
            ].joined(separator: "\n")
            let textureFragment = [
                "uniform sampler2D g_Texture3;",
                "varying vec2 renamedCarrier;",
                "void main() {",
                "    vec4 sampled = texSample2D(g_Texture3, renamedCarrier.xy);",
                "    vec2 localCopy = renamedCarrier;",
                "    gl_FragColor = sampled + vec4(localCopy, 0.0, 0.0);",
                "}",
            ].joined(separator: "\n")
            let textureBounded = SceneAuthoredShaderFrontend.compile(
                vertexSource: textureVertex,
                fragmentSource: textureFragment
            )
            let textureGeneric = SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: textureVertex,
                fragmentSource: textureFragment,
                maximumStageSourceBytes: 64 * 1_024
            )
            let unknownFragment = [
                "varying vec2 renamedCarrier;",
                "vec2 unknownHelper(vec2 value) { return value; }",
                "void main() {",
                "    gl_FragColor = vec4(unknownHelper(renamedCarrier.xy), 0.0, 1.0);",
                "}",
            ].joined(separator: "\n")
            let unknownBounded = SceneAuthoredShaderFrontend.compile(
                vertexSource: textureVertex,
                fragmentSource: unknownFragment
            )
            let unknownGeneric = SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: textureVertex,
                fragmentSource: unknownFragment,
                maximumStageSourceBytes: 64 * 1_024
            )
            let reverseVertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 feedback;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    feedback.x = a_TexCoord.x;",
                "    feedback.y = a_TexCoord.y;",
                "}",
            ].joined(separator: "\n")
            let reverseFragment = [
                "varying vec3 feedback;",
                "void main() {",
                "    float rate = step(feedback.x, 1.0) + feedback.y;",
                "    gl_FragColor = vec4(rate);",
                "}",
            ].joined(separator: "\n")
            let reverseBounded = SceneAuthoredShaderFrontend.compile(
                vertexSource: reverseVertex,
                fragmentSource: reverseFragment
            )
            let reverseGeneric = SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: reverseVertex,
                fragmentSource: reverseFragment,
                maximumStageSourceBytes: 64 * 1_024
            )
            let reverseSuffixFragment = reverseFragment.replacingOccurrences(
                of: "feedback.y;", with: "feedback.z;"
            )
            let reverseSuffixBounded = SceneAuthoredShaderFrontend.compile(
                vertexSource: reverseVertex,
                fragmentSource: reverseSuffixFragment
            )
            let reverseSuffixGeneric = SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: reverseVertex,
                fragmentSource: reverseSuffixFragment,
                maximumStageSourceBytes: 64 * 1_024
            )
            let output = VaryingLinkOutput(
                puppetUsesMeshInputs: atlas?.vertexPositionInput == .puppetAtlas
                    && skinned?.vertexPositionInput == .skinnedAtlas && nonMesh == nil
                    && atlas?.vertex.contains("in vec3 a_Position") == true
                    && atlas?.vertex.contains("in vec2 a_TexCoord") == true
                    && atlas?.vertex.contains("gl_VertexIndex") == false
                    && dead?.vertex.contains("gl_VertexIndex") == true,
                uvGeneratedMeshKeepsLayerPosition: generated?.vertexPositionInput == .puppetLayer
                    && generated?.vertex.contains("a_TexCoord.xy * 2.0 - 1.0") == true
                    && generated?.vertex.contains("gl_VertexIndex") == false,
                deadMismatchAccepted: dead != nil,
                deadFragmentInterfaceRemoved:
                    dead?.fragment.contains("in vec4 v_Optional") == false,
                liveMismatchRejected: liveMismatchRejected,
                commentedLocalDeclarationDoesNotHideLiveVarying:
                    commentedLocalMismatchRejected,
                commentOnlyDeclarationDoesNotRevokeShader:
                    commentOnlyDeclarationAccepted,
                commentOnlyDeclarationPruned:
                    commentOnlyDeclarationPruned,
                strictPrefixAccepted: {
                    guard case let .success(pair) = prefix else { return false }
                    return pair.fragment.contains("in vec4 v_Live;")
                        && pair.fragment.contains("v_Live.xy")
                }(),
                textureCoordinateBoundedAccepted:
                    textureBounded.diagnostics.isEmpty
                    && textureBounded.program != nil,
                textureCoordinateBoundedSlot3:
                    textureBounded.program?.textureBindings.map(\.slot) == [3]
                    && textureBounded.program?.metalSource.contains(
                        "mwxInput.renamedCarrier.xy"
                    ) == true,
                textureCoordinateGenericAccepted: {
                    guard case let .success(pair) = textureGeneric else { return false }
                    return pair.fragment.contains("in vec4 renamedCarrier;")
                        && pair.fragment.contains("renamedCarrier.xy")
                }(),
                textureCoordinateGenericSlot3: {
                    guard case let .success(pair) = textureGeneric else { return false }
                    return pair.fragment.contains("g_Texture3")
                }(),
                declaredHelperPrefixAccepted: {
                    guard unknownBounded.diagnostics.isEmpty, unknownBounded.program != nil,
                          case .success = unknownGeneric else { return false }
                    return true
                }(),
                undefinedHelperRejected: {
                    let missing = SceneAuthoredShaderFrontend.compile(
                        vertexSource: textureVertex, fragmentSource: unknownFragment.replacingOccurrences(
                            of: "vec2 unknownHelper(vec2 value) { return value; }", with: ""))
                    return missing.program == nil && !missing.diagnostics.isEmpty
                }(),
                suffixReadRejected: {
                    if case .failure(.varyingUnsupported) = suffix { return true }
                    return false
                }(),
                zeroFillGenericAccepted: {
                    guard case let .success(pair) = zeroFill else { return false }
                    return pair.fragment.contains("in vec4 v_Live;")
                        && pair.vertex.contains("v_Live.zw = vec2(0.0, 0.0);")
                }(),
                reversePrefixBoundedAccepted:
                    reverseBounded.diagnostics.isEmpty
                    && reverseBounded.program != nil
                    && reverseBounded.program?.metalSource.contains(
                        "float2 feedback [[user(locn0)]]"
                    ) == true,
                reversePrefixGenericAccepted: {
                    guard case let .success(pair) = reverseGeneric else { return false }
                    return pair.vertex.contains("out vec2 feedback")
                        && pair.fragment.contains("in vec2 feedback")
                        && pair.fragment.contains("feedback.x")
                        && pair.fragment.contains("feedback.y")
                }(),
                reversePrefixSuffixRejectedByBoth:
                    reverseSuffixBounded.diagnostics.map({ $0.code })
                        .contains(.stageLinkMismatch)
                    && {
                        if case .failure(.varyingUnsupported) = reverseSuffixGeneric {
                            return true
                        }
                        return false
                    }()
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--normalizer-varying-readonly-builtins" {
            let vertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec4 renamedCarrier;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    renamedCarrier.xy = a_TexCoord;",
                "}",
            ].joined(separator: "\n")
            let declarations = "uniform sampler2D g_Texture3;\nuniform float g_Time;\nvarying vec2 renamedCarrier;\n"
            let fragment = declarations + [
                "void main() {",
                "    vec4 sampled = texSample2D(g_Texture3, renamedCarrier);",
                "    vec2 localCopy = renamedCarrier;",
                "    renamedCarrier.x += fmod(g_Time, 6.28) * 0.2;",
                "    float mask = pow(saturate(1.0 - abs(sin(renamedCarrier.x * 10.0) - renamedCarrier.y)), 2.0);",
                "    gl_FragColor = sampled + vec4(localCopy * mask, 0.0, 0.0);",
                "}",
            ].joined(separator: "\n")
            let normalized = SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: vertex,
                fragmentSource: fragment,
                maximumStageSourceBytes: 64 * 1_024
            )
            let bounded = SceneAuthoredShaderFrontend.compile(
                vertexSource: vertex,
                fragmentSource: fragment
            )
            var output: [String: Bool] = [
                "pureBuiltinsBoundedAccepted": bounded.diagnostics.isEmpty
                    && bounded.program != nil,
                "pureBuiltinsGenericAccepted": false,
                "mainMutationPreserved": false,
                "prefixValueCopyPreserved": false,
                "unusedSuffixNotFilled": false,
            ]
            if case let .success(pair) = normalized {
                output["pureBuiltinsGenericAccepted"] = true
                output["mainMutationPreserved"] = pair.fragment.contains(
                    "mwxMutable_renamedCarrier.x += fmod(g_Time, 6.28)"
                ) && pair.fragment.contains("sin(mwxMutable_renamedCarrier.x")
                output["prefixValueCopyPreserved"] = pair.fragment.contains(
                    "vec2 localCopy = mwxMutable_renamedCarrier.xy;"
                )
                output["unusedSuffixNotFilled"] = !pair.vertex.contains("MWX zero-fill")
            }
            let safeControlBodies: [String: String] = [
                "ifControlAccepted": "if (vec2(renamedCarrier.xy).x > 0.5) { localCopy *= 0.5; }",
                "forControlAccepted": "for (int i = 0; i < 2 && renamedCarrier.x > 0.5; i++) { localCopy *= 0.5; }",
                "whileControlAccepted": "int i = 0; while (i < 2 && renamedCarrier.x > 0.5) { localCopy *= 0.5; i++; }",
            ]
            for (name, body) in safeControlBodies {
                let candidate = declarations + "void main() { vec2 localCopy = renamedCarrier; " + body + " gl_FragColor = vec4(localCopy, 0.0, 1.0); }"
                let boundedResult = SceneAuthoredShaderFrontend.compile(vertexSource: vertex, fragmentSource: candidate)
                let genericResult = SceneGenericShaderSourceNormalizer.normalize(vertexSource: vertex, fragmentSource: candidate, maximumStageSourceBytes: 64 * 1_024)
                // Loop execution bounds have a separate admission owner; this
                // gate checks the shared stage-link proof only.
                if case .success = genericResult {
                    output[name] = !boundedResult.diagnostics.map(\.code).contains(.stageLinkMismatch)
                } else { output[name] = false }
            }
            let shadow = declarations + "vec2 helper(vec2 renamedCarrier) { return sin(renamedCarrier); }\nvoid main() { vec2 localCopy = renamedCarrier; gl_FragColor = vec4(helper(localCopy), 0.0, 1.0); }"
            output["parameterShadowBoundedRejected"] = SceneAuthoredShaderFrontend.compile(vertexSource: vertex, fragmentSource: shadow).diagnostics.map(\.code).contains(.stageLinkMismatch)
            let unsafeBodies: [String: String] = [
                "groupedMutationRejectedByBoth": "void helper() { sin((renamedCarrier.xy) += vec2(1.0)); }\nvoid main() { vec2 localCopy = renamedCarrier; helper(); gl_FragColor = vec4(localCopy, 0.0, 1.0); }",
                "groupedPrefixMutationRejectedByBoth": "void helper() { sin(++(renamedCarrier.xy)); }\nvoid main() { vec2 localCopy = renamedCarrier; helper(); gl_FragColor = vec4(localCopy, 0.0, 1.0); }",

                "shadowSinRejectedByBoth": "vec2 sin(vec2 value) { return value; }\nvoid main() { gl_FragColor = vec4(sin(renamedCarrier.xy), 0.0, 1.0); }",
                "shadowSaturateRejectedByBoth": "vec2 saturate(vec2 value) { return value; }\nvoid main() { gl_FragColor = vec4(saturate(renamedCarrier.xy), 0.0, 1.0); }",
                "shadowConstructorRejectedByBoth": "vec2 vec2(vec2 value) { return value; }\nvoid main() { gl_FragColor = vec4(vec2(renamedCarrier.xy), 0.0, 1.0); }",
                "unknownAroundConstructorRejectedByBoth": "vec2 unknownHelper(vec2 value) { return value; }\nvoid main() { gl_FragColor = vec4(unknownHelper(vec2(renamedCarrier.xy)), 0.0, 1.0); }",
                "unknownAroundTextureRejectedByBoth": "vec4 unknownHelper(vec4 value) { return value; }\nvoid main() { gl_FragColor = unknownHelper(texSample2D(g_Texture3, renamedCarrier)); }",
                "outRejectedByBoth": "void capture(out vec2 value) { value = vec2(0.0); }\nvoid main() { capture(renamedCarrier.xy); gl_FragColor = vec4(1.0); }",
                "inoutRejectedByBoth": "void mutate(inout vec2 value) { value = vec2(0.0); }\nvoid main() { mutate(renamedCarrier.xy); gl_FragColor = vec4(1.0); }",
            ]
            for (name, body) in unsafeBodies {
                let candidate = declarations + body
                let boundedResult = SceneAuthoredShaderFrontend.compile(
                    vertexSource: vertex,
                    fragmentSource: candidate
                )
                let genericResult = SceneGenericShaderSourceNormalizer.normalize(
                    vertexSource: vertex,
                    fragmentSource: candidate,
                    maximumStageSourceBytes: 64 * 1_024
                )
                if case .failure(.varyingUnsupported) = genericResult {
                    output[name] = boundedResult.diagnostics.map(\.code)
                        .contains(.stageLinkMismatch)
                } else {
                    output[name] = false
                }
            }
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--normalizer-mutable-fragment-varying" {
            let vertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_TexCoord = a_TexCoord;",
                "}",
            ].joined(separator: "\n")
            func normalized(_ fragment: String) -> Result<
                SceneGenericShaderSourceNormalizer.Pair,
                SceneGenericShaderSourceNormalizer.Failure
            > {
                SceneGenericShaderSourceNormalizer.normalize(
                    vertexSource: vertex,
                    fragmentSource: fragment,
                    maximumStageSourceBytes: 64 * 1_024
                )
            }
            let mutable = normalized([
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    v_TexCoord.y = 1.0 - v_TexCoord.y;",
                "    v_TexCoord += vec2(0.25);",
                "    gl_FragColor = vec4(v_TexCoord, 0.0, 1.0);",
                "}",
            ].joined(separator: "\n"))
            let helper = normalized([
                "varying vec2 v_TexCoord;",
                "vec2 helper() { return v_TexCoord; }",
                "void main() {",
                "    v_TexCoord.y = 1.0 - v_TexCoord.y;",
                "    gl_FragColor = vec4(helper(), 0.0, 1.0);",
                "}",
            ].joined(separator: "\n"))
            let arrayVertex = vertex.replacingOccurrences(
                of: "varying vec2 v_TexCoord;",
                with: "varying vec2 v_TexCoord[2];"
            ).replacingOccurrences(
                of: "v_TexCoord = a_TexCoord;",
                with: "v_TexCoord[0] = a_TexCoord;"
            )
            let array = SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: arrayVertex,
                fragmentSource: [
                    "varying vec2 v_TexCoord[2];",
                    "void main() {",
                    "    v_TexCoord[0].y = 1.0 - v_TexCoord[0].y;",
                    "    gl_FragColor = vec4(v_TexCoord[0], 0.0, 1.0);",
                    "}",
                ].joined(separator: "\n"),
                maximumStageSourceBytes: 64 * 1_024
            )
            let readOnly = normalized([
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    gl_FragColor = vec4(v_TexCoord, 0.0, 1.0);",
                "}",
            ].joined(separator: "\n"))
            let mutableSource: String
            switch mutable {
            case let .success(pair): mutableSource = pair.fragment
            case .failure: mutableSource = ""
            }
            let output = MutableFragmentVaryingOutput(
                mainMutationLowered:
                    mutableSource.contains(
                        "vec2 mwxMutable_v_TexCoord = v_TexCoord;"
                    )
                    && mutableSource.contains(
                        "mwxMutable_v_TexCoord.y = 1.0 - mwxMutable_v_TexCoord.y"
                    )
                    && mutableSource.contains(
                        "mwxMutable_v_TexCoord += vec2(0.25)"
                    ),
                interfacePreserved: mutableSource.contains(
                    "in vec2 v_TexCoord;"
                ),
                helperMutationRejected: {
                    if case .failure(.varyingUnsupported) = helper { return true }
                    return false
                }(),
                arrayMutationRejected: {
                    if case .failure(.varyingUnsupported) = array { return true }
                    return false
                }(),
                readOnlyPreserved: {
                    guard case let .success(pair) = readOnly else { return false }
                    return !pair.fragment.contains("mwxMutable_v_TexCoord")
                }()
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--normalizer-boolean-identifiers" {
            let source = [
                "void main() {",
                "bool enabled = true;",
                "float coverage = 0.75;",
                "int count = 2;",
                "uint index = 1;",
                "coverage *= enabled; count += enabled; index = enabled;",
                "bool copy = enabled;",
                "coverage *= 0.5;",
                "if (enabled) { coverage = 1.0; }",
                "// coverage *= enabled;",
                "float ambiguous = 1.0;",
                "{ bool ambiguous = false; }",
                "coverage *= ambiguous;",
                "}",
            ].joined(separator: "\n")
            let rewritten = SceneGenericShaderBooleanScalarArithmeticNormalizer.rewrite(source)
            let result = [
                "numeric": rewritten.contains("coverage *= float(enabled); count += int(enabled); index = uint(enabled);"),
                "bool": rewritten.contains("bool copy = enabled;"),
                "control": rewritten.contains("if (enabled)"),
                "ordinary": rewritten.contains("coverage *= 0.5;"),
                "comment": rewritten.contains("// coverage *= enabled;"),
                "ambiguous": rewritten.contains("coverage *= ambiguous;"),
                "idempotent": rewritten == SceneGenericShaderBooleanScalarArithmeticNormalizer.rewrite(rewritten),
            ]
            FileHandle.standardOutput.write(try JSONEncoder().encode(result))
            return
        }
        if CommandLine.arguments[1] == "--normalizer-scalar-vector-assignment" {
            let vertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_TexCoord = a_TexCoord;",
                "}",
            ].joined(separator: "\n")
            let fragment = [
                "varying vec2 v_TexCoord;",
                "uniform sampler2D g_Texture0;",
                "uniform vec2 sampleRange;",
                "uniform vec2 shadowOffset;",
                "uniform vec2 parallaxPosition;",
                "uniform vec2 parallaxScale;",
                "uniform vec2 shadowScale;",
                "void main() {",
                "    vec4 source = texSample2D(g_Texture0, v_TexCoord);",
                "    float projected = sampleRange.x * 0.25;",
                "    float interpolated = mix(sampleRange.x, sampleRange.y, 0.5);",
                "    float magnitude = length(sampleRange);",
                "    float indexed = sampleRange[0] * 0.25;",
                "    float left = sampleRange.y * 0.05, right = left;",
                "    float narrowed = sampleRange * 0.5;",
                "    float componentWise = (1 + (abs(shadowOffset) + abs(parallaxPosition * parallaxScale)) * 2) * max(1, abs(shadowScale));",
                "    gl_FragColor = source + projected + interpolated + magnitude + indexed + left + right + narrowed;",
                "}",
            ].joined(separator: "\n")
            let normalized: String
            switch SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: vertex,
                fragmentSource: fragment,
                maximumStageSourceBytes: 64 * 1_024
            ) {
            case let .success(pair): normalized = pair.fragment
            case .failure: normalized = ""
            }
            let booleanSource = [
                "value += upper - lower < 0.0;",
                "value *= coordinate.x > 0.0 && coordinate.x < 1.0;",
                "value *= 0.5;",
                "if (coordinate.x < 0.0) { value = 0.0; }",
                "float frequency = coordinate.x * 64.0;",
                "uint wrapped = frequency % 64;",
                "uint integerOnly = 65 % 64;",
                "float interpolated = lerp(0, 1, frequency);",
                "float smoothed = smoothstep(0, 1, frequency);",
            ].joined(separator: "\n")
            let booleanFirst = SceneGenericShaderScalarArithmeticNormalizer
                .rewrite(SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                    vertex: vertex,
                    fragment: "void main() {\n" + booleanSource + "\n}"
                ).fragment)
            let booleanSecond = SceneGenericShaderScalarArithmeticNormalizer
                .rewrite(booleanFirst)
            let output = ScalarVectorAssignmentOutput(
                projectedComponentPreserved:
                    normalized.contains("float projected = sampleRange.x * 0.25;"),
                scalarFunctionPreserved:
                    normalized.contains("float interpolated = mix(sampleRange.x, sampleRange.y, 0.5);")
                    && normalized.contains("float magnitude = length(sampleRange);"),
                vectorIndexPreserved:
                    normalized.contains("float indexed = sampleRange[0] * 0.25;"),
                commaDeclarationPreserved:
                    normalized.contains("float left = sampleRange.y * 0.05, right = left;"),
                bareVectorArithmeticNarrowed:
                    normalized.contains("float narrowed = (sampleRange * 0.5).x;"),
                componentWiseExpressionNarrowed:
                    normalized.contains(
                        "float componentWise = ((1 + (abs(shadowOffset) + abs(parallaxPosition * parallaxScale)) * 2) * max(1, abs(shadowScale))).x;"
                    ),
                numericBoolCompoundNormalized:
                    booleanFirst.contains("value += float(upper - lower < 0.0);")
                    && booleanFirst.contains(
                        "value *= float(coordinate.x > 0.0 && coordinate.x < 1.0);"
                    ),
                numericCompoundPreserved: booleanFirst.contains("value *= 0.5;"),
                controlFlowPreserved:
                    booleanFirst.contains("if (coordinate.x < 0.0)"),
                floatingModuloNormalized: booleanFirst.contains(
                    "uint wrapped = mwxScalarRemainder(float(frequency), float(64));"
                ),
                integerModuloPreserved:
                    booleanFirst.contains("uint integerOnly = 65 % 64;"),
                scalarBuiltInEndpointsNormalized:
                    booleanFirst.contains("mix(0.0, 1.0, frequency)")
                    && booleanFirst.contains("smoothstep(0.0, 1.0, frequency)"),
                arithmeticRewriteIdempotent: booleanFirst == booleanSecond
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--normalizer-direct-function-vector-argument" {
            let vertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec4 v_TexCoord;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_TexCoord = vec4(a_TexCoord, 0.0, 1.0);",
                "}",
            ].joined(separator: "\n")
            func normalized(_ helperDefinitions: [String], call: String) -> String {
                let fragment = ([
                    "varying vec4 v_TexCoord;",
                    "vec3 qualifiedHelper(const int mode, in vec3 value) { return value; }",
                ] + helperDefinitions + [
                    "void main() {",
                    "    vec4 localAlias = v_TexCoord;",
                    "    vec2 result = \(call);",
                    "    gl_FragColor = vec4(result, 0.0, 1.0);",
                    "}",
                ]).joined(separator: "\n")
                switch SceneGenericShaderSourceNormalizer.normalize(
                    vertexSource: vertex,
                    fragmentSource: fragment,
                    maximumStageSourceBytes: 64 * 1_024
                ) {
                case let .success(pair): return pair.fragment
                case .failure: return ""
                }
            }
            let single = [
                "vec2 rotatePair(vec2 value, float angle) { return value * angle; }",
            ]
            let narrowed = normalized(single, call: "rotatePair(v_TexCoord, 1.0)")
            let multiple = normalized([
                "vec2 rotatePair(vec2 value, float angle) { return value * angle; }",
                "vec2 offsetPair(vec2 value, float offset) { return value + offset; }",
            ], call: "rotatePair(v_TexCoord, 1.0) + offsetPair(v_TexCoord, 1.0)")
            let explicit = normalized(single, call: "rotatePair(v_TexCoord.xy, 1.0)")
            let sameWidth = normalized(single, call: "rotatePair(v_TexCoord.xy, 1.0)")
            let alias = normalized(single, call: "rotatePair(localAlias, 1.0)")
            let overloaded = normalized([
                "vec2 rotatePair(vec2 value, float angle) { return value * angle; }",
                "vec3 rotatePair(vec3 value, float angle) { return value * angle; }",
            ], call: "rotatePair(v_TexCoord, 1.0).xy")
            let blendFragment = [
                "varying vec4 v_TexCoord;",
                "vec3 applyBlend(const int mode, in vec3 a, in vec3 b, in float opacity) { return a + b * opacity; }",
                "void main() {",
                "    float t = 0.5;",
                "    vec3 tint = vec3(1.0, 0.5, 0.25);",
                "    float mask = 1.0;",
                "    vec2 unknownPair = vec2(1.0);",
                "    vec4 scene = vec4(1.0);",
                "    vec3 finalColor = vec3(t);",
                "    vec3 blended = applyBlend(31, scene.rgb, finalColor.rgb, t + tint * 0.5 * mask);",
                "    vec3 kept = applyBlend(31, scene.rgb, finalColor.rgb, mask);",
                "    vec3 unknown = applyBlend(31, scene.rgb, finalColor.rgb, undefinedTint + tint);",
                "    vec3 mixed = applyBlend(31, scene.rgb, finalColor.rgb, unknownPair + tint);",
                "    gl_FragColor = vec4(blended + kept + unknown + mixed, 1.0);",
                "}",
            ].joined(separator: "\n")
            let blendNormalized: String
            let blendCanonical = SceneAuthoredShaderBackendCanonicalizer.canonicalize(
                vertex: vertex, fragment: blendFragment
            )
            switch SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: blendCanonical.vertex,
                fragmentSource: blendCanonical.fragment,
                maximumStageSourceBytes: 64 * 1_024
            ) {
            case let .success(pair): blendNormalized = pair.fragment
            case .failure: blendNormalized = ""
            }
            let output = DirectFunctionVectorArgumentOutput(
                widerDirectArgumentNarrowed:
                    narrowed.contains("rotatePair(v_TexCoord.xy, 1.0)"),
                multipleFunctionsNarrowed:
                    multiple.contains("rotatePair(v_TexCoord.xy, 1.0)")
                    && multiple.contains("offsetPair(v_TexCoord.xy, 1.0)"),
                explicitSwizzlePreserved:
                    explicit.contains("rotatePair(v_TexCoord.xy, 1.0)")
                    && !explicit.contains("v_TexCoord.xy.xy"),
                sameWidthPreserved:
                    sameWidth.contains("rotatePair(v_TexCoord.xy, 1.0)"),
                localAliasPreserved:
                    alias.contains("rotatePair(localAlias, 1.0)"),
                overloadedFunctionPreserved:
                    overloaded.contains("rotatePair(v_TexCoord, 1.0).xy")
                    && !overloaded.contains("v_TexCoord.xy, 1.0"),
                scalarArgumentTruncated:
                    blendNormalized.contains(
                        "finalColor.rgb, (t + tint * 0.5 * mask).x)"
                    ),
                scalarArgumentPreserved:
                    blendNormalized.contains("finalColor.rgb, mask)"),
                untypedArgumentPreserved:
                    blendNormalized.contains("undefinedTint + tint)"),
                mixedWidthArgumentPreserved:
                    blendNormalized.contains("unknownPair + (tint).xy)")
                    && blendNormalized.contains(
                        "vec3 applyBlend(const int mode, in vec3 a, in vec3 b, in float opacity)"
                    )
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--normalizer-loose-builtin-compat" {
            let vertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_TexCoord = a_TexCoord;",
                "}",
            ].joined(separator: "\n")
            let fragment = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_TexCoord;",
                "uniform float t_exposureAdjustment;",
                "void main() {",
                "    vec3 color = texture2D(g_Texture0, v_TexCoord).rgb;",
                "    float luma = dot(color, vec3(0.2126, 0.7152, 0.0722));",
                "    float mapped = log10(1.0 + luma);",
                "    vec3 logVector = log10(color);",
                "    vec3 tint = vec3(0.5, 0.75, 1.0);",
                "    vec3 filmic = max(0.0, tint - 0.004) * t_exposureAdjustment;",
                "    vec3 intBroadcast = max(0, tint - 0.004);",
                "    vec3 interpolated = lerp(tint, color, 0.5);",
                "    float restored = rsqrt(luma) + exp10(luma);",
                "    float signed = fmod(-3.0, 2.0) + fmod(3.0, -2.0);",
                "    vec3 wrapped = fmod(color, vec3(2.0));",
                "    float keptScalar = max(1, luma);",
                "    vec3 keptUnknown = max(0.0, undefinedTint - 0.1);",
                "    gl_FragColor = vec4(color + filmic + interpolated + logVector,"
                    + " mapped * keptScalar + restored.x + signed + keptUnknown.r);",
                "}",
            ].joined(separator: "\n")
            let output: LooseBuiltinCompatOutput
            switch SceneGenericShaderSourceNormalizer.normalize(
                vertexSource: vertex,
                fragmentSource: fragment,
                maximumStageSourceBytes: 64 * 1_024
            ) {
            case let .success(pair):
                output = LooseBuiltinCompatOutput(
                    accepted: true,
                    log10DefineEmitted: pair.fragment.contains(
                        "#define log10(x) (log(x) * 0.4342944819032518)"
                    ),
                    vectorLog10Accepted: pair.fragment.contains(
                        "log10(1.0 + luma)"
                    )
                        && pair.fragment.contains("log10(color)"),
                    compoundLiteralBroadcast: pair.fragment.contains(
                        "max(vec3(0.0), tint - 0.004)"
                    ),
                    scalarSiblingSpelled: pair.fragment.contains(
                        "max(1.0, luma)"
                    ),
                    untypedCompoundPreserved: pair.fragment.contains(
                        "max(0.0, undefinedTint - 0.1)"
                    ),
                    intCompoundBroadcast: pair.fragment.contains(
                        "max(vec3(0.0), tint - 0.004)"
                    )
                        // Both the float- and int-literal call sites broadcast
                        // to the same text; the negative form keeps this
                        // assertion from being satisfied by the float call
                        // site alone if the int spelling ever regresses.
                        && !pair.fragment.contains("vec3(0)"),
                    lerpRewrittenToMix: pair.fragment.contains(
                        "mix(tint, color, 0.5)"
                    )
                        && !pair.fragment.contains("lerp("),
                    rsqrtDefineEmitted: pair.fragment.contains(
                        "#define rsqrt(x) (inversesqrt(x))"
                    ),
                    exp10DefineEmitted: pair.fragment.contains(
                        "#define exp10(x) (exp2((x) * 3.3219280948873623))"
                    ),
                    hlslCallSitesPreserved: pair.fragment.contains(
                        "rsqrt(luma)"
                    )
                        && pair.fragment.contains("exp10(luma)"),
                    fmodDefineEmitted: pair.fragment.contains(
                        "#define fmod(x, y) ((x) - (y) * trunc((x) / (y)))"
                    ),
                    fmodCallSitesPreserved: pair.fragment.contains(
                        "fmod(-3.0, 2.0)"
                    )
                        && pair.fragment.contains("fmod(3.0, -2.0)")
                        && pair.fragment.contains("fmod(color, vec3(2.0))")
                )
            case .failure:
                output = LooseBuiltinCompatOutput(
                    accepted: false,
                    log10DefineEmitted: false,
                    vectorLog10Accepted: false,
                    compoundLiteralBroadcast: false,
                    scalarSiblingSpelled: false,
                    untypedCompoundPreserved: false,
                    intCompoundBroadcast: false,
                    lerpRewrittenToMix: false,
                    rsqrtDefineEmitted: false,
                    exp10DefineEmitted: false,
                    hlslCallSitesPreserved: false,
                    fmodDefineEmitted: false,
                    fmodCallSitesPreserved: false
                )
            }
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--normalizer-metal-reserved-tokens" {
            let vertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_TexCoord = a_TexCoord;",
                "}",
            ].joined(separator: "\n")
            let reserved = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_TexCoord;",
                "uniform float u_Offset;",
                "void main() {",
                "    vec4 scene = texture2D(g_Texture0, v_TexCoord);",
                "    // keep or inside the authored range",
                "    vec2 or = mul(scene.xy, vec2(1.0, 0.5));",
                "    float and = u_Offset;",
                "    float or_eq = or.x + and;",
                "    vec2 shifted = or + vec2(or_eq);",
                "    gl_FragColor = vec4(scene.rgb + shifted.xyx, scene.a);",
                "}",
            ].joined(separator: "\n")
            let colliding = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    vec4 scene = texture2D(g_Texture0, v_TexCoord);",
                "    vec2 or_mwx = scene.xy;",
                "    float active = scene.z;",
                "    vec2 or = vec2(active, scene.w);",
                "    gl_FragColor = vec4(or_mwx + or, scene.a);",
                "}",
            ].joined(separator: "\n")
            let clean = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    gl_FragColor = texture2D(g_Texture0, v_TexCoord);",
                "}",
            ].joined(separator: "\n")
            func normalized(_ fragment: String) -> (Bool, String) {
                switch SceneGenericShaderSourceNormalizer.normalize(
                    vertexSource: vertex,
                    fragmentSource: fragment,
                    maximumStageSourceBytes: 64 * 1_024
                ) {
                case let .success(pair): return (true, pair.fragment)
                case .failure: return (false, "")
                }
            }
            let (reservedAccepted, renamed) = normalized(reserved)
            let (cleanAccepted, cleanOutput) = normalized(clean)
            let (collidingAccepted, collidingOutput) = normalized(colliding)
            let output = MetalReservedTokensOutput(
                accepted: reservedAccepted && cleanAccepted && collidingAccepted,
                orRenamedWithUses:
                    renamed.contains("vec2 or_mwx = mul(")
                    && renamed.contains("or_mwx + vec2("),
                andFamilyRenamed:
                    renamed.contains("float and_mwx = ")
                    && renamed.contains("float or_eq_mwx = or_mwx.x + and_mwx;"),
                noWholeWordLeft:
                    !renamed.contains("vec2 or = ")
                    && !renamed.contains("float and = ")
                    && !renamed.contains("float or_eq = ")
                    && !renamed.contains(" or + "),
                cleanInputUntouched: !cleanOutput.contains("_mwx"),
                collisionExtended:
                    collidingOutput.contains("float active_mwx = ")
                    && collidingOutput.contains("vec2 or_mwx_ = ")
                    && collidingOutput.contains("vec2 or_mwx = ")
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--normalizer-direct-texture-sample-assignment" {
            let vertex = [
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_TexCoord = a_TexCoord;",
                "}",
            ].joined(separator: "\n")
            func normalized(_ assignment: String, prelude: [String] = []) -> String {
                let fragment = ([
                    "uniform sampler2D g_Texture0;",
                    "varying vec2 v_TexCoord;",
                ] + prelude + [
                    "void main() {",
                    "    \(assignment)",
                    "    gl_FragColor = vec4(1.0);",
                    "}",
                ]).joined(separator: "\n")
                switch SceneGenericShaderSourceNormalizer.normalize(
                    vertexSource: vertex,
                    fragmentSource: fragment,
                    maximumStageSourceBytes: 64 * 1_024
                ) {
                case let .success(pair): return pair.fragment
                case .failure: return ""
                }
            }
            let vec3 = normalized(
                "vec3 value = texSample2D(g_Texture0, v_TexCoord);"
            )
            let vec2 = normalized(
                "vec2 value = texture2D(g_Texture0, frac(v_TexCoord));"
            )
            let scalar = normalized(
                "float value = texSample2DLod(g_Texture0, v_TexCoord, 0.0);"
            )
            let swizzle = normalized(
                "vec3 value = texSample2D(g_Texture0, v_TexCoord).gbr;"
            )
            let compound = normalized(
                "vec3 value = texSample2D(g_Texture0, v_TexCoord) + vec4(1.0);"
            )
            let overloaded = normalized(
                "vec3 value = texSample2D(g_Texture0, v_TexCoord);",
                prelude: [
                    "vec4 texSample2D(sampler2D value, vec2 uv) { return vec4(uv, 0.0, 1.0); }",
                ]
            )
            let output = DirectTextureSampleAssignmentOutput(
                vec3Narrowed: vec3.contains(
                    "texSample2D(g_Texture0, v_TexCoord).xyz"
                ),
                nestedVec2Narrowed: vec2.contains(
                    "texture2D(g_Texture0, frac(v_TexCoord)).xy"
                ),
                scalarLodNarrowed: scalar.contains(
                    "texSample2DLod(g_Texture0, v_TexCoord, 0.0).r"
                ),
                explicitSwizzlePreserved:
                    swizzle.contains("texSample2D(g_Texture0, v_TexCoord).gbr")
                    && !swizzle.contains(").xyz.gbr"),
                compoundExpressionPreserved:
                    compound.contains(
                        "texSample2D(g_Texture0, v_TexCoord) + vec4(1.0)"
                    )
                    && !compound.contains(").xyz +"),
                localOverloadPreserved:
                    overloaded.contains("texSample2D(g_Texture0, v_TexCoord)")
                    && !overloaded.contains("v_TexCoord).xyz")
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--normalizer-position" {
            let fragment = [
                "varying vec2 v_TexCoord;",
                "uniform sampler2D g_Texture0;",
                "void main() {",
                "    gl_FragColor = texture(g_Texture0, v_TexCoord);",
                "}",
            ].joined(separator: "\n")
            func normalized(_ vertex: String) throws -> SceneGenericShaderSourceNormalizer.Pair {
                switch SceneGenericShaderSourceNormalizer.normalize(
                    vertexSource: vertex,
                    fragmentSource: fragment,
                    maximumStageSourceBytes: 64 * 1_024
                ) {
                case let .success(pair): return pair
                case let .failure(failure): throw failure
                }
            }
            let direct = try normalized([
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    gl_Position = vec4(a_Position, 1.0);",
                "    v_TexCoord = a_TexCoord;",
                "}",
            ].joined(separator: "\n"))
            let projected = try normalized([
                "uniform mat4 g_ModelViewProjectionMatrix;",
                "attribute vec3 a_Position;",
                "attribute vec2 a_TexCoord;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    gl_Position = mul(",
                "        vec4(a_Position, 1.0),",
                "        g_ModelViewProjectionMatrix);",
                "    v_TexCoord = a_TexCoord;",
                "}",
            ].joined(separator: "\n"))
            let output = PositionInputOutput(
                directUsesClipSpace: direct.vertex.contains(
                    "mwxPosition * 2.0 - vec2(1.0)"
                ),
                directAvoidsTargetPixels: !direct.vertex.contains(
                    "(mwxPosition - vec2(0.5)) * mwxRenderSize"
                ),
                projectedUsesTargetPixels: projected.vertex.contains(
                    "(mwxPosition - vec2(0.5)) * mwxRenderSize"
                ),
                typedPositionFacts: direct.vertexPositionInput == .clipSpace
                    && projected.vertexPositionInput == .targetPixels
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-independent-unorm-accumulator" {
            func metal(
                output: String = "albedo * (uniforms.g_Intensity * 0.1)"
            ) -> String {
                [
                    "#include <metal_stdlib>",
                    "using namespace metal;",
                    "struct Uniforms { float g_Intensity; };",
                    "struct FragmentOut { float4 mwxFragColor [[color(0)]]; };",
                    "static inline float4 collect(texture2d<float> g_Texture0, sampler s) {",
                    "    return g_Texture0.sample(s, float2(0.5));",
                    "}",
                    "fragment FragmentOut mwxGenericFragment(",
                    "    constant Uniforms& uniforms [[buffer(8)]],",
                    "    texture2d<float> g_Texture0 [[texture(0)]],",
                    "    sampler s [[sampler(0)]]) {",
                    "    FragmentOut out = {};",
                    "    float4 albedo = float4(0.0);",
                    "    float4 extra = float4(0.0);",
                    "    albedo += collect(g_Texture0, s);",
                    "    out.mwxFragColor = \(output);",
                    "    return out;",
                    "}",
                ].joined(separator: "\n")
            }
            func transfer(
                _ source: String,
                expectedSlot: Int = 0
            ) -> SceneGenericShaderProgramArtifact.Program.ColorTransfer? {
                let expected = SceneGenericShaderExpectedColorTransfer(
                    .independentAlphaSignalPreserving(textureSlot: expectedSlot),
                    accumulatorLoopWork: 120,
                    usesRGBA8UnormAttachmentBoundary: true
                )!
                return try? SceneGenericShaderArtifactBuilder.prepareColorTransfer(
                    msl: source,
                    authoredSource: "void main() {}",
                    expectedColorTransfer: expected
                ).transfer
            }
            let positive = transfer(metal())
            let output = IndependentSignalUNormBuilderOutput(
                positiveKind: positive?.kind,
                positiveSlot: positive?.slot,
                nestedProductAccepted: positive != nil,
                memberCarrierRejected: transfer(
                    metal(output: "albedo.xyz * uniforms.g_Intensity")
                ) == nil,
                secondCarrierRejected: transfer(
                    metal(output: "albedo * extra * 0.1")
                ) == nil,
                wrongSlotRejected: transfer(metal(), expectedSlot: 1) == nil
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-alpha-weighted-sample-average" {
            func authoredSource(
                count: Int,
                accumulator: String = "result",
                sample: String = "sample",
                weight: String = "weight"
            ) -> String {
                let samples = (0..<count).map { index in
                    [
                        "    {",
                        "        \(sample) = texSample2D(g_Texture0, v_TexCoord[\(index)]);",
                        "        \(accumulator) += \(sample) * \(sample).a;",
                        "        \(weight) += \(sample).a;",
                        "    }",
                    ].joined(separator: "\n")
                }.joined(separator: "\n")
                return [
                    "uniform sampler2D g_Texture0;",
                    "varying vec2 v_TexCoord[\(count)];",
                    "void main() {",
                    "    float \(weight) = 0.0;",
                    "    vec4 \(accumulator) = CAST4(0.0), \(sample);",
                    samples,
                    "    \(accumulator).rgb /= max(0.001, \(weight));",
                    "    gl_FragColor = vec4(\(accumulator).rgb, \(accumulator).a / \(count).0);",
                    "}",
                ].joined(separator: "\n")
            }
            func vertexSource(count: Int) -> String {
                let assignments = (0..<count).map {
                    "    v_TexCoord[\($0)] = a_TexCoord + vec2(\(Double($0) * 0.01));"
                }.joined(separator: "\n")
                return [
                    "attribute vec3 a_Position;",
                    "attribute vec2 a_TexCoord;",
                    "varying vec2 v_TexCoord[\(count)];",
                    "void main() {",
                    "    gl_Position = vec4(a_Position, 1.0);",
                    assignments,
                    "}",
                ].joined(separator: "\n")
            }
            func metalSource(count: Int) -> String {
                let samples = (0..<count).map { index in
                    let assignment = index == 0
                        ? "    float4 mwx_sample = g_Texture0.sample(g_Texture0Smplr, v_TexCoord[\(index)]);"
                        : "    mwx_sample = g_Texture0.sample(g_Texture0Smplr, v_TexCoord[\(index)]);"
                    return [
                        assignment,
                        "    result += (mwx_sample * mwx_sample.w);",
                        "    weight += mwx_sample.w;",
                    ].joined(separator: "\n")
                }.joined(separator: "\n")
                return [
                    "#include <metal_stdlib>",
                    "using namespace metal;",
                    "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };",
                    "fragment void f() {",
                    "    float weight = 0.0;",
                    "    float4 result = float4(0.0);",
                    samples,
                    "    float4 _92 = result;",
                    "    float3 _95 = _92.xyz / float3(fast::max(0.001, weight));",
                    "    result.x = _95.x;",
                    "    result.y = _95.y;",
                    "    result.z = _95.z;",
                    "    out.mwxFragColor = float4(result.xyz, result.w / \(count).0);",
                    "}",
                ].joined(separator: "\n")
            }
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxTexture0Transform0","type":"vec4","offset":0},{"name":"mwxTexture0Transform1","type":"vec4","offset":16}]}},"ubos":[{"type":"_1","block_size":32,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };"
            func artifact(authored: String, msl: String) -> SceneGenericShaderProgramArtifact? {
                let built = SceneGenericShaderArtifactBuilder.build(
                    requestKey: String(repeating: "a", count: 64),
                    backendID: "glslang-spirv-cross-msl-v2",
                    stages: [
                        .init(
                            name: "vertex", source: "void main() {}",
                            authoredSource: "void main() {}",
                            msl: vertexMSL,
                            reflection: reflection
                        ),
                        .init(
                            name: "fragment", source: authored,
                            authoredSource: authored,
                            msl: msl,
                            reflection: reflection
                        ),
                    ],
                    maximumArtifactBytes: 1_024_000
                )
                guard case let .success(value) = built else { return nil }
                return value
            }
            let authored = authoredSource(count: 4)
            let fact = SceneAuthoredShaderAlphaWeightedSampleAverageAnalyzer.analyze(
                fragmentSource: authored
            )
            let bounded = SceneAuthoredShaderFrontend.compile(
                vertexSource: vertexSource(count: 4),
                fragmentSource: authored
            ).program
            let positive = artifact(authored: authored, msl: metalSource(count: 4))
            let genericMetal = positive?.program.metalSource ?? ""
            let boundedMetal = bounded?.metalSource ?? ""
            let renamed = authoredSource(
                count: 4,
                accumulator: "unseenColor",
                sample: "unseenTap",
                weight: "unseenWeight"
            )
            let compilerDrift = metalSource(count: 4).replacingOccurrences(
                of: "    out.mwxFragColor =",
                with: "    float4 hidden = g_Texture0.sample(g_Texture0Smplr, float2(0.5));\n    out.mwxFragColor ="
            )
            let helperConflict = metalSource(count: 4).replacingOccurrences(
                of: "using namespace metal;",
                with: "using namespace metal;\nfloat4 mwxGenericUnpremultiply(float4 value) { return value; }"
            )
            let output = AlphaWeightedSampleAverageOutput(
                analyzedTransfer: colorTransferName(
                    SceneAuthoredShaderColorTransferAnalyzer.analyze(
                        fragmentSource: authored
                    )
                ),
                sourceSlot: fact?.textureSlot,
                sampleCount: fact?.sampleCount,
                renamedLocalsAccepted:
                    SceneAuthoredShaderAlphaWeightedSampleAverageAnalyzer.analyze(
                        fragmentSource: renamed
                    ) == .init(textureSlot: 0, sampleCount: 4),
                threeSampleCombinationAccepted:
                    SceneAuthoredShaderAlphaWeightedSampleAverageAnalyzer.analyze(
                        fragmentSource: authoredSource(count: 3)
                    ) == .init(textureSlot: 0, sampleCount: 3),
                boundedFrontendAccepted: bounded != nil,
                boundedSampleUnpremultipliedCount:
                    boundedMetal.components(
                        separatedBy: "mwxUnpremultiply(mwxTexture0.sample("
                    ).count - 1,
                boundedOutputPremultiplied:
                    boundedMetal.contains("return mwxPremultiply(mwxFragColor);"),
                positiveKind: positive?.program.colorTransfer.kind,
                positiveSlot: positive?.program.colorTransfer.slot,
                genericSampleUnpremultipliedCount:
                    genericMetal.components(
                        separatedBy: "mwxGenericUnpremultiply(g_Texture0.sample("
                    ).count - 1,
                genericOutputPremultiplied:
                    genericMetal.contains(
                        "float3 _95 = _92.xyz / float3(fast::max(0.001, weight));"
                    ) && genericMetal.contains(
                        "out.mwxFragColor = mwxGenericPremultiply(float4(result.xyz, result.w / 4.0));"
                    ),
                denominatorMismatchRejected:
                    SceneAuthoredShaderAlphaWeightedSampleAverageAnalyzer.analyze(
                        fragmentSource: authored.replacingOccurrences(
                            of: "result.a / 4.0", with: "result.a / 3.0"
                        )
                    ) == nil,
                hiddenSampleRejected:
                    SceneAuthoredShaderAlphaWeightedSampleAverageAnalyzer.analyze(
                        fragmentSource: authored.replacingOccurrences(
                            of: "    result.rgb /=",
                            with: "    vec4 hidden = texSample2D(g_Texture0, vec2(0.5));\n    result.rgb /="
                        )
                    ) == nil,
                wrongWeightRejected:
                    SceneAuthoredShaderAlphaWeightedSampleAverageAnalyzer.analyze(
                        fragmentSource: authored.replacingOccurrences(
                            of: "result += sample * sample.a;",
                            with: "result += sample * 0.5;",
                            options: [],
                            range: authored.range(of: "result += sample * sample.a;")
                        )
                    ) == nil,
                wrongNormalizationRejected:
                    SceneAuthoredShaderAlphaWeightedSampleAverageAnalyzer.analyze(
                        fragmentSource: authored.replacingOccurrences(
                            of: "max(0.001, weight)", with: "max(0.001, weight + 1.0)"
                        )
                    ) == nil,
                earlyNormalizationRejected:
                    SceneAuthoredShaderAlphaWeightedSampleAverageAnalyzer.analyze(
                        fragmentSource: authored.replacingOccurrences(
                            of: "    result.rgb /= max(0.001, weight);",
                            with: ""
                        ).replacingOccurrences(
                            of: "    {\n        sample = texSample2D(g_Texture0, v_TexCoord[3]);",
                            with: "    result.rgb /= max(0.001, weight);\n    {\n        sample = texSample2D(g_Texture0, v_TexCoord[3]);"
                        )
                    ) == nil,
                compilerDriftRejected: artifact(
                    authored: authored, msl: compilerDrift
                ) == nil,
                helperConflictRejected: artifact(
                    authored: authored, msl: helperConflict
                ) == nil
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-preserved-channel-use" {
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxTexture0Transform0","type":"vec4","offset":0},{"name":"mwxTexture0Transform1","type":"vec4","offset":16}]}},"ubos":[{"type":"_1","block_size":32,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };"
            let authored = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    vec2 pair = texSample2D(g_Texture0, v_TexCoord).rg;",
                "    gl_FragColor = vec4(pair, 0.0, 1.0);",
                "}",
            ].joined(separator: "\n")
            func channelUse(_ fragmentMSL: String) -> String? {
                let built = SceneGenericShaderArtifactBuilder.build(
                    requestKey: String(repeating: "e", count: 64),
                    backendID: "glslang-spirv-cross-msl-v2",
                    stages: [
                        .init(
                            name: "vertex", source: "void main() {}",
                            authoredSource: "void main() {}",
                            msl: vertexMSL, reflection: reflection
                        ),
                        .init(
                            name: "fragment", source: authored,
                            authoredSource: authored,
                            msl: fragmentMSL, reflection: reflection
                        ),
                    ],
                    maximumArtifactBytes: 1_024_000
                )
                guard case let .success(artifact) = built else { return nil }
                return artifact.program.textureBindings.first?.channelUse
            }
            let direct = [
                "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };",
                "fragment void f() {",
                "    float2 pair = g_Texture0.sample(s, uv).xy;",
                "    out.mwxFragColor = float4(pair, 0.0, 1.0);",
                "}",
            ].joined(separator: "\n")
            let mixed = direct.replacingOccurrences(
                of: "out.mwxFragColor = float4(pair, 0.0, 1.0);",
                with: [
                    "float red = g_Texture0.sample(s, uv).x;",
                    "    out.mwxFragColor = float4(pair.x + red, pair.y, 0.0, 1.0);",
                ].joined(separator: "\n")
            )
            let green = direct.replacingOccurrences(
                of: "float2 pair = g_Texture0.sample(s, uv).xy;",
                with: "float pair = g_Texture0.sample(s, uv).y;"
            ).replacingOccurrences(
                of: "float4(pair, 0.0, 1.0)",
                with: "float4(pair, 0.0, 0.0, 1.0)"
            )
            let whole = direct.replacingOccurrences(
                of: "float2 pair = g_Texture0.sample(s, uv).xy;",
                with: "float4 pair = g_Texture0.sample(s, uv);"
            ).replacingOccurrences(
                of: "float4(pair, 0.0, 1.0)",
                with: "pair"
            )
            let unsafeBlue = direct.replacingOccurrences(
                of: ".xy;",
                with: ".xyz;"
            ).replacingOccurrences(
                of: "float2 pair",
                with: "float3 pair"
            ).replacingOccurrences(
                of: "float4(pair, 0.0, 1.0)",
                with: "float4(pair, 1.0)"
            )
            let output = PreservedChannelUseOutput(
                directRedGreen: channelUse(direct),
                mixedSubset: channelUse(mixed),
                greenOnly: channelUse(green),
                wholeVector: channelUse(whole),
                unsafeBlue: channelUse(unsafeBlue)
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-preserved-rgba-data" {
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxTexture0Transform0","type":"vec4","offset":0},{"name":"mwxTexture0Transform1","type":"vec4","offset":16}]}},"ubos":[{"type":"_1","block_size":32,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };"
            let wholeOutput = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    vec4 state = texSample2D(g_Texture0, v_TexCoord);",
                "    state.rg += state.ba * 0.25;",
                "    gl_FragColor = state;",
                "}",
            ].joined(separator: "\n")
            let helperOutput = wholeOutput.replacingOccurrences(
                of: "    gl_FragColor = state;",
                with: "    WriteOutput(state);"
            )
            let fragmentMSL = [
                "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };",
                "fragment void f() {",
                "    float4 state = g_Texture0.sample(s, uv);",
                "    state.xy += state.zw * 0.25;",
                "    out.mwxFragColor = state;",
                "}",
            ].joined(separator: "\n")
            func build(_ source: String) -> Result<
                SceneGenericShaderProgramArtifact,
                SceneGenericShaderArtifactBuilder.Failure
            > {
                SceneGenericShaderArtifactBuilder.build(
                    requestKey: String(repeating: "9", count: 64),
                    backendID: "glslang-spirv-cross-msl-v2",
                    outputSemantics: .preservedRGBAUnorm,
                    stages: [
                        .init(
                            name: "vertex", source: "void main() {}",
                            authoredSource: "void main() {}",
                            msl: vertexMSL, reflection: reflection
                        ),
                        .init(
                            name: "fragment",
                            source: source.replacingOccurrences(
                                of: "gl_FragColor", with: "mwxFragColor"
                            ),
                            authoredSource: source,
                            msl: fragmentMSL, reflection: reflection
                        ),
                    ],
                    maximumArtifactBytes: 1_024_000
                )
            }
            let accepted = build(wholeOutput)
            let artifact: SceneGenericShaderProgramArtifact?
            if case let .success(value) = accepted { artifact = value }
            else { artifact = nil }
            let output = PreservedRGBADataBuilderOutput(
                outputSemantics: artifact?.outputSemantics.rawValue,
                colorTransfer: artifact?.program.colorTransfer.kind,
                wholeOutputAccepted: artifact != nil,
                helperOutputRejected: exactColorTransferRejected(build(helperOutput)),
                rawMetalPreserved:
                    artifact?.program.metalSource.contains(
                        "state.xy += state.zw * 0.25;"
                    ) == true
                    && artifact?.program.metalSource.contains("premultiply") == false
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-red-green-data" {
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxTexture0Transform0","type":"vec4","offset":0},{"name":"mwxTexture0Transform1","type":"vec4","offset":16}]}},"ubos":[{"type":"_1","block_size":32,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };"
            let scalarOutput = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    float signal = texSample2D(g_Texture0, v_TexCoord).r;",
                "    gl_FragColor = CAST4(signal);",
                "}",
            ].joined(separator: "\n")
            let helperOutput = scalarOutput.replacingOccurrences(
                of: "    gl_FragColor = CAST4(signal);",
                with: "    WriteOutput(CAST4(signal));"
            )
            let constantOutput = scalarOutput.replacingOccurrences(
                of: "    float signal = texSample2D(g_Texture0, v_TexCoord).r;\n    gl_FragColor = CAST4(signal);",
                with: "    gl_FragColor = CAST4(1.0);"
            )
            let fragmentMSL = [
                "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };",
                "fragment void f() {",
                "    float signal = g_Texture0.sample(s, uv).x;",
                "    out.mwxFragColor = float4(signal);",
                "}",
            ].joined(separator: "\n")
            func build(_ source: String) -> Result<
                SceneGenericShaderProgramArtifact,
                SceneGenericShaderArtifactBuilder.Failure
            > {
                SceneGenericShaderArtifactBuilder.build(
                    requestKey: String(repeating: "8", count: 64),
                    backendID: "glslang-spirv-cross-msl-v2",
                    outputSemantics: .redGreenUnorm,
                    stages: [
                        .init(
                            name: "vertex", source: "void main() {}",
                            authoredSource: "void main() {}",
                            msl: vertexMSL, reflection: reflection
                        ),
                        .init(
                            name: "fragment", source: source,
                            authoredSource: source,
                            msl: fragmentMSL, reflection: reflection
                        ),
                    ],
                    maximumArtifactBytes: 1_024_000
                )
            }
            let accepted = build(scalarOutput)
            let artifact: SceneGenericShaderProgramArtifact?
            if case let .success(value) = accepted { artifact = value }
            else { artifact = nil }
            let output = RedGreenDataBuilderOutput(
                outputSemantics: artifact?.outputSemantics.rawValue,
                colorTransfer: artifact?.program.colorTransfer.kind,
                scalarOutputAccepted: artifact != nil,
                constantOutputAccepted: {
                    if case .success = build(constantOutput) { return true }
                    return false
                }(),
                helperOutputRejected: exactColorTransferRejected(build(helperOutput)),
                rawMetalPreserved:
                    artifact?.program.metalSource.contains(
                        "out.mwxFragColor = float4(signal);"
                    ) == true
                    && artifact?.program.metalSource.contains(
                        "mwxGenericPremultiply"
                    ) == false
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-normalized-sample-sum" {
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxTexture0Transform0","type":"vec4","offset":0},{"name":"mwxTexture0Transform1","type":"vec4","offset":16}]}},"ubos":[{"type":"_1","block_size":32,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };"
            let fragmentMSL = [
                "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };",
                "fragment void f() {",
                "    float4 color = g_Texture0.sample(s, uv - delta) * 0.25",
                "        + g_Texture0.sample(s, uv) * 0.5",
                "        + g_Texture0.sample(s, uv + delta) * 0.25;",
                "    out.mwxFragColor = color;",
                "}",
            ].joined(separator: "\n")
            let authored = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_TexCoord;",
                "vec4 sharedKernel(vec2 uv, vec2 delta) {",
                "    vec2 offset = delta * 1.0;",
                "    return texSample2D(g_Texture0, uv - offset) * 0.25",
                "        + texSample2D(g_Texture0, uv) * 0.5",
                "        + texSample2D(g_Texture0, uv + offset) * 0.25;",
                "}",
                "void main() {",
                "    gl_FragColor = sharedKernel(v_TexCoord, vec2(0.01));",
                "}",
            ].joined(separator: "\n")
            func transfer(_ source: String) -> SceneShaderColorTransfer {
                SceneAuthoredShaderColorTransferAnalyzer.analyze(
                    fragmentSource: source
                )
            }
            func isPassthrough(_ source: String) -> Bool {
                transfer(source) == .passthrough(textureSlot: 0)
            }
            let aliased = authored.replacingOccurrences(
                of: "    gl_FragColor = sharedKernel(v_TexCoord, vec2(0.01));",
                with: [
                    "    vec4 filtered = sharedKernel(v_TexCoord, vec2(0.01));",
                    "    gl_FragColor = filtered;",
                ].joined(separator: "\n")
            )
            let built = SceneGenericShaderArtifactBuilder.build(
                requestKey: String(repeating: "f", count: 64),
                backendID: "glslang-spirv-cross-msl-v2",
                stages: [
                    .init(
                        name: "vertex", source: "void main() {}",
                        authoredSource: "void main() {}",
                        msl: vertexMSL, reflection: reflection
                    ),
                    .init(
                        name: "fragment", source: authored,
                        authoredSource: authored,
                        msl: fragmentMSL, reflection: reflection
                    ),
                ],
                maximumArtifactBytes: 1_024_000
            )
            let artifact: SceneGenericShaderProgramArtifact?
            switch built {
            case let .success(value): artifact = value
            case .failure: artifact = nil
            }
            let output = NormalizedSampleSumOutput(
                analyzedTransfer: colorTransferName(transfer(authored)),
                positiveKind: artifact?.program.colorTransfer.kind,
                positiveSlot: artifact?.program.colorTransfer.slot,
                renamedHelperAccepted: isPassthrough(
                    authored.replacingOccurrences(
                        of: "sharedKernel", with: "unseenFilter"
                    )
                ),
                immutableAliasAccepted: isPassthrough(aliased),
                mutatedAliasRejected: !isPassthrough(
                    aliased.replacingOccurrences(
                        of: "    gl_FragColor = filtered;",
                        with: "    filtered.a *= 0.5;\n    gl_FragColor = filtered;"
                    )
                ),
                reusedAliasRejected: !isPassthrough(
                    aliased.replacingOccurrences(
                        of: "    gl_FragColor = filtered;",
                        with: "    vec4 copy = filtered;\n    gl_FragColor = filtered;"
                    )
                ),
                conditionalAliasRejected: !isPassthrough(
                    aliased.replacingOccurrences(
                        of: "    vec4 filtered = sharedKernel(v_TexCoord, vec2(0.01));",
                        with: [
                            "    vec4 filtered;",
                            "    if (v_TexCoord.x > 0.5) {",
                            "        filtered = sharedKernel(v_TexCoord, vec2(0.01));",
                            "    }",
                        ].joined(separator: "\n")
                    )
                ),
                nonNormalizedRejected: !isPassthrough(
                    authored.replacingOccurrences(of: "* 0.5", with: "* 0.4")
                ),
                negativeWeightRejected: !isPassthrough(
                    authored.replacingOccurrences(
                        of: "+ texSample2D(g_Texture0, uv + offset) * 0.25",
                        with: "- texSample2D(g_Texture0, uv + offset) * 0.25"
                    )
                ),
                zeroWeightRejected: !isPassthrough(
                    authored.replacingOccurrences(of: "* 0.5", with: "* 0.0")
                ),
                mixedSlotRejected: !isPassthrough(
                    authored.replacingOccurrences(
                        of: "texSample2D(g_Texture0, uv + offset)",
                        with: "texSample2D(g_Texture1, uv + offset)"
                    )
                ),
                hiddenSampleRejected: !isPassthrough(
                    authored.replacingOccurrences(
                        of: "vec2 offset = delta * 1.0;",
                        with: "vec2 offset = texSample2D(g_Texture0, uv).xy * delta;"
                    )
                ),
                branchingHelperRejected: !isPassthrough(
                    authored.replacingOccurrences(
                        of: "vec2 offset = delta * 1.0;",
                        with: "vec2 offset = delta * 1.0; if (uv.x < 0.0) return vec4(0.0);"
                    )
                )
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-interpolation" {
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"rate","type":"float","offset":0},{"name":"mwxRenderSize","type":"vec2","offset":8},{"name":"mwxTexture0Transform0","type":"vec4","offset":16},{"name":"mwxTexture0Transform1","type":"vec4","offset":32},{"name":"mwxTexture1Transform0","type":"vec4","offset":48},{"name":"mwxTexture1Transform1","type":"vec4","offset":64}]}},"ubos":[{"type":"_1","block_size":80,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0},{"name":"g_Texture1","binding":1}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float rate; float2 mwxRenderSize; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; float4 mwxTexture1Transform0; float4 mwxTexture1Transform1; };"
            let fragmentMSL = [
                "struct MWXUniforms { float rate; float2 mwxRenderSize; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; float4 mwxTexture1Transform0; float4 mwxTexture1Transform1; };",
                "fragment void f() {",
                "    float4 current = g_Texture0.sample(sourceSampler, uv);",
                "    float4 history = g_Texture1.sample(historySampler, uv);",
                "    float rate = uniforms.rate;",
                // SPIRV-Cross may make the scalar overload explicit. The
                // material color contract must not depend on this spelling.
                "    out.mwxFragColor = mix(history, current, float4(rate));",
                "}",
            ].joined(separator: "\n")
            let authoredInterpolation = [
                "uniform sampler2D g_Texture0;",
                "uniform sampler2D g_Texture1;",
                "uniform float g_Amount;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    vec4 presentColor = texSample2D(g_Texture0, v_TexCoord);",
                "    vec4 retainedColor = texSample2D(g_Texture1, v_TexCoord);",
                "    float blendAmount = g_Amount;",
                "    gl_FragColor = mix(retainedColor, presentColor, blendAmount);",
                "}",
            ].joined(separator: "\n")
            func build(
                _ fragment: String,
                authoredFragment: String
            ) -> Result<
                SceneGenericShaderProgramArtifact,
                SceneGenericShaderArtifactBuilder.Failure
            > {
                SceneGenericShaderArtifactBuilder.build(
                    requestKey: String(repeating: "a", count: 64),
                    backendID: "glslang-spirv-cross-msl-v2",
                    stages: [
                        .init(
                            name: "vertex", source: "void main() {}",
                            authoredSource: "void main() {}",
                            msl: vertexMSL, reflection: reflection
                        ),
                        .init(
                            name: "fragment", source: authoredFragment,
                            authoredSource: authoredFragment,
                            msl: fragment, reflection: reflection
                        ),
                    ],
                    maximumArtifactBytes: 1_024_000
                )
            }
            let positiveKind: String?
            let positiveSlots: [Int]?
            let unprovenOutputChannelUse: String?
            let positiveFailure: String?
            switch build(fragmentMSL, authoredFragment: authoredInterpolation) {
            case let .success(artifact):
                positiveKind = artifact.program.colorTransfer.kind
                positiveSlots = artifact.program.colorTransfer.slots
                unprovenOutputChannelUse = artifact.program.fragmentOutputChannelUse
                positiveFailure = nil
            case let .failure(failure):
                positiveKind = nil
                positiveSlots = nil
                unprovenOutputChannelUse = nil
                positiveFailure = String(describing: failure)
            }
            let vectorWeightRejected = exactColorTransferRejected(build(
                fragmentMSL,
                authoredFragment: authoredInterpolation.replacingOccurrences(
                    of: "float blendAmount = g_Amount;",
                    with: "vec2 blendAmount = vec2(g_Amount);"
                )
            ))
            let mutatedColorRejected = exactColorTransferRejected(build(
                fragmentMSL,
                authoredFragment: authoredInterpolation.replacingOccurrences(
                    of: "vec4 retainedColor =",
                    with: "presentColor *= 0.5;\n    vec4 retainedColor ="
                )
            ))
            let output = BuilderOutput(
                positiveKind: positiveKind,
                positiveSlots: positiveSlots,
                unprovenOutputChannelUse: unprovenOutputChannelUse,
                positiveFailure: positiveFailure,
                vectorWeightRejected: vectorWeightRejected,
                mutatedColorRejected: mutatedColorRejected
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-straight-preserving" {
            let vertexReflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxRenderSize","type":"vec2","offset":0},{"name":"mwxTexture0Transform0","type":"vec4","offset":16},{"name":"mwxTexture0Transform1","type":"vec4","offset":32},{"name":"mwxTexture1Transform0","type":"vec4","offset":48},{"name":"mwxTexture1Transform1","type":"vec4","offset":64}]}},"ubos":[{"type":"_1","block_size":80,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0},{"name":"g_Texture1","binding":1}]}"#.utf8)
            let fragmentReflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxRenderSize","type":"vec2","offset":0},{"name":"g_AudioSpectrum16Left","type":"float","offset":16,"array":[16]},{"name":"mwxTexture0Transform0","type":"vec4","offset":80},{"name":"mwxTexture0Transform1","type":"vec4","offset":96},{"name":"mwxTexture1Transform0","type":"vec4","offset":112},{"name":"mwxTexture1Transform1","type":"vec4","offset":128}]}},"ubos":[{"type":"_1","block_size":144,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0},{"name":"g_Texture1","binding":1}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float2 mwxRenderSize; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; float4 mwxTexture1Transform0; float4 mwxTexture1Transform1; };"
            let fragmentMSL = [
                "#include <metal_stdlib>",
                "using namespace metal;",
                "struct MWXUniforms { float2 mwxRenderSize; float g_AudioSpectrum16Left[16]; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; float4 mwxTexture1Transform0; float4 mwxTexture1Transform1; };",
                "struct Output { float4 mwxFragColor [[color(0)]]; };",
                "fragment Output f() {",
                "    Output out;",
                "    float4 albedo = g_Texture0.sample(sourceSampler, uv);",
                "    float signal = g_Texture1.sample(signalSampler, uv).x;",
                "    float audio = uniforms.g_AudioSpectrum16Left[int(signal)].x;",
                "    albedo.xyz *= signal;",
                "    out.mwxFragColor = albedo;",
                "    return out;",
                "}",
            ].joined(separator: "\n")
            let authored = [
                "uniform sampler2D g_Texture0;",
                "uniform sampler2D g_Texture1;",
                "uniform float g_AudioSpectrum16Left[16];",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    vec4 albedo = texSample2D(g_Texture0, v_TexCoord);",
                "    float signal = texSample2D(g_Texture1, v_TexCoord).r;",
                "    albedo.rgb *= signal;",
                "    gl_FragColor = albedo;",
                "}",
            ].joined(separator: "\n")
            let composedMSL = [
                "#include <metal_stdlib>",
                "using namespace metal;",
                "struct MWXUniforms { float2 mwxRenderSize; float g_AudioSpectrum16Left[16]; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; float4 mwxTexture1Transform0; float4 mwxTexture1Transform1; };",
                "struct Output { float4 mwxFragColor [[color(0)]]; };",
                "fragment Output f() {",
                "    Output out;",
                "    float4 scene = g_Texture0.sample(sourceSampler, uv);",
                "    float4 rValue = g_Texture0.sample(sourceSampler, uv);",
                "    float4 gValue = g_Texture0.sample(sourceSampler, uv);",
                "    float4 bValue = g_Texture0.sample(sourceSampler, uv);",
                "    float signal = g_Texture1.sample(signalSampler, uv).x;",
                "    float audio = uniforms.g_AudioSpectrum16Left[int(signal)].x;",
                "    float3 finalColor = scene.rgb;",
                "    finalColor = mix(finalColor, rValue.rgb, 0.5);",
                "    finalColor += gValue.rgb * 0.1 + bValue.rgb * 0.1 + signal;",
                "    float alpha = scene.w;",
                "    out.mwxFragColor = float4(finalColor, alpha);",
                "    return out;",
                "}",
            ].joined(separator: "\n")
            let directMSL = [
                "#include <metal_stdlib>",
                "using namespace metal;",
                "struct MWXUniforms { float2 mwxRenderSize; float g_AudioSpectrum16Left[16]; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; float4 mwxTexture1Transform0; float4 mwxTexture1Transform1; };",
                "struct Output { float4 mwxFragColor [[color(0)]]; };",
                "fragment Output f() {",
                "    Output out;",
                "    float4 retained = g_Texture0.sample(sourceSampler, uv);",
                "    float4 shiftedRed = g_Texture0.sample(sourceSampler, uv + 0.01);",
                "    float4 shiftedBlue = g_Texture0.sample(sourceSampler, uv - 0.01);",
                "    float4 renamedCarrier = retained;",
                "    renamedCarrier.x = shiftedRed.x;",
                "    renamedCarrier.z = shiftedBlue.z;",
                "    out.mwxFragColor = renamedCarrier;",
                "    return out;",
                "}",
            ].joined(separator: "\n")
            let directAuthored = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    vec4 retained = texSample2D(g_Texture0, v_TexCoord);",
                "    vec4 shiftedRed = texSample2D(g_Texture0, v_TexCoord + 0.01);",
                "    vec4 shiftedBlue = texSample2D(g_Texture0, v_TexCoord - 0.01);",
                "    vec4 renamedCarrier = retained;",
                "    renamedCarrier.r = shiftedRed.r;",
                "    renamedCarrier.b = shiftedBlue.b;",
                "    gl_FragColor = renamedCarrier;",
                "}",
            ].joined(separator: "\n")
            let directReflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxRenderSize","type":"vec2","offset":0},{"name":"g_AudioSpectrum16Left","type":"float","offset":16,"array":[16]},{"name":"mwxTexture0Transform0","type":"vec4","offset":80},{"name":"mwxTexture0Transform1","type":"vec4","offset":96}]}},"ubos":[{"type":"_1","block_size":112,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0}]}"#.utf8)
            let directVertexReflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxRenderSize","type":"vec2","offset":0}]}},"ubos":[{"type":"_1","block_size":8,"set":0,"binding":8}],"textures":[]}"#.utf8)
            func build(
                _ msl: String,
                authoredSource: String? = nil,
                reflection: Data? = nil,
                vertexReflectionValue: Data? = nil
            ) -> Result<
                SceneGenericShaderProgramArtifact,
                SceneGenericShaderArtifactBuilder.Failure
            > {
                let authoredSource = authoredSource ?? authored
                return SceneGenericShaderArtifactBuilder.build(
                    requestKey: String(repeating: "b", count: 64),
                    backendID: "glslang-spirv-cross-msl-v2",
                    stages: [
                        .init(
                            name: "vertex", source: "void main() {}",
                            authoredSource: "void main() {}",
                            msl: vertexMSL,
                            reflection: vertexReflectionValue ?? vertexReflection
                        ),
                        .init(
                            name: "fragment", source: authoredSource,
                            authoredSource: authoredSource,
                            msl: msl, reflection: reflection ?? fragmentReflection
                        ),
                    ],
                    maximumArtifactBytes: 1_024_000
                )
            }
            let positive: SceneGenericShaderProgramArtifact?
            switch build(fragmentMSL) {
            case let .success(artifact): positive = artifact
            case .failure: positive = nil
            }
            let metal = positive?.program.metalSource ?? ""
            let composed: SceneGenericShaderProgramArtifact?
            let composedFailure: String?
            switch build(composedMSL) {
            case let .success(artifact): composed = artifact; composedFailure = nil
            case let .failure(failure): composed = nil; composedFailure = String(describing: failure)
            }
            let composedMetal = composed?.program.metalSource ?? ""
            let direct: SceneGenericShaderProgramArtifact?
            let directFailure: String?
            switch build(
                directMSL,
                authoredSource: directAuthored,
                reflection: directReflection,
                vertexReflectionValue: directVertexReflection
            ) {
            case let .success(artifact):
                direct = artifact
                directFailure = nil
            case let .failure(failure):
                direct = nil
                directFailure = String(describing: failure)
            }
            let directMetal = direct?.program.metalSource ?? ""
            let unrelatedAlphaRejected = exactColorTransferRejected(build(
                composedMSL.replacingOccurrences(
                    of: "float alpha = scene.w;",
                    with: "float alpha = g_Texture1.sample(signalSampler, uv).w;"
                )
            ))
            let mixedSlotRejected = exactColorTransferRejected(build(
                composedMSL.replacingOccurrences(
                    of: "float4 scene = g_Texture0.sample",
                    with: "float4 scene = g_Texture1.sample"
                )
            ))
            let nonAudioVectorReflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxRenderSize","type":"vec2","offset":0},{"name":"g_ColorArray","type":"vec4","offset":16,"array":[16]}]}},"ubos":[{"type":"_1","block_size":272,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0},{"name":"g_Texture1","binding":1}]}"#.utf8)
            let nonAudioVectorMetal = composedMSL
                .replacingOccurrences(
                    of: "float g_AudioSpectrum16Left[16]",
                    with: "float4 g_ColorArray[16]"
                )
                .replacingOccurrences(
                    of: "g_AudioSpectrum16Left[int(signal)].x",
                    with: "g_ColorArray[int(signal)].x"
                )
            let nonAudioVectorAuthored = authored
                .replacingOccurrences(
                    of: "uniform float g_AudioSpectrum16Left[16];",
                    with: "uniform vec4 g_ColorArray[16];"
                )
            let singleSampleComputedRGBA = [
                "#include <metal_stdlib>",
                "using namespace metal;",
                "struct MWXUniforms { float2 mwxRenderSize; };",
                "struct Output { float4 mwxFragColor [[color(0)]]; };",
                "fragment Output mwxGenericFragment() {",
                "    Output out = {};",
                "    float4 sample = g_Texture0.sample(sourceSampler, uv);",
                "    float4 albedo = sample;",
                "    albedo.xyz = ApplyBlending(9, albedo.xyz * tint0, albedo.xyz * tint1, pulse);",
                "    out.mwxFragColor = float4(fast::max(float3(0.0), albedo.xyz), albedo.w);",
                "    return out;",
                "}",
            ].joined(separator: "\n")
            let singleSampleAuthored = [
                "uniform sampler2D g_Texture0;",
                "uniform vec3 tint0;",
                "uniform vec3 tint1;",
                "uniform float pulse;",
                "varying vec2 v_TexCoord;",
                "vec3 ApplyBlending(int mode, vec3 a, vec3 b, float factor) {",
                "    return mix(a, min(a + b, CAST3(1)), factor);",
                "}",
                "void main() {",
                "    vec4 sample = texSample2D(g_Texture0, v_TexCoord);",
                "    vec4 albedo = sample;",
                "    albedo.rgb = ApplyBlending(9, albedo.rgb * tint0, albedo.rgb * tint1, pulse);",
                "    gl_FragColor = vec4(max(CAST3(0), albedo.rgb), albedo.a);",
                "}",
            ].joined(separator: "\n")
            let singleSampleScalarizedRGBA = singleSampleComputedRGBA
                .replacingOccurrences(
                    of: "    albedo.xyz = ApplyBlending(9, albedo.xyz * tint0, albedo.xyz * tint1, pulse);",
                    with: "    float3 param0 = albedo.xyz * tint0;\n"
                        + "    float3 param1 = albedo.xyz * tint1;\n"
                        + "    float3 next = ApplyBlending(9, param0, param1, pulse);\n"
                        + "    albedo.x = next.x;\n"
                        + "    albedo.y = next.y;\n"
                        + "    albedo.z = next.z;"
                )
            let singleSampleLowered =
                SceneGenericShaderStraightAlphaPreservingLowering
                    .lowerPreserving(
                        singleSampleComputedRGBA,
                        expectedSlot: 0
                    )
            let singleSampleArtifact: SceneGenericShaderProgramArtifact?
            let singleSampleBuilderFailure: String?
            switch build(
                singleSampleScalarizedRGBA,
                authoredSource: singleSampleAuthored,
                reflection: directReflection,
                vertexReflectionValue: directVertexReflection
            ) {
            case let .success(artifact):
                singleSampleArtifact = artifact
                singleSampleBuilderFailure = nil
            case let .failure(failure):
                singleSampleArtifact = nil
                singleSampleBuilderFailure = String(describing: failure)
            }
            let output = StraightPreservingBuilderOutput(
                positiveKind: positive?.program.colorTransfer.kind,
                positiveSlot: positive?.program.colorTransfer.slot,
                sampleUnpremultiplied: metal.contains(
                    "mwxGenericUnpremultiply(g_Texture0.sample(sourceSampler, uv))"
                ),
                outputPremultiplied: metal.contains(
                    "out.mwxFragColor = mwxGenericPremultiply(albedo);"
                ),
                helperPairPresent:
                    metal.contains("inline float4 mwxGenericUnpremultiply")
                    && metal.contains("inline float4 mwxGenericPremultiply"),
                wrongSlotRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "float4 albedo = g_Texture0.sample",
                        with: "float4 albedo = g_Texture1.sample"
                    )
                )),
                helperConflictRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "using namespace metal;",
                        with: "using namespace metal;\nfloat4 mwxGenericPremultiply(float4 value);"
                    )
                )),
                composedKind: composed?.program.colorTransfer.kind,
                composedFailure: composedFailure,
                composedSampleCount: composedMetal.components(separatedBy: "mwxGenericUnpremultiply(g_Texture0.sample").count - 1,
                composedOutputPremultiplied: composedMetal.contains(
                    "out.mwxFragColor = mwxGenericPremultiply(float4(finalColor, alpha));"
                ),
                composedMetal: composed?.program.metalSource,
                unrelatedAlphaRejected: unrelatedAlphaRejected,
                mixedSlotRejected: mixedSlotRejected,
                directKind: direct?.program.colorTransfer.kind,
                directFailure: directFailure,
                directSampleCount: directMetal.components(
                    separatedBy: "mwxGenericUnpremultiply(g_Texture0.sample"
                ).count - 1,
                directOutputPremultiplied: directMetal.contains(
                    "out.mwxFragColor = mwxGenericPremultiply(renamedCarrier);"
                ),
                directAlphaWriteRejected: exactColorTransferRejected(build(
                    directMSL.replacingOccurrences(
                        of: "    out.mwxFragColor = renamedCarrier;",
                        with: "    renamedCarrier.w *= 0.5;\n"
                            + "    out.mwxFragColor = renamedCarrier;"
                    ),
                    authoredSource: directAuthored,
                    reflection: directReflection,
                    vertexReflectionValue: directVertexReflection
                )),
                directHiddenSampleRejected: exactColorTransferRejected(build(
                    directMSL.replacingOccurrences(
                        of: "    float4 renamedCarrier = retained;",
                        with: "    float4 hiddenSample = g_Texture0.sample(sourceSampler, uv * 0.5);\n"
                            + "    float4 renamedCarrier = retained;"
                    ),
                    authoredSource: directAuthored,
                    reflection: directReflection,
                    vertexReflectionValue: directVertexReflection
                )),
                directWrongSlotRejected: exactColorTransferRejected(build(
                    directMSL.replacingOccurrences(
                        of: "float4 shiftedBlue = g_Texture0.sample",
                        with: "float4 shiftedBlue = g_Texture1.sample"
                    ),
                    authoredSource: directAuthored,
                    vertexReflectionValue: directVertexReflection
                )),
                nonAudioVectorArrayRejected: failedUniformMember(build(
                    nonAudioVectorMetal,
                    authoredSource: nonAudioVectorAuthored,
                    reflection: nonAudioVectorReflection
                )),
                singleSampleComputedRGBAAccepted: singleSampleLowered != nil,
                singleSampleScalarizedRGBAAccepted:
                    SceneGenericShaderStraightAlphaPreservingLowering
                        .lowerPreserving(
                            singleSampleScalarizedRGBA,
                            expectedSlot: 0
                        ) != nil,
                singleSampleBuilderAccepted:
                    singleSampleArtifact?.program.colorTransfer.kind
                        == "straight-alpha-preserving",
                singleSampleBuilderFailure: singleSampleBuilderFailure,
                singleSampleSourceTransfer: String(describing:
                    SceneAuthoredShaderColorTransferAnalyzer.analyze(
                        fragmentSource: singleSampleAuthored
                    )
                ),
                singleSampleUnpremultiplied: singleSampleLowered?.contains(
                    "float4 sample = mwxGenericUnpremultiply(g_Texture0.sample(sourceSampler, uv));"
                ) == true,
                singleSampleOutputPremultiplied: singleSampleLowered?.contains(
                    "out.mwxFragColor = mwxGenericPremultiply(float4(fast::max(float3(0.0), albedo.xyz), albedo.w));"
                ) == true,
                singleSampleExtraReadRejected:
                    SceneGenericShaderStraightAlphaPreservingLowering
                        .lowerPreserving(
                            singleSampleComputedRGBA.replacingOccurrences(
                                of: "    return out;",
                                with: "    float4 unexpected = out.mwxFragColor;\n"
                                    + "    return out;"
                            ),
                            expectedSlot: 0
                        ) == nil,
                singleSampleDuplicateSampleRejected:
                    SceneGenericShaderStraightAlphaPreservingLowering
                        .lowerPreserving(
                            singleSampleComputedRGBA.replacingOccurrences(
                                of: "    float4 albedo = sample;",
                                with: "    float4 hidden = g_Texture0.sample(sourceSampler, uv);\n"
                                    + "    float4 albedo = sample;"
                            ),
                            expectedSlot: 0
                        ) == nil,
                singleSampleConstantAlphaRejected:
                    SceneGenericShaderStraightAlphaPreservingLowering
                        .lowerPreserving(
                            singleSampleComputedRGBA.replacingOccurrences(
                                of: ", albedo.w);",
                                with: ", 1.0);"
                            ),
                            expectedSlot: 0
                        ) == nil,
                singleSampleRGBAlphaRejected:
                    SceneGenericShaderStraightAlphaPreservingLowering
                        .lowerPreserving(
                            singleSampleComputedRGBA.replacingOccurrences(
                                of: ", albedo.w);",
                                with: ", albedo.x);"
                            ),
                            expectedSlot: 0
                        ) == nil,
                singleSampleDetachedSampleRejected:
                    SceneGenericShaderStraightAlphaPreservingLowering
                        .lowerPreserving(
                            singleSampleComputedRGBA.replacingOccurrences(
                                of: "    float4 albedo = sample;",
                                with: "    float4 albedo = float4(1.0);"
                            ),
                            expectedSlot: 0
                        ) == nil,
                singleSampleSpacedSampleRejected:
                    SceneGenericShaderStraightAlphaPreservingLowering
                        .lowerPreserving(
                            singleSampleComputedRGBA.replacingOccurrences(
                                of: "    float4 albedo = sample;",
                                with: "    float4 hidden = g_Texture0 .sample (sourceSampler, uv);\n"
                                    + "    float4 albedo = sample;"
                            ),
                            expectedSlot: 0
                        ) == nil,
                singleSampleTextureReadRejected:
                    SceneGenericShaderStraightAlphaPreservingLowering
                        .lowerPreserving(
                            singleSampleComputedRGBA.replacingOccurrences(
                                of: "    float4 albedo = sample;",
                                with: "    float4 hidden = g_Texture0.read(uint2(0));\n"
                                    + "    float4 albedo = sample;"
                            ),
                            expectedSlot: 0
                        ) == nil
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-straight-attenuation" {
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxRenderSize","type":"vec2","offset":0},{"name":"mwxTexture0Transform0","type":"vec4","offset":16},{"name":"mwxTexture0Transform1","type":"vec4","offset":32}]},"_2":{"members":[]}},"ubos":[{"type":"_1","block_size":48,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float2 mwxRenderSize; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };"
            let fragmentMSL = [
                "#include <metal_stdlib>",
                "using namespace metal;",
                "struct MWXUniforms { float2 mwxRenderSize; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };",
                "struct Output { float4 mwxFragColor [[color(0)]]; };",
                "fragment Output f() {",
                "    Output out;",
                "    float4 albedo = g_Texture0.sample(sourceSampler, uv);",
                "    float delta = dot(abs(keyColor - albedo.xyz), float3(1.0));",
                "    float blend = smoothstep(0.001, 0.002 + fuzz, delta - tolerance);",
                "    albedo.w *= mix(keyAlpha, 1.0, blend);",
                "    out.mwxFragColor = albedo;",
                "    return out;",
                "}",
            ].joined(separator: "\n")
            let authored = [
                "uniform sampler2D g_Texture0;",
                "varying vec2 v_TexCoord;",
                "void main() {",
                "    vec4 albedo = texSample2D(g_Texture0, v_TexCoord);",
                "    float delta = dot(abs(keyColor - albedo.rgb), vec3(1.0));",
                "    float blend = smoothstep(0.001, 0.002 + fuzz, delta - tolerance);",
                "    albedo.a *= mix(keyAlpha, 1.0, blend);",
                "    gl_FragColor = albedo;",
                "}",
            ].joined(separator: "\n")
            func build(_ msl: String) -> Result<
                SceneGenericShaderProgramArtifact,
                SceneGenericShaderArtifactBuilder.Failure
            > {
                SceneGenericShaderArtifactBuilder.build(
                    requestKey: String(repeating: "c", count: 64),
                    backendID: "glslang-spirv-cross-msl-v2",
                    stages: [
                        .init(
                            name: "vertex", source: "void main() {}",
                            authoredSource: "void main() {}",
                            msl: vertexMSL, reflection: reflection
                        ),
                        .init(
                            name: "fragment", source: authored,
                            authoredSource: authored,
                            msl: msl, reflection: reflection
                        ),
                    ],
                    maximumArtifactBytes: 1_024_000
                )
            }
            let positive: SceneGenericShaderProgramArtifact?
            switch build(fragmentMSL) {
            case let .success(artifact): positive = artifact
            case .failure: positive = nil
            }
            let metal = positive?.program.metalSource ?? ""
            let output = StraightAttenuationBuilderOutput(
                analyzedTransfer: colorTransferName(
                    SceneAuthoredShaderColorTransferAnalyzer.analyze(
                        fragmentSource: authored
                    )
                ),
                positiveKind: positive?.program.colorTransfer.kind,
                positiveSlot: positive?.program.colorTransfer.slot,
                sampleUnpremultiplied: metal.contains(
                    "float4 albedo = mwxGenericUnpremultiply("
                        + "g_Texture0.sample(sourceSampler, uv));"
                ),
                alphaOnlyMutationPreserved: metal.contains(
                    "albedo.w *= mix(keyAlpha, 1.0, blend);"
                ) && !metal.contains(
                    "albedo *= mix(keyAlpha, 1.0, blend);"
                ),
                outputPremultiplied: metal.contains(
                    "out.mwxFragColor = mwxGenericPremultiply(albedo);"
                ),
                unrelatedAlphaReadRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "float delta = dot(abs(keyColor - albedo.xyz), float3(1.0));",
                        with: "float delta = albedo.w + dot(abs(keyColor - albedo.xyz), float3(1.0));"
                    )
                )),
                wholeVectorUseRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "float delta = dot(abs(keyColor - albedo.xyz), float3(1.0));",
                        with: "float delta = length(albedo);"
                    )
                )),
                rgbWriteRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "    albedo.w *= mix(keyAlpha, 1.0, blend);",
                        with: "    albedo.xyz *= blend;\n    albedo.w *= mix(keyAlpha, 1.0, blend);"
                    )
                ))
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-straight-rgb-scalar-alpha" {
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxTexture0Transform0","type":"vec4","offset":0},{"name":"mwxTexture0Transform1","type":"vec4","offset":16},{"name":"mwxTexture1Transform0","type":"vec4","offset":32},{"name":"mwxTexture1Transform1","type":"vec4","offset":48}]}},"ubos":[{"type":"_1","block_size":64,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0},{"name":"g_Texture1","binding":1}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; float4 mwxTexture1Transform0; float4 mwxTexture1Transform1; };"
            let fragmentMSL = [
                "#include <metal_stdlib>",
                "using namespace metal;",
                "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; float4 mwxTexture1Transform0; float4 mwxTexture1Transform1; };",
                "struct Output { float4 mwxFragColor [[color(0)]]; };",
                "fragment Output f() {",
                "    Output out;",
                "    float4 mwx_sample = g_Texture0.sample(sourceSampler, uv);",
                "    float4 albedo = mwx_sample;",
                "    float pulse = 0.0;",
                "    pulse = smoothstep(low, high, sin(time) * 0.5 + 0.5) * amount;",
                "    float noise = g_Texture1.sample(noiseSampler, noiseUV).x * noiseAmount;",
                "    pulse += noise;",
                "    pulse = powr(pulse, power);",
                "    albedo.w *= pulse;",
                "    out.mwxFragColor = float4(fast::max(float3(0.0), albedo.xyz), albedo.w);",
                "    return out;",
                "}",
            ].joined(separator: "\n")
            let authored = [
                "uniform sampler2D g_Texture0;",
                "uniform sampler2D g_Texture1;",
                "uniform float g_Time;",
                "uniform float g_PulseSpeed;",
                "uniform float g_PulsePhase;",
                "uniform float g_PulseAmount;",
                "uniform vec2 g_PulseThresholds;",
                "uniform float g_NoiseSpeed;",
                "uniform float g_NoiseAmount;",
                "uniform float g_Power;",
                "varying vec4 v_TexCoord;",
                "void main() {",
                "    vec4 sample = texSample2D(g_Texture0, v_TexCoord.xy);",
                "    vec4 albedo = sample;",
                "    float pulse = 0.0;",
                "    pulse = smoothstep(g_PulseThresholds.x, g_PulseThresholds.y, sin(g_Time * g_PulseSpeed + g_PulsePhase) * 0.5 + 0.5) * g_PulseAmount;",
                "    float noise = texSample2D(g_Texture1, vec2(g_Time, g_Time * 0.333) * g_NoiseSpeed).r * g_NoiseAmount;",
                "    pulse += noise;",
                "    pulse = pow(pulse, g_Power);",
                "    albedo.a *= pulse;",
                "    gl_FragColor = vec4(max(CAST3(0), albedo.rgb), albedo.a);",
                "}",
            ].joined(separator: "\n")
            let maskedReflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxTexture0Transform0","type":"vec4","offset":0},{"name":"mwxTexture0Transform1","type":"vec4","offset":16},{"name":"mwxTexture1Transform0","type":"vec4","offset":32},{"name":"mwxTexture1Transform1","type":"vec4","offset":48},{"name":"mwxTexture2Transform0","type":"vec4","offset":64},{"name":"mwxTexture2Transform1","type":"vec4","offset":80}]}},"ubos":[{"type":"_1","block_size":96,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0},{"name":"g_Texture1","binding":1},{"name":"g_Texture2","binding":2}]}"#.utf8)
            let maskedVertexMSL = "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; float4 mwxTexture1Transform0; float4 mwxTexture1Transform1; float4 mwxTexture2Transform0; float4 mwxTexture2Transform1; };"
            let maskedFragmentMSL = fragmentMSL.replacingOccurrences(
                of: "    albedo.w *= pulse;\n",
                with: "    albedo.w *= pulse;\n"
                    + "    float mask = g_Texture2.sample(maskSampler, maskUV).x;\n"
                    + "    albedo = mix(mwx_sample, albedo, float4(mask));\n"
            )
            let maskedAuthored = authored.replacingOccurrences(
                of: "    albedo.a *= pulse;\n",
                with: "    albedo.a *= pulse;\n"
                    + "    float mask = texSample2D(g_Texture2, v_TexCoord.zw).r;\n"
                    + "    albedo = mix(sample, albedo, mask);\n"
            ).replacingOccurrences(
                of: "uniform sampler2D g_Texture1;\n",
                with: "uniform sampler2D g_Texture1;\nuniform sampler2D g_Texture2;\n"
            )
            func build(
                _ msl: String,
                authoredSource: String? = nil,
                reflectionData: Data? = nil,
                vertexSource: String? = nil
            ) -> Result<
                SceneGenericShaderProgramArtifact,
                SceneGenericShaderArtifactBuilder.Failure
            > {
                let actualAuthored = authoredSource ?? authored
                let actualReflection = reflectionData ?? reflection
                return SceneGenericShaderArtifactBuilder.build(
                    requestKey: String(repeating: "9", count: 64),
                    backendID: "glslang-spirv-cross-msl-v2",
                    stages: [
                        .init(
                            name: "vertex", source: "void main() {}",
                            authoredSource: "void main() {}",
                            msl: vertexSource ?? vertexMSL,
                            reflection: actualReflection
                        ),
                        .init(
                            name: "fragment", source: actualAuthored,
                            authoredSource: actualAuthored,
                            msl: msl, reflection: actualReflection
                        ),
                    ],
                    maximumArtifactBytes: 1_024_000
                )
            }
            let positive: SceneGenericShaderProgramArtifact?
            switch build(fragmentMSL) {
            case let .success(artifact): positive = artifact
            case .failure: positive = nil
            }
            let metal = positive?.program.metalSource ?? ""
            let masked: SceneGenericShaderProgramArtifact?
            switch build(
                maskedFragmentMSL,
                authoredSource: maskedAuthored,
                reflectionData: maskedReflection,
                vertexSource: maskedVertexMSL
            ) {
            case let .success(artifact): masked = artifact
            case .failure: masked = nil
            }
            let maskedMetal = masked?.program.metalSource ?? ""
            let output = StraightRGBScalarAlphaBuilderOutput(
                analyzedTransfer: colorTransferName(
                    SceneAuthoredShaderColorTransferAnalyzer.analyze(
                        fragmentSource: authored
                    )
                ),
                positiveKind: positive?.program.colorTransfer.kind,
                positiveSlot: positive?.program.colorTransfer.slot,
                sourceSampleUnpremultiplied: metal.contains(
                    "float4 mwx_sample = mwxGenericUnpremultiply("
                        + "g_Texture0.sample(sourceSampler, uv));"
                ),
                auxiliarySamplePreserved: metal.contains(
                    "float noise = g_Texture1.sample(noiseSampler, noiseUV).x * noiseAmount;"
                ) && !metal.contains(
                    "mwxGenericUnpremultiply(g_Texture1.sample"
                ),
                outputPremultiplied: metal.contains(
                    "out.mwxFragColor = mwxGenericPremultiply("
                        + "float4(fast::max(float3(0.0), albedo.xyz), albedo.w));"
                ),
                missingAuxiliaryRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "    float noise = g_Texture1.sample(noiseSampler, noiseUV).x * noiseAmount;",
                        with: "    float noise = noiseAmount;"
                    )
                )),
                duplicateAuxiliaryRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "    pulse += noise;",
                        with: "    float extra = g_Texture1.sample(noiseSampler, uv).x;\n    pulse += noise + extra;"
                    )
                )),
                rgbWriteRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "    albedo.w *= pulse;",
                        with: "    albedo.xyz *= pulse;\n    albedo.w *= pulse;"
                    )
                )),
                outputShapeRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "float4(fast::max(float3(0.0), albedo.xyz), albedo.w)",
                        with: "float4(albedo.xyz, albedo.w)"
                    )
                )),
                maskedAccepted: masked != nil,
                maskedSourceSampleUnpremultiplied: maskedMetal.contains(
                    "float4 mwx_sample = mwxGenericUnpremultiply("
                        + "g_Texture0.sample(sourceSampler, uv));"
                ),
                maskedDataSamplesPreserved: maskedMetal.contains(
                    "float noise = g_Texture1.sample(noiseSampler, noiseUV).x * noiseAmount;"
                ) && maskedMetal.contains(
                    "float mask = g_Texture2.sample(maskSampler, maskUV).x;"
                ) && !maskedMetal.contains(
                    "mwxGenericUnpremultiply(g_Texture1.sample"
                ) && !maskedMetal.contains(
                    "mwxGenericUnpremultiply(g_Texture2.sample"
                ),
                maskedOutputPremultiplied: maskedMetal.contains(
                    "out.mwxFragColor = mwxGenericPremultiply("
                        + "float4(fast::max(float3(0.0), albedo.xyz), albedo.w));"
                ),
                maskedCompilerTransformRejected: exactColorTransferRejected(build(
                    maskedFragmentMSL.replacingOccurrences(
                        of: "float mask = g_Texture2.sample(maskSampler, maskUV).x;",
                        with: "float mask = g_Texture2.sample(maskSampler, maskUV).x * noiseAmount;"
                    ),
                    authoredSource: maskedAuthored,
                    reflectionData: maskedReflection,
                    vertexSource: maskedVertexMSL
                )),
                maskedCompilerOrderRejected: exactColorTransferRejected(build(
                    maskedFragmentMSL.replacingOccurrences(
                        of: "    albedo.w *= pulse;\n    float mask = g_Texture2.sample(maskSampler, maskUV).x;",
                        with: "    float mask = g_Texture2.sample(maskSampler, maskUV).x;\n    albedo.w *= pulse;"
                    ),
                    authoredSource: maskedAuthored,
                    reflectionData: maskedReflection,
                    vertexSource: maskedVertexMSL
                )),
                maskedCompilerControlFlowRejected: exactColorTransferRejected(build(
                    maskedFragmentMSL.replacingOccurrences(
                        of: "    float mask = g_Texture2.sample(maskSampler, maskUV).x;\n"
                            + "    albedo = mix(mwx_sample, albedo, float4(mask));",
                        with: "    if (false) {\n"
                            + "        float mask = g_Texture2.sample(maskSampler, maskUV).x;\n"
                            + "        albedo = mix(mwx_sample, albedo, float4(mask));\n"
                            + "    }"
                    ),
                    authoredSource: maskedAuthored,
                    reflectionData: maskedReflection,
                    vertexSource: maskedVertexMSL
                )),
                maskedCompilerMixRejected: exactColorTransferRejected(build(
                    maskedFragmentMSL.replacingOccurrences(
                        of: "albedo = mix(mwx_sample, albedo, float4(mask));",
                        with: "albedo = mix(albedo, mwx_sample, float4(mask));"
                    ),
                    authoredSource: maskedAuthored,
                    reflectionData: maskedReflection,
                    vertexSource: maskedVertexMSL
                ))
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-default-straight-boundary" {
            let authored = """
            uniform sampler2D g_Texture0;
            uniform sampler2D g_Texture1;
            uniform float g_Amount;
            varying vec2 v_TexCoord;
            vec4 chooseCarrier(vec2 point) {
                vec4 first = texSample2D(g_Texture0, point);
                vec4 second = texSample2D(g_Texture0, point);
                return mix(first, second, g_Amount);
            }
            void main() {
                vec4 albedo = chooseCarrier(v_TexCoord);
                float mask = texSample2D(g_Texture1, v_TexCoord).r;
                if (mask < 0.5) { gl_FragColor = albedo; return; }
                gl_FragColor = vec4(albedo.rgb * mask, albedo.a);
            }
            """
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxRenderSize","type":"vec2","offset":0},{"name":"g_Amount","type":"float","offset":8}]}},"ubos":[{"type":"_1","block_size":16,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0},{"name":"g_Texture1","binding":1}]}"#.utf8)
            let vertexMSL = """
            #include <metal_stdlib>
            using namespace metal;
            struct MWXUniforms { float2 mwxRenderSize; float g_Amount; };
            vertex float4 mwxGenericVertex(uint vertexID [[vertex_id]], constant MWXUniforms& uniforms [[buffer(8)]]) {
                return float4(uniforms.mwxRenderSize, 0.0, 1.0);
            }
            """
            let fragmentMSL = """
            #include <metal_stdlib>
            using namespace metal;
            struct MWXUniforms { float2 mwxRenderSize; float g_Amount; };
            struct Output { float4 mwxFragColor [[color(0)]]; };
            float4 chooseCarrier(texture2d<float> g_Texture0, sampler sourceSampler, float2 uv, constant MWXUniforms& uniforms) {
                float4 first = g_Texture0.sample(sourceSampler, uv);
                float4 second = g_Texture0.sample(sourceSampler, uv);
                return mix(first, second, float4(uniforms.g_Amount));
            }
            fragment Output mwxGenericFragment(texture2d<float> g_Texture0 [[texture(0)]], texture2d<float> g_Texture1 [[texture(1)]], sampler sourceSampler [[sampler(0)]], sampler maskSampler [[sampler(1)]], constant MWXUniforms& uniforms [[buffer(8)]]) {
                Output out = {};
                float2 uv = float2(0.5);
                float4 albedo = chooseCarrier(g_Texture0, sourceSampler, uv, uniforms);
                float mask = g_Texture1.sample(maskSampler, uv).x;
                if (mask < 0.5) {
                    out.mwxFragColor = albedo;
                    return out;
                }
                out.mwxFragColor = float4(albedo.xyz * mask, albedo.w);
                return out;
            }
            """
            let boundary = SceneShaderColorBoundary(colorInputSlots: [0], outputRepresentation: .straightAlpha)
            let key = String(repeating: "b", count: 64)
            func build(_ msl: String, authoredSource: String? = nil,
                       boundary requested: SceneShaderColorBoundary? = nil,
                       semantics: SceneGenericShaderOutputSemantics = .color,
                       expected: SceneGenericShaderExpectedColorTransfer? = nil)
                -> Result<SceneGenericShaderProgramArtifact, SceneGenericShaderArtifactBuilder.Failure> {
                SceneGenericShaderArtifactBuilder.build(requestKey: key,
                    backendID: "glslang-spirv-cross-msl-v2", outputSemantics: semantics,
                    expectedColorTransfer: expected, colorBoundary: requested ?? boundary,
                    stages: [.init(name: "vertex", source: "void main() {}", authoredSource: "void main() {}",
                                   msl: vertexMSL, reflection: reflection),
                             .init(name: "fragment", source: authoredSource ?? authored,
                                   authoredSource: authoredSource ?? authored, msl: msl, reflection: reflection)],
                    maximumArtifactBytes: 1_024_000)
            }
            func decode(_ result: Result<SceneGenericShaderProgramArtifact, SceneGenericShaderArtifactBuilder.Failure>)
                -> SceneAuthoredShaderProgram? {
                guard case let .success(artifact) = result,
                      let decoded = try? JSONDecoder().decode(SceneGenericShaderProgramArtifact.self,
                        from: JSONEncoder().encode(artifact)) else { return nil }
                return decoded.makeProgram(expectedKey: key, expectedColorBoundary: boundary,
                    expectedColorTransfer: .unresolved, expectedFragmentOutputChannelUse: .unproven)
            }
            let built = build(fragmentMSL)
            let program = decode(built)
            let lowered = program?.metalSource ?? ""
            let transfer: SceneGenericShaderProgramArtifact.Program.ColorTransfer?
            let failure: String?
            switch built {
            case let .success(artifact): transfer = artifact.program.colorTransfer; failure = nil
            case let .failure(reason): transfer = nil; failure = String(describing: reason)
            }
            let output = DefaultStraightBoundaryBuilderOutput(
                positiveKind: transfer?.kind, positiveSlots: transfer?.slots,
                builderFailure: failure, decodedBackend: program?.backend.rawValue,
                colorBoundaryPreserved: program?.colorBoundary == boundary,
                sourceSampleAdaptationCount: lowered.components(separatedBy:
                    "mwxStraightColorInput(g_Texture0.sample(sourceSampler, uv),").count - 1,
                maskSampleUntouched: lowered.contains(
                    "float mask = g_Texture1.sample(maskSampler, uv).x;"
                ) && !lowered.contains("mwxStraightColorInput(g_Texture1"),
                bothReturnsAdapted: lowered.components(separatedBy:
                    "out.mwxFragColor = mwxStraightColorOutput(out.mwxFragColor);").count == 3,
                helperAndDynamicUniformPreserved: lowered.contains("chooseCarrier(g_Texture0, sourceSampler, uv, uniforms)")
                    && program?.uniformLayout.fields.contains(where: { $0.authoredName == "g_Amount" && $0.type == .float }) == true,
                renamedHelperProgramAccepted: decode(build(fragmentMSL.replacingOccurrences(of: "chooseCarrier", with: "independentCarrier"),
                    authoredSource: authored.replacingOccurrences(of: "chooseCarrier", with: "independentCarrier"))) != nil,
                missingReturnRejected: failedResult(build(fragmentMSL.replacingOccurrences(of: "return out;", with: "discard_fragment();"))),
                helperConflictRejected: failedResult(build(fragmentMSL.replacingOccurrences(of: "using namespace metal;",
                    with: "using namespace metal;\nfloat4 mwxStraightColorInput(float4 value);"))),
                alphaOnlyMisuseRejected: failedResult(build(fragmentMSL,
                    boundary: .init(colorInputSlots: [0], outputRepresentation: .straightAlpha, alphaInputSlots: [1]))),
                dataOutputBoundaryRejected: failedResult(build(fragmentMSL, semantics: .redGreenUnorm)),
                signalExpectationStaysRejected: failedResult(build(fragmentMSL,
                    expected: SceneGenericShaderExpectedColorTransfer(.independentAlphaSignalPreserving(textureSlot: 0),
                        accumulatorLoopWork: 120, usesRGBA8UnormAttachmentBoundary: true)))
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-straight-output" {
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxRenderSize","type":"vec2","offset":0},{"name":"mwxTexture0Transform0","type":"vec4","offset":16},{"name":"mwxTexture0Transform1","type":"vec4","offset":32}]}},"ubos":[{"type":"_1","block_size":48,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float2 mwxRenderSize; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };"
            let fragmentMSL = [
                "#include <metal_stdlib>",
                "using namespace metal;",
                "struct MWXUniforms { float2 mwxRenderSize; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };",
                "struct Output { float4 mwxFragColor [[color(0)]]; };",
                "fragment Output f() {",
                "    Output out;",
                "    float4 scene = g_Texture0.sample(sourceSampler, uv);",
                "    float3 finalColor = mix(float3(1.0), scene.xyz, scene.w);",
                "    float alpha = bar;",
                "    out.mwxFragColor = float4(finalColor, alpha);",
                "    return out;",
                "}",
            ].joined(separator: "\n")
            let authored = [
                "uniform sampler2D g_Texture0;",
                "uniform vec3 u_BarColor;",
                "uniform float u_BarOpacity;",
                "varying vec2 v_TexCoord;",
                "vec3 ApplyBlending(const int mode, in vec3 A, in vec3 B, in float opacity) {",
                "    return mix(A, (B), opacity);",
                "}",
                "void main() {",
                "    float bar = v_TexCoord.x;",
                "    vec3 finalColor = u_BarColor;",
                "    vec4 scene = texSample2D(g_Texture0, v_TexCoord);",
                "    finalColor = ApplyBlending(0, mix(finalColor.rgb, scene.rgb, scene.a), finalColor.rgb, bar * u_BarOpacity);",
                "    float alpha = bar * u_BarOpacity;",
                "    gl_FragColor = vec4(finalColor, alpha);",
                "}",
            ].joined(separator: "\n")
            func build(_ msl: String) -> Result<
                SceneGenericShaderProgramArtifact,
                SceneGenericShaderArtifactBuilder.Failure
            > {
                SceneGenericShaderArtifactBuilder.build(
                    requestKey: String(repeating: "e", count: 64),
                    backendID: "glslang-spirv-cross-msl-v2",
                    stages: [
                        .init(
                            name: "vertex", source: "void main() {}",
                            authoredSource: "void main() {}",
                            msl: vertexMSL, reflection: reflection
                        ),
                        .init(
                            name: "fragment", source: authored,
                            authoredSource: authored,
                            msl: msl, reflection: reflection
                        ),
                    ],
                    maximumArtifactBytes: 1_024_000
                )
            }
            let positive: SceneGenericShaderProgramArtifact?
            switch build(fragmentMSL) {
            case let .success(artifact): positive = artifact
            case .failure: positive = nil
            }
            let metal = positive?.program.metalSource ?? ""
            let output = StraightOutputBuilderOutput(
                analyzedTransfer: colorTransferName(
                    SceneAuthoredShaderColorTransferAnalyzer.analyze(
                        fragmentSource: authored
                    )
                ),
                positiveKind: positive?.program.colorTransfer.kind,
                positiveSlot: positive?.program.colorTransfer.slot,
                sampleUnpremultiplied: metal.contains(
                    "mwxGenericUnpremultiply(g_Texture0.sample(sourceSampler, uv))"
                ),
                outputPremultiplied: metal.contains(
                    "out.mwxFragColor = mwxGenericPremultiply(float4(finalColor, alpha));"
                ),
                wrongSlotRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "float4 scene = g_Texture0.sample",
                        with: "float4 scene = g_Texture1.sample"
                    )
                )),
                duplicateOutputRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "    return out;",
                        with: "    out.mwxFragColor = float4(finalColor, alpha);\n    return out;"
                    )
                )),
                helperConflictRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "using namespace metal;",
                        with: "using namespace metal;\nfloat4 mwxGenericPremultiply(float4 value);"
                    )
                ))
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-compiler-spilled-overlay" {
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"g_Multiply","type":"float","offset":0},{"name":"g_AlphaMultiply","type":"float","offset":4},{"name":"mwxTexture0Transform0","type":"vec4","offset":16},{"name":"mwxTexture0Transform1","type":"vec4","offset":32},{"name":"mwxTexture1Transform0","type":"vec4","offset":48},{"name":"mwxTexture1Transform1","type":"vec4","offset":64}]}},"ubos":[{"type":"_1","block_size":80,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0},{"name":"g_Texture1","binding":1}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float g_Multiply; float g_AlphaMultiply; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; float4 mwxTexture1Transform0; float4 mwxTexture1Transform1; };"
            let authored = [
                "uniform sampler2D g_Texture0;",
                "uniform sampler2D g_Texture1;",
                "uniform float g_Multiply;",
                "uniform float g_AlphaMultiply;",
                "varying vec4 v_TexCoord;",
                "vec3 ApplyBlending(const int mode, in vec3 base, in vec3 blend, in float opacity) {",
                "    return mix(base, blend, opacity);",
                "}",
                "void main() {",
                "    vec4 albedo = texSample2D(g_Texture0, v_TexCoord.xy);",
                "    vec4 blendColors = texSample2D(g_Texture1, v_TexCoord.zw);",
                "    float blendAlpha = g_Multiply * blendColors.a;",
                "    albedo.rgb = ApplyBlending(0, albedo.rgb, blendColors.rgb, blendAlpha);",
                "    albedo.a = blendColors.a * g_AlphaMultiply;",
                "    gl_FragColor = albedo;",
                "}",
            ].joined(separator: "\n")
            let fragmentMSL = [
                "#include <metal_stdlib>",
                "using namespace metal;",
                "struct MWXUniforms { float g_Multiply; float g_AlphaMultiply; float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; float4 mwxTexture1Transform0; float4 mwxTexture1Transform1; };",
                "struct Output { float4 mwxFragColor [[color(0)]]; };",
                "fragment Output f(constant MWXUniforms& uniforms, texture2d<float> g_Texture0, texture2d<float> g_Texture1) {",
                "    Output out;",
                "    float4 albedo = g_Texture0.sample(sourceSampler, uv);",
                "    float4 blendColors = g_Texture1.sample(blendSampler, blendUV);",
                "    float blendAlpha = uniforms.g_Multiply * blendColors.w;",
                "    float3 param_3 = albedo.xyz;",
                "    float3 param_4 = blendColors.xyz;",
                "    float param_5 = blendAlpha;",
                "    float3 _141 = ApplyBlending(0, param_3, param_4, param_5);",
                "    albedo.x = _141.x;",
                "    albedo.y = _141.y;",
                "    albedo.z = _141.z;",
                "    albedo.w = blendColors.w * uniforms.g_AlphaMultiply;",
                "    out.mwxFragColor = albedo;",
                "    return out;",
                "}",
            ].joined(separator: "\n")
            func build(_ msl: String) -> Result<
                SceneGenericShaderProgramArtifact,
                SceneGenericShaderArtifactBuilder.Failure
            > {
                SceneGenericShaderArtifactBuilder.build(
                    requestKey: String(repeating: "f", count: 64),
                    backendID: "glslang-spirv-cross-msl-v2",
                    premultipliedColorInputSlots: [1],
                    stages: [
                        .init(
                            name: "vertex", source: "void main() {}",
                            authoredSource: "void main() {}",
                            msl: vertexMSL, reflection: reflection
                        ),
                        .init(
                            name: "fragment", source: authored,
                            authoredSource: authored,
                            msl: msl, reflection: reflection
                        ),
                    ],
                    maximumArtifactBytes: 1_024_000
                )
            }
            let positive: SceneGenericShaderProgramArtifact?
            switch build(fragmentMSL) {
            case let .success(artifact): positive = artifact
            case .failure: positive = nil
            }
            let metal = positive?.program.metalSource ?? ""
            let output = CompilerSpilledOverlayBuilderOutput(
                positiveKind: positive?.program.colorTransfer.kind,
                sourceSampleUnpremultiplied: metal.contains(
                    "mwxGenericUnpremultiply(g_Texture0.sample(sourceSampler, uv))"
                ),
                providerSampleUnpremultiplied: metal.contains(
                    "mwxGenericUnpremultiply(g_Texture1.sample(blendSampler, blendUV))"
                ),
                outputPremultiplied: metal.contains(
                    "out.mwxFragColor = mwxGenericPremultiply(albedo);"
                ),
                swappedInputRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "ApplyBlending(0, param_3, param_4, param_5)",
                        with: "ApplyBlending(0, param_4, param_3, param_5)"
                    )
                )),
                wrongComponentRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "albedo.z = _141.z;",
                        with: "albedo.z = _141.y;"
                    )
                )),
                zeroWeightRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "float blendAlpha = uniforms.g_Multiply * blendColors.w;",
                        with: "float blendAlpha = 0.0;"
                    )
                )),
                hiddenSampleRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "    return out;",
                        with: "    float4 hidden = g_Texture1.sample(blendSampler, uv);\n    return out;"
                    )
                ))
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--builder-conditional-straight" {
            let reflection = Data(#"{"types":{"_1":{"members":[{"name":"mwxTexture0Transform0","type":"vec4","offset":0},{"name":"mwxTexture0Transform1","type":"vec4","offset":16}]}},"ubos":[{"type":"_1","block_size":32,"set":0,"binding":8}],"textures":[{"name":"g_Texture0","binding":0}]}"#.utf8)
            let vertexMSL = "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };"
            let fragmentMSL = [
                "#include <metal_stdlib>",
                "using namespace metal;",
                "struct MWXUniforms { float4 mwxTexture0Transform0; float4 mwxTexture0Transform1; };",
                "struct Output { float4 mwxFragColor [[color(0)]]; };",
                "fragment Output f() {",
                "    Output out;",
                "    float4 base = g_Texture0.sample(sourceSampler, uv);",
                "    float4 reflected = g_Texture0.sample(sourceSampler, reflectedUV);",
                "    if (base.w > border) {",
                "        out.mwxFragColor = base;",
                "    } else if (reflected.w > 0.0) {",
                "        float3 color = mix(base.xyz, shadowColor, weight);",
                "        out.mwxFragColor.x = color.x;",
                "        out.mwxFragColor.y = color.y;",
                "        out.mwxFragColor.z = color.z;",
                "        out.mwxFragColor.w = min(1.0, base.w + reflected.w * weight);",
                "    } else {",
                "        out.mwxFragColor = base;",
                "    }",
                "    return out;",
                "}",
            ].joined(separator: "\n")
            let authored = [
                "uniform sampler2D g_Texture0;",
                "uniform float g_Border;",
                "uniform float g_ScalarWeight;",
                "uniform vec3 g_Shadow;",
                "varying vec2 v_TexCoord;",
                "vec3 ApplyBlending(const int mode, in vec3 base, in vec3 blend, in float opacity) {",
                "    return mix(base, blend, opacity);",
                "}",
                "void main() {",
                "    vec4 base = texSample2D(g_Texture0, v_TexCoord);",
                "    vec4 reflected = texSample2D(g_Texture0, v_TexCoord + vec2(0.25, 0.0));",
                "    if (base.a > g_Border) {",
                "        gl_FragColor = base;",
                "    } else if (reflected.a > 0.0) {",
                "        gl_FragColor.rgb = ApplyBlending(0, base.rgb, g_Shadow, g_ScalarWeight);",
                "        gl_FragColor.a = min(1.0, base.a + reflected.a * g_ScalarWeight);",
                "    } else {",
                "        gl_FragColor = base;",
                "    }",
                "}",
            ].joined(separator: "\n")
            func build(_ msl: String) -> Result<
                SceneGenericShaderProgramArtifact,
                SceneGenericShaderArtifactBuilder.Failure
            > {
                SceneGenericShaderArtifactBuilder.build(
                    requestKey: String(repeating: "d", count: 64),
                    backendID: "glslang-spirv-cross-msl-v2",
                    stages: [
                        .init(
                            name: "vertex", source: "void main() {}",
                            authoredSource: "void main() {}",
                            msl: vertexMSL, reflection: reflection
                        ),
                        .init(
                            name: "fragment", source: authored,
                            authoredSource: authored,
                            msl: msl, reflection: reflection
                        ),
                    ],
                    maximumArtifactBytes: 1_024_000
                )
            }
            let positive: SceneGenericShaderProgramArtifact?
            switch build(fragmentMSL) {
            case let .success(artifact): positive = artifact
            case .failure: positive = nil
            }
            let metal = positive?.program.metalSource ?? ""
            let output = ConditionalStraightBuilderOutput(
                positiveKind: positive?.program.colorTransfer.kind,
                positiveSlot: positive?.program.colorTransfer.slot,
                unpremultipliedSamples: metal.components(
                    separatedBy: "mwxGenericUnpremultiply(g_Texture0.sample"
                ).count - 1,
                terminalPremultiply: metal.contains(
                    "out.mwxFragColor = mwxGenericPremultiply(out.mwxFragColor);"
                ),
                missingSampleRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "float4 reflected = g_Texture0.sample(sourceSampler, reflectedUV);",
                        with: "float4 reflected = float4(0.0);"
                    )
                )),
                wrongAlphaWriteRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "out.mwxFragColor.w = min",
                        with: "out.mwxFragColor.x = min"
                    )
                )),
                outputReadRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "    return out;",
                        with: "    float4 leaked = out.mwxFragColor;\n    return out;"
                    )
                )),
                helperConflictRejected: exactColorTransferRejected(build(
                    fragmentMSL.replacingOccurrences(
                        of: "using namespace metal;",
                        with: "using namespace metal;\nfloat4 mwxGenericPremultiply(float4 value);"
                    )
                ))
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--coordinator" {
            let coordinator =
                SceneResolvedMaterialGenericShaderCompilationCoordinator()
            func key(_ requestKey: String) -> SceneResolvedMaterialGenericShaderCompilationCoordinator.Key {
                .init(requestKey: requestKey, outputSemantics: .color,
                    premultipliedColorInputSlots: [], colorBoundary: nil,
                    colorTransfer: .opaque, fragmentOutputChannelUse: .unproven)
            }
            var operationCount = 0
            let failed: () -> SceneResolvedMaterialGenericShaderCompilationCoordinator.ProductResult = {
                operationCount += 1
                return .failure(.compiler(.workspace))
            }
            let first = coordinator.perform(key: key("failed-key"), operation: failed)
            let repeated = coordinator.perform(key: key("failed-key"), operation: failed)
            let independent = coordinator.perform(key: key("independent-key")) {
                operationCount += 1
                return .success(SceneAuthoredShaderProgram(
                    metalSource: "fixture", vertexFunctionName: "vertex", fragmentFunctionName: "fragment",
                    uniformLayout: .init(fields: [], byteSize: 0), textureBindings: [],
                    staticLoopWork: 0, colorTransfer: .opaque))
            }
            let output = CoordinatorOutput(
                operationCount: operationCount,
                firstSource: first.source.rawValue,
                repeatedSource: repeated.source.rawValue,
                independentSource: independent.source.rawValue,
                firstFailed: failedResult(first.result),
                repeatedFailed: failedResult(repeated.result),
                independentSucceeded: succeededResult(independent.result)
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        if CommandLine.arguments[1] == "--resolution-cache" {
            func input(fragmentSource: String) ->
                SceneResolvedMaterialGenericShaderResolutionCache.Input
            {
                .init(
                    vertexSource: "vertex",
                    fragmentSource: fragmentSource,
                    alphaAttenuationSourceSlot: nil,
                    colorBlendSourceSlot: nil,
                    hasExternalProviderTexture: false,
                    producesScalarRedOutput: false,
                    producesRedGreenUnormOutput: false,
                    hasOnlyScalarDataInputs: false,
                    isSourceIndependentPremultipliedOutput: false,
                    graphTextureSlots: [],
                    graphInputTextureSlots: [],
                    graphDataTextureSlots: [],
                    activeTextureSlots: [],
                    activeOpacityMaskSlots: [],
                    typedStaticDataAuxiliarySlots: [],
                    preservedChannelsExternalProviderTextureSlots: [],
                    premultipliedColorAuxiliarySlots: [],
                    sceneBackgroundColorSlots: [],
                    spatialWeightedColorBlendSourceSlot: nil,
                    spatialWeightedColorBlendActiveSlots: [],
                    spatialWeightedColorBlendTypedAuxiliarySlots: [],
                    spatialWeightedColorBlendExternalColorSlot: nil,
                    r8TextureSlots: [],
                    hasDefaultedOpacityMaskSampler: false,
                    hasOnlyTypedOpacityMaskAuxiliary: false,
                    hasOnlyGraphInputSampler: false,
                    outputIsRGBA8Unorm: false,
                    sourceColorTransfer: nil,
                    outputSemantics: .color,
                    runtimeLoopBounds: .none
                )
            }

            let cache = SceneResolvedMaterialGenericShaderResolutionCache()
            let program = SceneAuthoredShaderProgram(
                metalSource: "",
                vertexFunctionName: "vertex",
                fragmentFunctionName: "fragment",
                uniformLayout: .init(fields: [], byteSize: 0),
                textureBindings: [],
                staticLoopWork: 0,
                colorTransfer: .opaque
            )
            let decision = SceneGenericShaderRouteDecision(
                profile: "fixture",
                state: "generic-only",
                fallbackOwner: "none"
            )
            var acceptedOperationCount = 0
            let acceptedOperation = {
                acceptedOperationCount += 1
                return SceneResolvedMaterialGenericShaderArtifactCache.Resolution
                    .accepted(
                        program: program,
                        premultipliedColorInputSlots: [],
                        requestKey: "accepted",
                        routeDecision: decision
                    )
            }
            let firstAccepted = cache.perform(
                key: input(fragmentSource: "accepted"),
                operation: acceptedOperation
            )
            let repeatedAccepted = cache.perform(
                key: input(fragmentSource: "accepted"),
                operation: acceptedOperation
            )

            var rejectedOperationCount = 0
            let rejectedOperation = {
                rejectedOperationCount += 1
                return SceneResolvedMaterialGenericShaderArtifactCache.Resolution
                    .unavailable(
                        code: "fixture",
                        requestKey: "rejected",
                        permitsBoundedFrontend: false,
                        routeDecision: decision
                    )
            }
            let firstRejected = cache.perform(
                key: input(fragmentSource: "rejected"),
                operation: rejectedOperation
            )
            let repeatedRejected = cache.perform(
                key: input(fragmentSource: "rejected"),
                operation: rejectedOperation
            )
            let output = ResolutionCacheOutput(
                acceptedOperationCount: acceptedOperationCount,
                firstAcceptedCacheHit: firstAccepted.cacheHit,
                repeatedAcceptedCacheHit: repeatedAccepted.cacheHit,
                rejectedOperationCount: rejectedOperationCount,
                firstRejectedCacheHit: firstRejected.cacheHit,
                repeatedRejectedCacheHit: repeatedRejected.cacheHit
            )
            FileHandle.standardOutput.write(try JSONEncoder().encode(output))
            return
        }
        let vertex = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        let fragment = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
        let result: Output
        switch SceneResolvedMaterialGenericShaderArtifactCache.resolve(
            vertexSource: vertex,
            fragmentSource: fragment,
            alphaAttenuationSourceSlot: ProcessInfo.processInfo.environment[
                "MWX_TEST_ALPHA_ATTENUATION_SOURCE_SLOT"
            ].flatMap(Int.init),
            colorBlendSourceSlot: ProcessInfo.processInfo.environment[
                "MWX_TEST_COLOR_BLEND_SOURCE_SLOT"
            ].flatMap(Int.init),
            hasExternalProviderTexture:
                ProcessInfo.processInfo.environment["MWX_TEST_EXTERNAL_PROVIDER"] == "1",
            producesScalarRedOutput:
                ProcessInfo.processInfo.environment["MWX_TEST_SCALAR_OUTPUT"] == "1",
            producesRedGreenUnormOutput:
                ProcessInfo.processInfo.environment[
                    "MWX_TEST_RED_GREEN_UNORM_OUTPUT"
                ] == "1",
            hasOnlyScalarDataInputs:
                ProcessInfo.processInfo.environment[
                    "MWX_TEST_ONLY_SCALAR_DATA_INPUTS"
                ] == "1",
            isSourceIndependentPremultipliedOutput:
                ProcessInfo.processInfo.environment[
                    "MWX_TEST_SOURCE_INDEPENDENT_PREMULTIPLIED_OUTPUT"
                ] == "1",
            graphTextureSlots: Set(
                (ProcessInfo.processInfo.environment["MWX_TEST_GRAPH_SLOTS"] ?? "")
                    .split(separator: ",").compactMap { Int($0) }
            ),
            graphInputTextureSlots: Set(
                (ProcessInfo.processInfo.environment["MWX_TEST_GRAPH_INPUT_SLOTS"] ?? "")
                    .split(separator: ",").compactMap { Int($0) }
            ),
            activeTextureSlots: Set(
                (ProcessInfo.processInfo.environment["MWX_TEST_ACTIVE_SLOTS"] ?? "")
                    .split(separator: ",").compactMap { Int($0) }
            ),
            activeOpacityMaskSlots: Set(
                (ProcessInfo.processInfo.environment[
                    "MWX_TEST_ACTIVE_OPACITY_MASK_SLOTS"
                ] ?? "").split(separator: ",").compactMap { Int($0) }
            ),
            typedStaticDataAuxiliarySlots: Set(
                (ProcessInfo.processInfo.environment[
                    "MWX_TEST_TYPED_STATIC_DATA_AUXILIARY_SLOTS"
                ] ?? "").split(separator: ",").compactMap { Int($0) }
            ),
            premultipliedColorAuxiliarySlots: Set(
                (ProcessInfo.processInfo.environment[
                    "MWX_TEST_PREMULTIPLIED_COLOR_AUXILIARY_SLOTS"
                ] ?? "").split(separator: ",").compactMap { Int($0) }
            ),
            spatialWeightedColorBlendSourceSlot:
                ProcessInfo.processInfo.environment[
                    "MWX_TEST_SPATIAL_WEIGHTED_SOURCE_SLOT"
                ].flatMap(Int.init),
            spatialWeightedColorBlendActiveSlots: Set(
                (ProcessInfo.processInfo.environment[
                    "MWX_TEST_SPATIAL_WEIGHTED_ACTIVE_SLOTS"
                ] ?? "").split(separator: ",").compactMap { Int($0) }
            ),
            spatialWeightedColorBlendTypedAuxiliarySlots: Set(
                (ProcessInfo.processInfo.environment[
                    "MWX_TEST_SPATIAL_WEIGHTED_TYPED_AUXILIARY_SLOTS"
                ] ?? "").split(separator: ",").compactMap { Int($0) }
            ),
            spatialWeightedColorBlendExternalColorSlot:
                ProcessInfo.processInfo.environment[
                    "MWX_TEST_SPATIAL_WEIGHTED_EXTERNAL_COLOR_SLOT"
                ].flatMap(Int.init),
            r8TextureSlots: Set(
                (ProcessInfo.processInfo.environment["MWX_TEST_R8_SLOTS"] ?? "")
                    .split(separator: ",").compactMap { Int($0) }
            ),
            hasDefaultedOpacityMaskSampler:
                ProcessInfo.processInfo.environment[
                    "MWX_TEST_DEFAULTED_OPACITY_MASK"
                ] == "1",
            hasOnlyTypedOpacityMaskAuxiliary:
                ProcessInfo.processInfo.environment[
                    "MWX_TEST_TYPED_OPACITY_MASK"
                ] == "1",
            hasOnlyGraphInputSampler:
                ProcessInfo.processInfo.environment[
                    "MWX_TEST_ONLY_GRAPH_INPUT_SAMPLER"
                ] == "1",
            outputSemantics:
                ProcessInfo.processInfo.environment[
                    "MWX_TEST_RED_GREEN_UNORM_OUTPUT"
                ] == "1" ? .redGreenUnorm : (
                    ProcessInfo.processInfo.environment[
                        "MWX_TEST_PRESERVED_RGBA_OUTPUT"
                    ] == "1" ? .preservedRGBAUnorm : .color
                )
        ) {
        case let .accepted(program, _, requestKey, decision):
            result = .init(
                status: "accepted", code: nil, requestKey: requestKey,
                permitsBoundedFrontend: nil,
                backend: program.backend.rawValue,
                uniformBufferIndex: program.uniformBufferIndex,
                uniformNames: program.uniformLayout.fields.map(\.name),
                textureSlots: program.textureBindings.map(\.slot),
                colorTransfer: colorTransferName(program.colorTransfer),
                fragmentOutputChannelUse: program.fragmentOutputChannelUse.rawValue,
                routeProfile: decision.profile,
                routeState: decision.state,
                fallbackOwner: decision.fallbackOwner
            )
        case let .unavailable(code, requestKey, permitsBoundedFrontend, decision):
            result = .unavailable(
                status: "unavailable",
                code: code,
                requestKey: requestKey,
                permitsBoundedFrontend: permitsBoundedFrontend,
                decision: decision
            )
        }
        let data = try JSONEncoder().encode(result)
        FileHandle.standardOutput.write(data)
    }
}

private func failedResult<T, E>(_ result: Result<T, E>) -> Bool {
    if case .failure = result { return true }
    return false
}

private func succeededResult<T, E>(_ result: Result<T, E>) -> Bool {
    if case .success = result { return true }
    return false
}

/// The exact proven color lowering did not claim the shape: the build either
/// failed on color transfer, the product default straight-color boundary took
/// over instead of an exact profile, or the shape sampled a slot outside the
/// declared reflection and the builder rejected the declared texture as unused.
private func exactColorTransferRejected(
    _ result: Result<
        SceneGenericShaderProgramArtifact,
        SceneGenericShaderArtifactBuilder.Failure
    >
) -> Bool {
    switch result {
    case .failure(.colorTransfer), .failure(.textureUnused):
        return true
    case let .success(artifact):
        return artifact.program.colorTransfer.kind
            == "default-straight-color-boundary"
    default:
        return false
    }
}

private func failedUniformMember(
    _ result: Result<
        SceneGenericShaderProgramArtifact,
        SceneGenericShaderArtifactBuilder.Failure
    >
) -> Bool {
    if case .failure(.uniformMember) = result { return true }
    return false
}
'''

VERTEX = """
uniform mat4 g_ModelViewProjectionMatrix;
attribute vec3 a_Position;
attribute vec2 a_TexCoord;
varying vec2 v_TexCoord;
void main() {
    gl_Position = mul(vec4(a_Position, 1.0), g_ModelViewProjectionMatrix);
    v_TexCoord = a_TexCoord;
}
"""

FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
void main() {
    gl_FragColor = texSample2D(g_Texture0, v_TexCoord);
}
"""

UNPROVEN_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
void WriteOutput() {
    gl_FragColor = texSample2D(g_Texture0, v_TexCoord);
}
void main() {
    WriteOutput();
}
"""

PRESERVED_RGBA_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
void main() {
    vec4 state = texSample2D(g_Texture0, v_TexCoord);
    state.rg += state.ba * 0.25;
    gl_FragColor = state;
}
"""

PRESERVED_RGBA_MULTI_SAMPLE_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
vec4 sampleField(vec2 uv, vec2 delta) {
    vec4 center = texSample2D(g_Texture0, uv);
    vec4 east = texSample2D(g_Texture0, uv + delta);
    vec4 west = texSample2D(g_Texture0, uv - delta);
    return max(center, max(east, west));
}
void main() {
    vec4 field = sampleField(v_TexCoord, vec2(0.01, 0.0));
    field *= 0.97;
    gl_FragColor = field;
}
"""

PRESERVED_RGBA_MASKED_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
varying vec2 v_TexCoord;
void main() {
    vec4 channels = texSample2D(g_Texture0, v_TexCoord);
    float mask = texSample2D(g_Texture1, v_TexCoord).r;
    channels *= mask;
    gl_FragColor = channels;
}
"""

PRESERVED_RGBA_CONDITIONAL_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
void main() {
    if (v_TexCoord.x > 0.5) {
        gl_FragColor = texSample2D(g_Texture0, v_TexCoord);
    }
}
"""

RED_GREEN_SCALAR_SPLAT_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
void main() {
    float signal = texSample2D(g_Texture0, v_TexCoord).r;
    gl_FragColor = CAST4(signal);
}
"""

RED_GREEN_VECTOR_OUTPUT_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
void main() {
    float signal = texSample2D(g_Texture0, v_TexCoord).r;
    gl_FragColor = vec4(-signal, signal, 0.0, 0.0);
}
"""

RED_GREEN_CONSTANT_SPLAT_FRAGMENT = """
varying vec2 v_TexCoord;
void main() {
    gl_FragColor = CAST4(0.375);
}
"""

INDEPENDENT_SIGNAL_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
uniform vec2 m_Position;
uniform float m_Size;
varying vec2 v_TexCoord;
vec4 injectSignal(vec4 current, float amount) {
    return min(current + vec4(amount), vec4(1.0));
}
vec4 shapeSignal(vec4 current, vec2 position, float size) {
    float amount = smoothstep(size, 0.0, length(position - v_TexCoord));
    return injectSignal(current, amount);
}
void main() {
    vec2 drift = texSample2D(g_Texture0, v_TexCoord).xy;
    vec4 signal = texSample2D(g_Texture1, v_TexCoord);
    signal *= step(0.0, drift.x);
    gl_FragColor = signal / (1.0 + length(drift));
    gl_FragColor = shapeSignal(gl_FragColor, m_Position, m_Size);
}
"""

GENERIC_ONLY_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
void main() {
    int counter = 0;
    while (counter < 1) {
        counter += 1;
    }
    gl_FragColor = texSample2D(g_Texture0, v_TexCoord);
}
"""

OPAQUE_FRAGMENT = """
varying vec2 v_TexCoord;
void main() {
    vec3 total = vec3(v_TexCoord, 0.2);
    gl_FragColor = vec4(total, 1.0);
}
"""

STRAIGHT_ALPHA_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
void main() {
    vec4 color = texSample2D(g_Texture0, v_TexCoord);
    float mask = 0.5;
    gl_FragColor = vec4(color.rgb, color.a * mask);
}
"""

SINGLE_SAMPLER_ALPHA_MUTATION_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform float g_EdgeAlpha;
varying vec2 v_TexCoord;
void main() {
    vec4 renamedCarrier = texSample2D(g_Texture0, v_TexCoord);
    renamedCarrier.a *= g_EdgeAlpha;
    gl_FragColor = renamedCarrier;
}
"""

SAME_SLOT_CHANNEL_RECONSTRUCTION_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
void main() {
    vec4 retained = texSample2D(g_Texture0, v_TexCoord);
    vec4 shiftedRed = texSample2D(g_Texture0, v_TexCoord + vec2(0.01, 0.0));
    vec4 shiftedBlue = texSample2D(g_Texture0, v_TexCoord - vec2(0.01, 0.0));
    vec4 renamedCarrier = retained;
    renamedCarrier.r = shiftedRed.r;
    renamedCarrier.b = shiftedBlue.b;
    gl_FragColor = renamedCarrier;
}
"""

SAME_SLOT_CHANNEL_RECONSTRUCTION_WRONG_SLOT_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
varying vec2 v_TexCoord;
void main() {
    vec4 retained = texSample2D(g_Texture0, v_TexCoord);
    vec4 shiftedRed = texSample2D(g_Texture1, v_TexCoord + vec2(0.01, 0.0));
    vec4 renamedCarrier = retained;
    renamedCarrier.r = shiftedRed.r;
    gl_FragColor = renamedCarrier;
}
"""

SAME_SLOT_CHANNEL_RECONSTRUCTION_ALPHA_WRITE_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
void main() {
    vec4 retained = texSample2D(g_Texture0, v_TexCoord);
    vec4 shiftedRed = texSample2D(g_Texture0, v_TexCoord + vec2(0.01, 0.0));
    vec4 renamedCarrier = retained;
    renamedCarrier.r = shiftedRed.r;
    renamedCarrier.a *= 0.5;
    gl_FragColor = renamedCarrier;
}
"""

SAME_SLOT_CHANNEL_RECONSTRUCTION_EXTRA_SAMPLE_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
void main() {
    vec4 retained = texSample2D(g_Texture0, v_TexCoord);
    vec4 shiftedRed = texSample2D(g_Texture0, v_TexCoord + vec2(0.01, 0.0));
    vec4 hiddenSample = texSample2D(g_Texture0, v_TexCoord * 0.5);
    vec4 renamedCarrier = retained;
    renamedCarrier.r = shiftedRed.r;
    gl_FragColor = renamedCarrier;
}
"""

SAME_SLOT_CHANNEL_RECONSTRUCTION_CONTROL_FLOW_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform float g_Choice;
varying vec2 v_TexCoord;
void main() {
    vec4 retained = texSample2D(g_Texture0, v_TexCoord);
    vec4 shiftedRed = texSample2D(g_Texture0, v_TexCoord + vec2(0.01, 0.0));
    vec4 renamedCarrier = retained;
    if (g_Choice > 0.5) {
        renamedCarrier.r = shiftedRed.r;
    }
    gl_FragColor = renamedCarrier;
}
"""

SINGLE_SAMPLER_ALPHA_MUTATION_CONTROL_FLOW_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform float g_EdgeAlpha;
varying vec2 v_TexCoord;
void main() {
    vec4 renamedCarrier = texSample2D(g_Texture0, v_TexCoord);
    if (g_EdgeAlpha > 0.5) {
        renamedCarrier.a *= g_EdgeAlpha;
    }
    gl_FragColor = renamedCarrier;
}
"""

AUDIO_STAGE_UNIFORM_MUTABLE_STRAIGHT_ALPHA_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform float g_AudioSpectrum64Left[64];
uniform float g_AudioSpectrum64Right[64];
varying vec2 v_TexCoord;
void main() {
    v_TexCoord.y = 1.0 - v_TexCoord.y;
    vec4 color = texSample2D(g_Texture0, v_TexCoord);
    int bin = int(clamp(v_TexCoord.x * 63.0, 0.0, 63.0));
    float mask = clamp(
        g_AudioSpectrum64Left[bin] + g_AudioSpectrum64Right[bin],
        0.0,
        1.0
    );
    gl_FragColor = vec4(color.rgb, color.a * mask);
}
"""

ALPHA_ATTENUATION_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform float g_UserAlpha;
varying vec2 v_TexCoord;
void main() {
    vec4 carrier = texSample2D(g_Texture0, v_TexCoord);
    carrier.a *= 0.5 * g_UserAlpha;
    gl_FragColor = carrier;
}
"""

INTERPOLATED_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
uniform float g_Blend;
varying vec2 v_TexCoord;
void main() {
    vec4 recent = texSample2D(g_Texture0, v_TexCoord);
    vec4 retained = texSample2D(g_Texture1, v_TexCoord);
    gl_FragColor = mix(retained, recent, g_Blend);
}
"""

NORMALIZED_SAMPLE_SUM_FRAGMENT = """
uniform sampler2D g_Texture0;
varying vec2 v_TexCoord;
vec4 unseenFilter(vec2 uv, vec2 delta) {
    return texSample2D(g_Texture0, uv - delta) * 0.25
        + texSample2D(g_Texture0, uv) * 0.5
        + texSample2D(g_Texture0, uv + delta) * 0.25;
}
void main() {
    gl_FragColor = unseenFilter(v_TexCoord, vec2(0.01));
}
"""

STRAIGHT_PRESERVING_R8_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
varying vec2 v_TexCoord;
void main() {
    vec4 albedo = texSample2D(g_Texture0, v_TexCoord);
    float signal = texSample2D(g_Texture1, v_TexCoord).r;
    albedo.rgb *= signal;
    gl_FragColor = albedo;
}
"""

CHANNEL_RECONSTRUCTION_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform float g_Opacity;
uniform vec3 g_Tint;
varying vec2 v_TexCoord;
vec3 ApplyBlending(
    const int mode,
    in vec3 base,
    in vec3 blend,
    in float opacity
) {
    return mix(base, blend, opacity);
}
void main() {
    vec4 color = texSample2D(g_Texture0, v_TexCoord);
    color.rgb = ApplyBlending(0, color.rgb, g_Tint, g_Opacity);
    gl_FragColor = color;
}
"""

CONDITIONAL_GENERATED_RGB_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
uniform sampler2D g_Texture2;
uniform float g_ScalarWeight;
uniform vec3 g_Tint;
varying vec2 v_TexCoord;
vec3 ApplyBlending(
    const int mode,
    in vec3 base,
    in vec3 blend,
    in float opacity
) {
    return mix(base, blend, opacity);
}
void main() {
    vec4 base = texSample2D(g_Texture2, v_TexCoord);
    vec3 color = base.rgb;
    float mask = texSample2D(g_Texture1, v_TexCoord).r;
    if (g_ScalarWeight > 0.001 && mask > 0.001) {
        color = texSample2D(g_Texture0, v_TexCoord).rgb;
        color += texSample2D(g_Texture0, v_TexCoord * 0.5).rgb;
        color *= 0.4 * g_Tint;
        color.rgb = ApplyBlending(0, base.rgb, color, mask);
    }
    gl_FragColor = vec4(color, base.a);
}
"""

STAGE_UNIFORM_STRAIGHT_PRESERVING_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
uniform float g_Time;
uniform float u_Speed;
varying vec2 v_TexCoord;
void main() {
    vec4 color = texSample2D(g_Texture0, v_TexCoord);
    float mask = texSample2D(g_Texture1, v_TexCoord).r;
    vec3 transformed = color.rgb;
    transformed.x = frac(transformed.x + g_Time * u_Speed);
    color.rgb = mix(color, transformed, mask);
    gl_FragColor = color;
}
"""

STAGE_UNIFORM_NO_AUX_STRAIGHT_PRESERVING_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform float g_Time;
varying vec2 v_TexCoord;
void main() {
    vec4 color = texSample2D(g_Texture0, v_TexCoord);
    color.rgb = color.rgb + vec3(g_Time * 0.0);
    gl_FragColor = color;
}
"""

STATIC_AUXILIARY_STAGE_UNIFORM_STRAIGHT_PRESERVING_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
uniform float g_Time;
uniform float g_Amount;
varying vec2 v_TexCoord;
vec3 ApplyBlending(
    const int mode,
    in vec3 base,
    in vec3 blend,
    in float opacity
) {
    return mix(base, blend, opacity);
}
void main() {
    vec4 carrier = texSample2D(g_Texture0, v_TexCoord);
    float signal0 = texSample2DLod(
        g_Texture1,
        v_TexCoord + vec2(g_Time * 0.001, 0.0),
        0.0
    ).r;
    float signal1 = texSample2DLod(
        g_Texture1,
        v_TexCoord.yx - vec2(0.0, g_Time * 0.001),
        0.0
    ).r;
    float weight = smoothstep(0.1, 0.8, signal0 * signal1) * g_Amount;
    vec3 generated = mix(vec3(0.2), vec3(0.9), weight) * signal0 * signal1;
    carrier.rgb = ApplyBlending(0, carrier.rgb, generated, weight);
    gl_FragColor = carrier;
}
"""

FILM_GRAIN_STOCK_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1; // {"default":"util/noise"}
uniform sampler2D g_Texture2; // {"mode":"opacitymask","combo":"MASK"}
uniform float g_Time;
uniform float g_NoiseAlpha;
uniform float g_NoisePower;
varying vec2 v_TexCoord;
varying vec4 v_TexCoordNoise;
vec3 ApplyBlending(
    const int mode,
    in vec3 base,
    in vec3 blend,
    in float opacity
) {
    return mix(base, blend, opacity);
}
void main() {
    vec4 albedo = texSample2D(g_Texture0, v_TexCoord);
    vec3 noise = texSample2D(g_Texture1, v_TexCoordNoise.xy).rgb;
    vec3 noise2 = texSample2D(g_Texture1, v_TexCoordNoise.zw).gbr;
    noise = saturate(noise * noise2);
    noise = pow(noise, CAST3(g_NoisePower));
    float blend = g_NoiseAlpha;
    albedo.rgb = ApplyBlending(14, albedo.rgb, noise, blend);
    gl_FragColor = albedo;
}
"""

AUXILIARY_RGB_GREYSCALE_PROCESSED_FRAGMENT = (
    FILM_GRAIN_STOCK_FRAGMENT.replace(
        "    noise = saturate(noise * noise2);",
        "    noise = CAST3(greyscale(noise));\n"
        "    noise2 = CAST3(greyscale(noise2));\n"
        "    noise = saturate(noise * noise2);",
    )
)

AUXILIARY_RGB_MIX_RENAMED_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture3; // {"default":"util/noise"}
uniform float g_Weight;
varying vec2 v_UV;
void main() {
    vec4 carrier = texSample2D(g_Texture0, v_UV);
    vec3 detail = texSample2D(g_Texture3, v_UV).rgb;
    carrier.rgb = mix(carrier.rgb, detail, g_Weight);
    gl_FragColor = carrier;
}
"""

STAGE_UNIFORM_PASSTHROUGH_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform float g_Speed;
varying vec2 v_TexCoord;
void main() {
    vec2 offset = vec2(g_Speed * 0.0);
    gl_FragColor = texSample2D(g_Texture0, v_TexCoord + offset);
}
"""

GRAPH_INPUT_COLOR_BLEND_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform float g_Opacity;
uniform vec3 g_Color;
varying vec2 v_TexCoord;
vec3 ApplyBlending(
    const int mode,
    in vec3 base,
    in vec3 blend,
    in float opacity
) {
    return mix(base, blend, opacity);
}
void main() {
    vec4 color = texSample2D(g_Texture0, v_TexCoord);
    float weight = g_Opacity;
    color.rgb = ApplyBlending(30, color.rgb, g_Color, weight);
    gl_FragColor = color;
}
"""

OVERLAY_ALPHA_BLEND_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
uniform float g_Opacity;
uniform float g_AlphaMultiply;
varying vec2 v_TexCoord;
vec3 ApplyBlending(
    const int mode,
    in vec3 base,
    in vec3 blend,
    in float opacity
) {
    return mix(base, blend, opacity);
}
void main() {
    vec4 carrier = texSample2D(g_Texture0, v_TexCoord);
    vec4 overlay = texSample2D(g_Texture1, v_TexCoord);
    float weight = g_Opacity * overlay.a;
    carrier.rgb = ApplyBlending(0, carrier.rgb, overlay.rgb, weight);
    carrier.a = overlay.a * g_AlphaMultiply;
    gl_FragColor = carrier;
}
"""

SPATIAL_WEIGHTED_COLOR_BLEND_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
uniform sampler2D g_Texture2;
uniform float g_Opacity;
varying vec2 v_TexCoord;
vec3 ApplyBlending(
    const int mode,
    in vec3 base,
    in vec3 blend,
    in float opacity
) {
    return mix(base, blend, opacity);
}
void main() {
    vec4 carrier = texSample2D(g_Texture0, v_TexCoord);
    vec4 replacement = texSample2D(g_Texture1, v_TexCoord);
    float weight = replacement.a * g_Opacity;
    vec2 point = v_TexCoord;
    vec2 falloff = texSample2D(g_Texture2, point).ra;
    weight *= falloff.x * falloff.y;
    carrier.rgb = ApplyBlending(
        0, carrier.rgb, replacement.rgb, weight
    );
    gl_FragColor = carrier;
}
"""

STRAIGHT_RGB_SCALAR_ALPHA_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
uniform float g_Time;
uniform float g_NoiseAmount;
varying vec2 v_TexCoord;
void main() {
    vec4 sampled = texSample2D(g_Texture0, v_TexCoord);
    vec4 color = sampled;
    float pulse = 0.0;
    float noise = texSample2D(
        g_Texture1, vec2(g_Time * 0.08, g_Time * 0.03)
    ).r * g_NoiseAmount;
    pulse = smoothstep(0.0, 1.0, sin(g_Time) * 0.5 + 0.5);
    pulse += noise;
    pulse = pow(pulse, 1.0);
    color.a *= pulse;
    gl_FragColor = vec4(max(vec3(0.0), color.rgb), color.a);
}
"""

STRAIGHT_RGB_SCALAR_ALPHA_NO_AUX_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform float g_Pulse;
varying vec2 v_TexCoord;
void main() {
    vec4 sampled = texSample2D(g_Texture0, v_TexCoord);
    vec4 color = sampled;
    float pulse = 0.0;
    pulse = g_Pulse;
    color.a *= pulse;
    gl_FragColor = vec4(max(vec3(0.0), color.rgb), color.a);
}
"""

STRAIGHT_RGB_SCALAR_ALPHA_MASKED_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform sampler2D g_Texture1;
uniform sampler2D g_Texture2;
uniform float g_Time;
uniform float g_NoiseAmount;
varying vec4 v_TexCoord;
void main() {
    vec4 sampled = texSample2D(g_Texture0, v_TexCoord.xy);
    vec4 color = sampled;
    float pulse = 0.0;
    float noise = texSample2D(
        g_Texture1, vec2(g_Time * 0.08, g_Time * 0.03)
    ).r * g_NoiseAmount;
    pulse = smoothstep(0.0, 1.0, sin(g_Time) * 0.5 + 0.5);
    pulse += noise;
    pulse = pow(pulse, 1.0);
    color.a *= pulse;
    float mask = texSample2D(g_Texture2, v_TexCoord.zw).r;
    color = mix(sampled, color, mask);
    gl_FragColor = vec4(max(vec3(0.0), color.rgb), color.a);
}
"""

PREMULTIPLIED_FRAGMENT = """
uniform float g_Weight;
vec3 ApplyBlending(
    const int mode,
    in vec3 base,
    in vec3 blend,
    in float opacity
) {
    return base + blend * opacity;
}
void main() {
    float weight = g_Weight;
    vec3 tint = vec3(0.8);
    vec4 color = CAST4(0.0);
    color.rgb = ApplyBlending(31, color.rgb, tint, weight);
    color.a = max(color.a, weight);
    gl_FragColor = color;
}
"""

CONDITIONAL_STRAIGHT_UNION_FRAGMENT = """
uniform sampler2D g_Texture0;
uniform float g_Border;
uniform float g_ScalarWeight;
uniform vec3 g_Shadow;
varying vec2 v_TexCoord;
vec3 ApplyBlending(
    const int mode,
    in vec3 base,
    in vec3 blend,
    in float opacity
) {
    return mix(base, blend, opacity);
}
void main() {
    vec4 base = texSample2D(g_Texture0, v_TexCoord);
    vec4 reflected = texSample2D(
        g_Texture0,
        v_TexCoord + vec2(0.25, 0.0)
    );
    if (base.a > g_Border) {
        gl_FragColor = base;
    } else if (reflected.a > 0.0) {
        gl_FragColor.rgb = ApplyBlending(
            0,
            base.rgb,
            g_Shadow,
            g_ScalarWeight
        );
        gl_FragColor.a = min(
            1.0,
            base.a + reflected.a * g_ScalarWeight
        );
    } else {
        gl_FragColor = base;
    }
}
"""


class SceneGenericShaderProgramArtifactTests(unittest.TestCase):
    maxDiff = None
    @classmethod
    def setUpClass(cls):
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            raise unittest.SkipTest("swiftc is unavailable")
        cls.build_directory = tempfile.TemporaryDirectory()
        build_root = Path(cls.build_directory.name)
        harness = build_root / "GenericShaderArtifactHarness.swift"
        harness.write_text(HARNESS, encoding="utf-8")
        cls.binary = build_root / "generic-shader-artifact-harness"
        (build_root / "SceneShaderCacheIdentity.json").write_text(json.dumps({
            "schemaVersion": 1, "semantics": "a" * 64, "toolchain": "b" * 64,
        }))
        environment = os.environ.copy()
        environment["CLANG_MODULE_CACHE_PATH"] = str(build_root / "clang-module-cache")
        environment["SWIFT_MODULECACHE_PATH"] = str(build_root / "swift-module-cache")
        completed = subprocess.run(
            [
                swiftc,
                "-parse-as-library", "-D", "DEBUG",
                *(str(path) for path in SWIFT_SOURCES),
                str(harness),
                "-framework", "Security",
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

    @classmethod
    def tearDownClass(cls):
        cls.build_directory.cleanup()

    def run_harness(
        self,
        root: Path,
        *,
        route: str | None,
        profile_routes: str | None = None,
        fragment: str = FRAGMENT,
        has_external_provider: bool = False,
        produces_scalar_output: bool = False,
        produces_red_green_unorm_output: bool = False,
        has_only_scalar_data_inputs: bool = False,
        source_independent_premultiplied_output: bool = False,
        graph_slots: tuple[int, ...] = (),
        graph_input_slots: tuple[int, ...] = (),
        active_slots: tuple[int, ...] = (),
        active_opacity_mask_slots: tuple[int, ...] = (),
        typed_static_data_auxiliary_slots: tuple[int, ...] = (),
        premultiplied_color_auxiliary_slots: tuple[int, ...] = (),
        spatial_weighted_source_slot: int | None = None,
        spatial_weighted_active_slots: tuple[int, ...] = (),
        spatial_weighted_typed_auxiliary_slots: tuple[int, ...] = (),
        spatial_weighted_external_color_slot: int | None = None,
        r8_slots: tuple[int, ...] = (),
        has_defaulted_opacity_mask: bool = False,
        has_typed_opacity_mask: bool = False,
        has_only_graph_input_sampler: bool = False,
        alpha_attenuation_source_slot: int | None = None,
        color_blend_source_slot: int | None = None,
        preserved_rgba_output: bool = False,
    ):
        vertex_path = root / "fixture.vert"
        fragment_path = root / "fixture.frag"
        vertex_path.write_text(textwrap.dedent(VERTEX), encoding="utf-8")
        fragment_path.write_text(textwrap.dedent(fragment), encoding="utf-8")
        requests = root / "requests"
        cache = root / "cache"
        requests.mkdir(exist_ok=True)
        cache.mkdir(exist_ok=True)
        environment = os.environ.copy()
        environment.update({
            "MWX_SCENE_GENERIC_SHADER_REQUESTS": str(requests),
            "MWX_SCENE_GENERIC_SHADER_CACHE": str(cache),
        })
        if route is None:
            environment.pop("MWX_SCENE_GENERIC_SHADER_ROUTE", None)
        else:
            environment["MWX_SCENE_GENERIC_SHADER_ROUTE"] = route
        if profile_routes is None:
            environment.pop("MWX_SCENE_GENERIC_SHADER_PROFILE_ROUTES", None)
        else:
            environment["MWX_SCENE_GENERIC_SHADER_PROFILE_ROUTES"] = profile_routes
        if has_external_provider:
            environment["MWX_TEST_EXTERNAL_PROVIDER"] = "1"
        else:
            environment.pop("MWX_TEST_EXTERNAL_PROVIDER", None)
        if produces_scalar_output:
            environment["MWX_TEST_SCALAR_OUTPUT"] = "1"
        else:
            environment.pop("MWX_TEST_SCALAR_OUTPUT", None)
        if produces_red_green_unorm_output:
            environment["MWX_TEST_RED_GREEN_UNORM_OUTPUT"] = "1"
        else:
            environment.pop("MWX_TEST_RED_GREEN_UNORM_OUTPUT", None)
        if has_only_scalar_data_inputs:
            environment["MWX_TEST_ONLY_SCALAR_DATA_INPUTS"] = "1"
        else:
            environment.pop("MWX_TEST_ONLY_SCALAR_DATA_INPUTS", None)
        if source_independent_premultiplied_output:
            environment[
                "MWX_TEST_SOURCE_INDEPENDENT_PREMULTIPLIED_OUTPUT"
            ] = "1"
        else:
            environment.pop(
                "MWX_TEST_SOURCE_INDEPENDENT_PREMULTIPLIED_OUTPUT", None
            )
        if graph_slots:
            environment["MWX_TEST_GRAPH_SLOTS"] = ",".join(map(str, graph_slots))
        else:
            environment.pop("MWX_TEST_GRAPH_SLOTS", None)
        if graph_input_slots:
            environment["MWX_TEST_GRAPH_INPUT_SLOTS"] = ",".join(
                map(str, graph_input_slots)
            )
        else:
            environment.pop("MWX_TEST_GRAPH_INPUT_SLOTS", None)
        if active_slots:
            environment["MWX_TEST_ACTIVE_SLOTS"] = ",".join(
                map(str, active_slots)
            )
        else:
            environment.pop("MWX_TEST_ACTIVE_SLOTS", None)
        if active_opacity_mask_slots:
            environment["MWX_TEST_ACTIVE_OPACITY_MASK_SLOTS"] = ",".join(
                map(str, active_opacity_mask_slots)
            )
        else:
            environment.pop("MWX_TEST_ACTIVE_OPACITY_MASK_SLOTS", None)
        if typed_static_data_auxiliary_slots:
            environment["MWX_TEST_TYPED_STATIC_DATA_AUXILIARY_SLOTS"] = ",".join(
                map(str, typed_static_data_auxiliary_slots)
            )
        else:
            environment.pop("MWX_TEST_TYPED_STATIC_DATA_AUXILIARY_SLOTS", None)
        if premultiplied_color_auxiliary_slots:
            environment[
                "MWX_TEST_PREMULTIPLIED_COLOR_AUXILIARY_SLOTS"
            ] = ",".join(map(str, premultiplied_color_auxiliary_slots))
        else:
            environment.pop(
                "MWX_TEST_PREMULTIPLIED_COLOR_AUXILIARY_SLOTS", None
            )
        if spatial_weighted_source_slot is not None:
            environment["MWX_TEST_SPATIAL_WEIGHTED_SOURCE_SLOT"] = str(
                spatial_weighted_source_slot
            )
        else:
            environment.pop("MWX_TEST_SPATIAL_WEIGHTED_SOURCE_SLOT", None)
        if spatial_weighted_active_slots:
            environment["MWX_TEST_SPATIAL_WEIGHTED_ACTIVE_SLOTS"] = ",".join(
                map(str, spatial_weighted_active_slots)
            )
        else:
            environment.pop("MWX_TEST_SPATIAL_WEIGHTED_ACTIVE_SLOTS", None)
        if spatial_weighted_typed_auxiliary_slots:
            environment[
                "MWX_TEST_SPATIAL_WEIGHTED_TYPED_AUXILIARY_SLOTS"
            ] = ",".join(map(str, spatial_weighted_typed_auxiliary_slots))
        else:
            environment.pop(
                "MWX_TEST_SPATIAL_WEIGHTED_TYPED_AUXILIARY_SLOTS", None
            )
        if spatial_weighted_external_color_slot is not None:
            environment[
                "MWX_TEST_SPATIAL_WEIGHTED_EXTERNAL_COLOR_SLOT"
            ] = str(spatial_weighted_external_color_slot)
        else:
            environment.pop(
                "MWX_TEST_SPATIAL_WEIGHTED_EXTERNAL_COLOR_SLOT", None
            )
        if r8_slots:
            environment["MWX_TEST_R8_SLOTS"] = ",".join(map(str, r8_slots))
        else:
            environment.pop("MWX_TEST_R8_SLOTS", None)
        if has_defaulted_opacity_mask:
            environment["MWX_TEST_DEFAULTED_OPACITY_MASK"] = "1"
        else:
            environment.pop("MWX_TEST_DEFAULTED_OPACITY_MASK", None)
        if has_typed_opacity_mask:
            environment["MWX_TEST_TYPED_OPACITY_MASK"] = "1"
        else:
            environment.pop("MWX_TEST_TYPED_OPACITY_MASK", None)
        if has_only_graph_input_sampler:
            environment["MWX_TEST_ONLY_GRAPH_INPUT_SAMPLER"] = "1"
        else:
            environment.pop("MWX_TEST_ONLY_GRAPH_INPUT_SAMPLER", None)
        if alpha_attenuation_source_slot is not None:
            environment["MWX_TEST_ALPHA_ATTENUATION_SOURCE_SLOT"] = str(
                alpha_attenuation_source_slot
            )
        else:
            environment.pop("MWX_TEST_ALPHA_ATTENUATION_SOURCE_SLOT", None)
        if color_blend_source_slot is not None:
            environment["MWX_TEST_COLOR_BLEND_SOURCE_SLOT"] = str(
                color_blend_source_slot
            )
        else:
            environment.pop("MWX_TEST_COLOR_BLEND_SOURCE_SLOT", None)
        if preserved_rgba_output:
            environment["MWX_TEST_PRESERVED_RGBA_OUTPUT"] = "1"
        else:
            environment.pop("MWX_TEST_PRESERVED_RGBA_OUTPUT", None)
        completed = subprocess.run(
            [str(self.binary), str(vertex_path), str(fragment_path)],
            cwd=REPOSITORY_ROOT,
            env=environment,
            check=True,
            capture_output=True,
            text=True,
        )
        return json.loads(completed.stdout), requests, cache, completed.stderr

    def artifact(
        self,
        key: str,
        *,
        color_transfer: str = "passthrough",
        output_semantics: str = "color",
        output_channel_use: str = "redDefined",
        auxiliary_channel_use: str | None = None,
        auxiliary_channel_uses: dict[int, str] | None = None,
        premultiplied_color_input_slots: tuple[int, ...] = (),
    ) -> dict:
        if auxiliary_channel_uses is None:
            auxiliary_channel_uses = (
                {} if auxiliary_channel_use is None
                else {1: auxiliary_channel_use}
            )
        slots = [0, *sorted(auxiliary_channel_uses)]
        metal = """
#include <metal_stdlib>
using namespace metal;
struct Uniforms { float2 mwxRenderSize; };
vertex float4 mwxGenericVertex(uint vertexID [[vertex_id]], constant Uniforms& u [[buffer(8)]]) { return float4(0.0); }
fragment float4 mwxGenericFragment(texture2d<float> g_Texture0 [[texture(0)]], constant Uniforms& u [[buffer(8)]]) { return g_Texture0.sample(sampler(), float2(0.5)); }
""".strip() + "\n"
        return {
            "schemaVersion": 10,
            "kind": "scene-generic-shader-program-artifact",
            "backendID": "glslang-spirv-cross-msl-v2",
            "requestKey": key,
            "outputSemantics": output_semantics,
            "program": {
                "metalSource": metal,
                "metalSourceSHA256": hashlib.sha256(metal.encode()).hexdigest(),
                "vertexFunctionName": "mwxGenericVertex",
                "fragmentFunctionName": "mwxGenericFragment",
                "uniformBufferIndex": 8,
                "uniformLayout": {
                    "fields": [{
                        "name": "mwxRenderSize", "authoredName": "mwxRenderSize",
                        "type": "float2", "offset": 0,
                    }],
                    "byteSize": 16,
                },
                "textureBindings": [
                    {"name": f"g_Texture{slot}", "slot": slot, "channelUse": (
                        "unproven" if slot == 0
                        else auxiliary_channel_uses[slot]
                    )} for slot in slots
                ],
                "staticLoopWork": 0,
                "premultipliedColorInputSlots": list(
                    premultiplied_color_input_slots
                ),
                "fragmentOutputChannelUse": output_channel_use,
                "colorTransfer": (
                    {"kind": color_transfer, "slot": 0}
                    if color_transfer in (
                        "passthrough",
                        "straight-alpha",
                        "straight-alpha-preserving",
                    )
                    else (
                        {"kind": color_transfer, "slots": [0, 1]}
                        if color_transfer == "interpolated-color"
                        else {"kind": color_transfer}
                    )
                ),
            },
        }

    def python_artifact(
        self,
        key: str,
        *,
        vertex_source: str = VERTEX,
        fragment_source: str = FRAGMENT,
        premultiplied_color_input_slots: tuple[int, ...] = (),
    ) -> dict:
        reflection = {
            "types": {"_1": {"members": [
                {"name": "mwxRenderSize", "type": "vec2", "offset": 0},
            ]}},
            "ubos": [{
                "type": "_1", "block_size": 16, "set": 0, "binding": 8
            }],
            "textures": [{"name": "g_Texture0", "binding": 0}],
        }
        stages = [
            {"stage": "vertex", "reflection": reflection},
            {"stage": "fragment", "reflection": reflection},
        ]
        vertex_msl = """#include <metal_stdlib>
using namespace metal;
struct MWXUniforms { float2 mwxRenderSize; };
vertex float4 mwxGenericVertex(uint vertexID [[vertex_id]]) {
    return float4(0.0);
}
"""
        fragment_msl = """#include <metal_stdlib>
using namespace metal;
struct MWXUniforms { float2 mwxRenderSize; };
struct Output { float4 mwxFragColor [[color(0)]]; };
fragment Output mwxGenericFragment(texture2d<float> g_Texture0 [[texture(0)]], constant MWXUniforms& uniforms [[buffer(8)]]) {
    Output out;
    float2 uv = float2(0.5);
    out.mwxFragColor = g_Texture0.sample(sampler(), uv);
    return out;
}
"""
        return build_program_artifact(
            request_key=key,
            backend_id="glslang-spirv-cross-msl-v2",
            compiled_stages=stages,
            stage_sources={
                "vertex": vertex_source,
                "fragment": fragment_source,
            },
            msl_sources={"vertex": vertex_msl, "fragment": fragment_msl},
            maximum_artifact_bytes=1_024_000,
            premultiplied_color_input_slots=list(
                premultiplied_color_input_slots
            ),
        )

    @staticmethod
    def request_key(
        seed: str,
        vertex_source: str,
        fragment_source: str,
        expected_color_transfer: tuple[str, int] | None = None,
        premultiplied_color_input_slots: tuple[int, ...] = (),
        default_boundary_color_slots: tuple[int, ...] = (),
        bound_texture_slots: tuple[int, ...] = (),
    ) -> str:
        digest = hashlib.sha256()
        expected_key = "-" if expected_color_transfer is None else (
            f"{expected_color_transfer[0]}:{expected_color_transfer[1]}")
        for value in (
            seed,
            *(("a" * 64, "b" * 64) if seed.endswith("-v34") else ()),
            "wallpaper-engine-glsl-like-v0",
            "color",
            vertex_source,
            fragment_source,
            expected_key,
            ",".join(map(str, sorted(premultiplied_color_input_slots))),
            ",".join(map(str, sorted(default_boundary_color_slots))),
            "-",
            *((",".join(map(str, sorted(bound_texture_slots))),) if seed.endswith(("-v31", "-v32", "-v33", "-v34")) else ()),
            "{}",
        ):
            encoded = value.encode("utf-8")
            digest.update(len(encoded).to_bytes(8, "big"))
            digest.update(encoded)
        return digest.hexdigest()

    def test_previous_compiler_semantics_artifact_is_not_reused(self):
        assert_sampling_semantics_request_and_cache_namespaces(
            self,
            vertex=VERTEX,
            fragment=FRAGMENT,
        )
        # Compare the Python UTF-8/typed-field golden with the live Swift key,
        # not just another Python hash assembled from the same seed.
        from script.tests.scene.test_scene_shader_compiler_request_contract import request
        from scene_shader_compiler_request_contract import request_cache_key
        swift_key = subprocess.check_output(
            [str(self.binary), "--remainder-request-key-golden"], text=True,
        )
        self.assertEqual(swift_key, request_cache_key({**request(), "schemaVersion": 8,
            "compilerIdentity": "a" * 64, "toolchainIdentity": "b" * 64}))
        self.assertEqual(swift_key,
            "513e316d835a55c4fdb5beb35236a696f45b730059506d4dd995e982c5032cbd")
        # The alpha-only input-role migration changed the boundary from v2 to
        # v3, including an empty alphaInputSlots field. Reconstruct that exact
        # historical request independently: the old golden must remain an old
        # namespace, even when every other typed input and producer is equal.
        legacy = hashlib.sha256()
        for field in (
            "mwx-generic-shader-request-v34", "a" * 64, "b" * 64,
            "wallpaper-engine-glsl-like-v0", "color",
            "void main() { /* 顶点 */ }", "void main() { /* fragment */ }",
            "independent-alpha-signal-preserving:1", "2", "0,3",
            "ordinary-color-v2:0,3:premultiplied-alpha:0", "0,3,7", "{}",
        ):
            encoded = field.encode("utf-8")
            legacy.update(len(encoded).to_bytes(8, "big"))
            legacy.update(encoded)
        self.assertEqual(legacy.hexdigest(),
            "e294adf83c654259ed7110a73aa74f70aeda3fd778533070e2d937c27a74818b")
        self.assertNotEqual(swift_key, legacy.hexdigest())

    def test_independent_signal_request_carries_exact_source_proven_contract(self):
        assert_independent_signal_request_contract(
            self,
            vertex=VERTEX,
            fragment=INDEPENDENT_SIGNAL_FRAGMENT,
        )

    def test_swift_normalizer_prunes_only_dead_fragment_varying_mismatch(self):
        completed = subprocess.run(
            [str(self.binary), "--normalizer-varying-link"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "puppetUsesMeshInputs": True,
            "uvGeneratedMeshKeepsLayerPosition": True,
            "deadMismatchAccepted": True,
            "deadFragmentInterfaceRemoved": True,
            "liveMismatchRejected": True,
            "commentedLocalDeclarationDoesNotHideLiveVarying": True,
            "commentOnlyDeclarationDoesNotRevokeShader": True,
            "commentOnlyDeclarationPruned": True,
            "strictPrefixAccepted": True,
            "textureCoordinateBoundedAccepted": True,
            "textureCoordinateBoundedSlot3": True,
            "textureCoordinateGenericAccepted": True,
            "textureCoordinateGenericSlot3": True,
            "declaredHelperPrefixAccepted": True,
            "undefinedHelperRejected": True,
            "suffixReadRejected": True,
            "zeroFillGenericAccepted": True,
            "reversePrefixBoundedAccepted": True,
            "reversePrefixGenericAccepted": True,
            "reversePrefixSuffixRejectedByBoth": True,
        })

    def test_backend_canonicalizer_narrows_declared_vector2_arithmetic_operands(self):
        completed = subprocess.run(
            [str(self.binary), "--canonicalizer-vector2-arithmetic"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "interfaceOperandNarrowed": True,
            "localOperandNarrowed": True,
            "compoundOperandNarrowed": True,
        })

    def test_backend_canonicalizer_namespaces_bounded_builtin_overload(self):
        completed = subprocess.run(
            [str(self.binary), "--canonicalizer-inactive-builtin-overload"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "inactiveDefinitionRenamed": True,
            "unrelatedDeadHelperRetained": True,
            "liveDefinitionAndCallRenamed": True,
            "liveSourceRewritten": True,
            "typedHelperCallRenamed": True,
            "nestedMat3CallRenamed": True,
            "mat4BuiltinCallPreservesSource": True,
            "commentCallDoesNotRetainAuthoredName": True,
            "invalidBodyPreserved": True,
            "nonTargetSignaturePreserved": True,
            "nonExactParameterPreserved": True,
            "replacementCollisionPreserved": True,
            "directivePreserved": True,
            "prototypePreserved": True,
            "lineCountPreserved": True,
            "requestIdentityChanged": True,
        })

    def test_varying_prefix_pure_builtin_reads_preserve_both_backend_boundaries(self):
        completed = subprocess.run(
            [str(self.binary), "--normalizer-varying-readonly-builtins"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "ifControlAccepted": True,
            "forControlAccepted": True,
            "whileControlAccepted": True,
            "groupedMutationRejectedByBoth": True,
            "groupedPrefixMutationRejectedByBoth": True,
            "parameterShadowBoundedRejected": True,
            "pureBuiltinsBoundedAccepted": True,
            "pureBuiltinsGenericAccepted": True,
            "mainMutationPreserved": True,
            "prefixValueCopyPreserved": True,
            "unusedSuffixNotFilled": True,
            "shadowSinRejectedByBoth": True,
            "shadowSaturateRejectedByBoth": True,
            "shadowConstructorRejectedByBoth": True,
            "unknownAroundConstructorRejectedByBoth": True,
            "unknownAroundTextureRejectedByBoth": True,
            "outRejectedByBoth": True,
            "inoutRejectedByBoth": True,
        })

    def test_swift_normalizer_localizes_only_main_scoped_mutable_varying(self):
        completed = subprocess.run(
            [str(self.binary), "--normalizer-mutable-fragment-varying"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "mainMutationLowered": True,
            "interfacePreserved": True,
            "helperMutationRejected": True,
            "arrayMutationRejected": True,
            "readOnlyPreserved": True,
        })

    def test_backend_canonicalizer_unrolls_only_proven_varying_prefix(self):
        completed = subprocess.run(
            [str(self.binary), "--backend-canonicalizer"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "arraysCompacted": True,
            "loopsUnrolled": True,
            "boundedFrontendAccepted": True,
            "genericNormalizerAccepted": True,
            "assignmentNarrowed": True,
            "smallArrayLoopUnrolled": True,
            "smallArrayBoundedFrontendAccepted": True,
            "smallArrayGenericNormalizerAccepted": True,
            "smallArrayDynamicBoundPreserved": True,
            "smallArrayOutOfBoundsPreserved": True,
            "dynamicBoundPreserved": True,
            "controlFlowPreserved": True,
            "outOfPrefixPreserved": True,
            "packedAudioArrayCompacted": True,
            "packedAudioLoopsUnrolled": True,
            "packedAudioFrontendAccepted": True,
            "packedAudioGenericNormalizerAccepted": True,
            "unresolvedPackedIndexPreserved": True,
            "mutatedPackedIndexPreserved": True,
            "helperMutatedPackedIndexPreserved": True,
            "partialPackedWritePreserved": True,
            "strictPackedShiftLowered": True,
            "strictPackedShiftFrontendAccepted": True,
            "strictPackedDynamicBoundPreserved": True,
            "crossComponentPackedMismatchPreserved": True,
        })

    def test_numeric_constant_expression_uses_glsl_precedence(self):
        completed = subprocess.run(
            [str(self.binary), "--numeric-expression"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "additiveBeforeShift": 6,
            "shiftBeforeBitwiseAnd": 4,
            "parenthesizedShift": 6,
            "invalidFractionalShiftRejected": True,
        })

    def test_compilation_coordinator_restarts_for_independent_key(self):
        completed = subprocess.run(
            [str(self.binary), "--coordinator"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        output = json.loads(completed.stdout)
        self.assertIsNone(output.get("composedFailure"))
        self.assertEqual(output, {
            "operationCount": 3,
            "firstSource": "spawn",
            "repeatedSource": "spawn",
            "independentSource": "spawn",
            "firstFailed": True,
            "repeatedFailed": True,
            "independentSucceeded": True,
        })

    def test_resolution_cache_only_reuses_accepted_exact_inputs(self):
        completed = subprocess.run(
            [str(self.binary), "--resolution-cache"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "acceptedOperationCount": 1,
            "firstAcceptedCacheHit": False,
            "repeatedAcceptedCacheHit": True,
            "rejectedOperationCount": 2,
            "firstRejectedCacheHit": False,
            "repeatedRejectedCacheHit": False,
        })

    def test_straight_alpha_preserving_proves_composed_same_slot_output(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-straight-preserving"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        output = json.loads(completed.stdout)
        self.assertEqual(output["positiveKind"], "straight-alpha-preserving")
        self.assertEqual(output["positiveSlot"], 0)
        self.assertEqual(output["composedKind"], "straight-alpha-preserving")
        self.assertEqual(output["composedSampleCount"], 4)
        self.assertTrue(output["composedOutputPremultiplied"])
        self.assertTrue(output["unrelatedAlphaRejected"])
        self.assertTrue(output["mixedSlotRejected"])
        self.assertEqual(output["directKind"], "straight-alpha-preserving")
        self.assertEqual(output["directSampleCount"], 3)
        self.assertTrue(output["directOutputPremultiplied"])
        self.assertTrue(output["directAlphaWriteRejected"])
        self.assertTrue(output["directHiddenSampleRejected"])
        self.assertTrue(output["directWrongSlotRejected"])
        self.assertTrue(output["singleSampleComputedRGBAAccepted"])
        self.assertTrue(output["singleSampleScalarizedRGBAAccepted"])
        self.assertEqual(output["singleSampleSourceTransfer"], "straightAlphaPreserving(textureSlot: 0)")
        self.assertIsNone(output.get("singleSampleBuilderFailure"))
        self.assertTrue(output["singleSampleBuilderAccepted"])
        self.assertTrue(output["singleSampleUnpremultiplied"])
        self.assertTrue(output["singleSampleOutputPremultiplied"])
        self.assertTrue(output["singleSampleExtraReadRejected"])
        self.assertTrue(output["singleSampleDuplicateSampleRejected"])
        self.assertTrue(output["singleSampleConstantAlphaRejected"])
        self.assertTrue(output["singleSampleRGBAlphaRejected"])
        self.assertTrue(output["singleSampleDetachedSampleRejected"])
        self.assertTrue(output["singleSampleSpacedSampleRejected"])
        self.assertTrue(output["singleSampleTextureReadRejected"])

    def test_audio_scalar_array_swizzle_is_removed_from_metal_abi(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-straight-preserving"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        output = json.loads(completed.stdout)
        self.assertNotIn("g_AudioSpectrum16Left[0].x", output.get("composedMetal", ""))
        self.assertIn(
            "g_AudioSpectrum16Left[int(signal)].x",
            output.get("composedMetal", ""),
        )
        self.assertTrue(output["nonAudioVectorArrayRejected"])

    def test_product_builder_accepts_typed_unorm_whole_signal_accumulator(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-independent-unorm-accumulator"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "positiveKind": "independent-alpha-signal-preserving",
            "positiveSlot": 0,
            "nestedProductAccepted": True,
            "memberCarrierRejected": True,
            "secondCarrierRejected": True,
            "wrongSlotRejected": True,
        })

    def test_product_builder_proves_scalar_two_color_interpolation(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-interpolation"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "positiveKind": "interpolated-color",
            "positiveSlots": [0, 1],
            "unprovenOutputChannelUse": "unproven",
            "vectorWeightRejected": True,
            "mutatedColorRejected": True,
        })

    def test_product_builder_proves_exact_red_green_projection(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-preserved-channel-use"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "directRedGreen": "redGreenOnly",
            "mixedSubset": "redGreenOnly",
            "greenOnly": "greenOnly",
            "wholeVector": "wholeVector",
            "unsafeBlue": "unproven",
        })

    def test_product_builder_proves_normalized_same_slot_sample_sum(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-normalized-sample-sum"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "analyzedTransfer": "passthrough",
            "positiveKind": "passthrough",
            "positiveSlot": 0,
            "renamedHelperAccepted": True,
            "immutableAliasAccepted": True,
            "mutatedAliasRejected": True,
            "reusedAliasRejected": True,
            "conditionalAliasRejected": True,
            "nonNormalizedRejected": True,
            "negativeWeightRejected": True,
            "zeroWeightRejected": True,
            "mixedSlotRejected": True,
            "hiddenSampleRejected": True,
            "branchingHelperRejected": True,
        })

    def test_product_builder_preserves_alpha_weighted_sample_average(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-alpha-weighted-sample-average"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "analyzedTransfer": "straightAlpha",
            "sourceSlot": 0,
            "sampleCount": 4,
            "renamedLocalsAccepted": True,
            "threeSampleCombinationAccepted": True,
            "boundedFrontendAccepted": True,
            "boundedSampleUnpremultipliedCount": 4,
            "boundedOutputPremultiplied": True,
            "positiveKind": "straight-alpha",
            "positiveSlot": 0,
            "genericSampleUnpremultipliedCount": 4,
            "genericOutputPremultiplied": True,
            "denominatorMismatchRejected": True,
            "hiddenSampleRejected": True,
            "wrongWeightRejected": True,
            "wrongNormalizationRejected": True,
            "earlyNormalizationRejected": True,
            "compilerDriftRejected": True,
            "helperConflictRejected": True,
        })

    def test_product_builder_preserves_straight_rgb_alpha_boundary(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-straight-preserving"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        output = json.loads(completed.stdout)
        self.assertEqual({key: output[key] for key in (
            "positiveKind", "positiveSlot", "sampleUnpremultiplied",
            "outputPremultiplied", "helperPairPresent", "wrongSlotRejected",
            "helperConflictRejected"
        )}, {
            "positiveKind": "straight-alpha-preserving",
            "positiveSlot": 0,
            "sampleUnpremultiplied": True,
            "outputPremultiplied": True,
            "helperPairPresent": True,
            "wrongSlotRejected": True,
            "helperConflictRejected": True,
        })

    def test_product_builder_accepts_rgb_reads_before_single_alpha_attenuation(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-straight-attenuation"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "analyzedTransfer": "straightAlpha",
            "positiveKind": "straight-alpha",
            "positiveSlot": 0,
            "sampleUnpremultiplied": True,
            "alphaOnlyMutationPreserved": True,
            "outputPremultiplied": True,
            "unrelatedAlphaReadRejected": True,
            "wholeVectorUseRejected": True,
            "rgbWriteRejected": True,
        })

    def test_product_builder_conserves_source_proven_independent_straight_output(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-straight-output"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "analyzedTransfer": "straightAlpha",
            "positiveKind": "straight-alpha",
            "positiveSlot": 0,
            "sampleUnpremultiplied": True,
            "outputPremultiplied": True,
            "wrongSlotRejected": True,
            "duplicateOutputRejected": True,
            "helperConflictRejected": True,
        })

    def test_product_builder_conserves_straight_rgb_scalar_alpha_boundary(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-straight-rgb-scalar-alpha"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "analyzedTransfer": "straightAlpha",
            "positiveKind": "straight-alpha",
            "positiveSlot": 0,
            "sourceSampleUnpremultiplied": True,
            "auxiliarySamplePreserved": True,
            "outputPremultiplied": True,
            "missingAuxiliaryRejected": True,
            "duplicateAuxiliaryRejected": True,
            "rgbWriteRejected": True,
            "outputShapeRejected": True,
            "maskedAccepted": True,
            "maskedSourceSampleUnpremultiplied": True,
            "maskedDataSamplesPreserved": True,
            "maskedOutputPremultiplied": True,
            "maskedCompilerTransformRejected": True,
            "maskedCompilerOrderRejected": True,
            "maskedCompilerControlFlowRejected": True,
            "maskedCompilerMixRejected": True,
        })

    def test_product_builder_lowers_source_proven_conditional_straight_union(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-conditional-straight"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "positiveKind": "straight-alpha",
            "positiveSlot": 0,
            "unpremultipliedSamples": 2,
            "terminalPremultiply": True,
            "missingSampleRejected": True,
            "wrongAlphaWriteRejected": True,
            "outputReadRejected": True,
            "helperConflictRejected": True,
        })

    def test_product_builder_lowers_compiler_spilled_provider_overlay(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-compiler-spilled-overlay"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "positiveKind": "straight-alpha",
            "sourceSampleUnpremultiplied": True,
            "providerSampleUnpremultiplied": True,
            "outputPremultiplied": True,
            "swappedInputRejected": True,
            "wrongComponentRejected": True,
            "zeroWeightRejected": True,
            "hiddenSampleRejected": True,
        })

    def test_product_builder_applies_default_straight_boundary_to_unproven_color(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-default-straight-boundary"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "positiveKind": "default-straight-color-boundary",
            "positiveSlots": [0],
            "decodedBackend": "genericCompilerArtifact",
            "colorBoundaryPreserved": True,
            "sourceSampleAdaptationCount": 2,
            "maskSampleUntouched": True,
            "bothReturnsAdapted": True,
            "helperAndDynamicUniformPreserved": True,
            "renamedHelperProgramAccepted": True,
            "missingReturnRejected": True,
            "helperConflictRejected": True,
            "alphaOnlyMisuseRejected": True,
            "dataOutputBoundaryRejected": True,
            "signalExpectationStaysRejected": True,
        })

    def test_product_normalizer_reuses_typed_mix_vector_narrowing(self):
        completed = subprocess.run(
            [str(self.binary), "--normalizer-typed-mix"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "firstWideArgumentNarrowed": False,
            "secondWideArgumentNarrowed": False,
            "vec2ArgumentNarrowed": False,
            "explicitSwizzlePreserved": True,
            "userDefinedMixPreserved": True,
            "invalidWeightPreserved": False,
            "scalarFirstBroadcasted": True,
            "scalarSecondBroadcasted": True,
            "scalarLiteralBroadcasted": True,
            "compoundScalarPreserved": False,
            "userDefinedScalarMixPreserved": True,
            "integerLiteralPreserved": False,
            "unsignedLiteralPreserved": True,
            "signedIntegerSwizzlePreserved": True,
            "unsignedIntegerSwizzlePreserved": True,
        })

    def test_integer_rounding_builtin_scalar_contract_and_negative_boundaries(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)

            def run(body, declarations=""):
                path = root / "fixture.frag"
                path.write_text(
                    "varying vec2 v_TexCoord;\n" + declarations
                    + "\nvoid main() {\n" + body + "\ngl_FragColor = vec4(1.0);\n}",
                    encoding="utf-8",
                )
                result = subprocess.run(
                    [str(self.binary), "--normalizer-integer-rounding", str(path)],
                    check=True, capture_output=True, text=True,
                )
                return json.loads(result.stdout)

            compiler = REPOSITORY_ROOT / "MyWallpaperX/Resources/SceneShaderCompilerTools/glslang"
            for builtin in ("floor", "ceil", "trunc"):
                result = run("int index = " + builtin + "(v_TexCoord.x * 8.0);")
                self.assertIn("int index = int(" + builtin, result["canonical"])
                self.assertNotIn("error", result)
                vertex, fragment = root / "compiled.vert", root / "compiled.frag"
                vertex.write_text(result["vertex"], encoding="utf-8")
                fragment.write_text(result["fragment"], encoding="utf-8")
                compiled = subprocess.run(
                    [str(compiler), "-V", "--auto-map-bindings", "--auto-map-locations",
                     "-l", str(vertex), str(fragment)],
                    cwd=root, capture_output=True, text=True,
                )
                self.assertEqual(compiled.returncode, 0, compiled.stdout + compiled.stderr)
            for body in (
                "int index = floor(v_TexCoord);",
                "int index = floor(v_TexCoord.x) + 0.5;",
                "int index = mystery(v_TexCoord.x);",
            ):
                self.assertNotIn("int index = int(", run(body)["canonical"])
            shadowed = run(
                "int index = floor(v_TexCoord.x);",
                "float floor(float x) { return x; }",
            )
            self.assertNotIn("int index = int(", shadowed["canonical"])

    def test_product_normalizer_preserves_scalar_vector_expressions(self):
        completed = subprocess.run(
            [str(self.binary), "--normalizer-scalar-vector-assignment"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "projectedComponentPreserved": True,
            "scalarFunctionPreserved": True,
            "vectorIndexPreserved": True,
            "commaDeclarationPreserved": True,
            "bareVectorArithmeticNarrowed": True,
            "componentWiseExpressionNarrowed": True,
            "numericBoolCompoundNormalized": True,
            "numericCompoundPreserved": True,
            "controlFlowPreserved": True,
            "floatingModuloNormalized": True,
            "integerModuloPreserved": True,
            "scalarBuiltInEndpointsNormalized": False,
            "arithmeticRewriteIdempotent": True,
        })

    def test_product_normalizer_broadcasts_only_typed_scalar_builtin_assignments(self):
        fragment = """
            varying vec2 v_TexCoord;
            uniform sampler2D g_Texture0;
            uniform float u_Thickness;
            uniform float u_Frequency;
            uniform float u_Amplitude;
            uniform float u_Intensity;
            uniform float u_Opacity;
            uniform vec2 u_Offset;
            vec3 composeColor(vec3 base, vec3 color, float weight) {
                return mix(base, color, weight);
            }
            void main() {
                vec4 scene = texSample2D(g_Texture0, v_TexCoord);
                vec2 signal = v_TexCoord;
                signal = pow(saturate(u_Thickness - abs(sin(v_TexCoord.x * 10 / u_Frequency + u_Offset.x) - (v_TexCoord.y * 10 + u_Offset.y) / u_Amplitude)), 1.0 / u_Intensity);
                vec3 result = composeColor(scene.rgb, vec3(0.25), u_Opacity * signal);
                gl_FragColor = vec4(result, scene.a);
            }
        """

        def normalized(source):
            with tempfile.TemporaryDirectory(prefix="mwx-scalar-broadcast-test-") as directory:
                path = Path(directory) / "fixture.frag"
                path.write_text(textwrap.dedent(source), encoding="utf-8")
                completed = subprocess.run(
                    [str(self.binary), "--normalizer-source", str(path)],
                    cwd=REPOSITORY_ROOT, check=True, capture_output=True, text=True,
                )
            return json.loads(completed.stdout)

        output = normalized(fragment)
        self.assertNotIn("error", output)
        self.assertEqual(output["idempotent"], "true")
        compact = "".join(output["fragment"].split())
        self.assertIn("signal=vec2(pow(saturate(", compact)
        self.assertIn("1.0/u_Intensity));", compact)
        # Use bare read-only arguments so the existing function conversion
        # owner can prove the compound vector value independently of calls.
        direct = normalized(fragment.replace("vec3(0.25)", "scene.rgb"))
        self.assertIn("(u_Opacity*signal).x", "".join(direct["fragment"].split()))
        with tempfile.TemporaryDirectory(prefix="mwx-scalar-broadcast-compile-") as directory:
            root = Path(directory)
            vertex_path, fragment_path = root / "fixture.vert", root / "fixture.frag"
            vertex_path.write_text(direct["vertex"], encoding="utf-8")
            fragment_path.write_text(direct["fragment"], encoding="utf-8")
            compiler = REPOSITORY_ROOT / "MyWallpaperX/Resources/SceneShaderCompilerTools/glslang"
            compiled = subprocess.run(
                [str(compiler), "-V", "--auto-map-bindings", "--auto-map-locations",
                 "-l", str(vertex_path), str(fragment_path)],
                cwd=root, capture_output=True, text=True,
            )
            self.assertEqual(compiled.returncode, 0, compiled.stdout + compiled.stderr)

        member = normalized(fragment.replace(
            "vec2 signal = v_TexCoord;",
            "vec2 signal = v_TexCoord; signal.x = sin(u_Intensity);",
        ).replace("uniform float u_Thickness;", "uniform float u_Thickness;\nuniform vec2 x;"))
        self.assertIn("signal.x=sin(u_Intensity);", "".join(member["fragment"].split()))
        self.assertNotIn("signal.x=vec2(", "".join(member["fragment"].split()))

        for parameter in ("out float weight", "inout float weight", "int weight", "bool weight"):
            with self.subTest(parameter=parameter):
                candidate = fragment.replace("vec3(0.25)", "scene.rgb").replace(
                    "float weight)", parameter + ")"
                )
                preserved = normalized(candidate)
                self.assertNotIn("(u_Opacity*signal).x", "".join(preserved["fragment"].split()))

        for replacement in (
            "unknown(u_Thickness)",
            "sin(v_TexCoord)",
            "pow(v_TexCoord, u_Intensity)",
            "u_Thickness + v_TexCoord",
            "v_TexCoord * vec3(1.0)",
        ):
            with self.subTest(replacement=replacement):
                candidate = fragment.replace(
                    "pow(saturate(u_Thickness - abs(sin(v_TexCoord.x * 10 / u_Frequency + u_Offset.x) - (v_TexCoord.y * 10 + u_Offset.y) / u_Amplitude)), 1.0 / u_Intensity)",
                    replacement,
                )
                rejected = normalized(candidate)
                self.assertNotIn("signal=vec2(" + "".join(replacement.split()),
                                 "".join(rejected.get("fragment", "").split()))

        for parameters in ("float value", "out float value", "inout float value"):
            with self.subTest(parameters=parameters):
                shadowed = normalized(fragment.replace(
                    "void main() {",
                    f"float sin({parameters}) {{ return value; }}\nvoid main() {{",
                ))
                self.assertIn("signal=vec2(pow(", "".join(shadowed["fragment"].split()))
        overloaded = normalized(fragment.replace(
            "void main() {",
            "float sin(float value) { return value; }\n"
            "vec2 sin(vec2 value) { return value; }\nvoid main() {",
        ))
        self.assertNotIn("signal=vec2(pow(", "".join(overloaded["fragment"].split()))

    def test_numeric_boolean_identifiers_preserve_non_numeric_uses(self):
        completed = subprocess.run(
            [str(self.binary), "--normalizer-boolean-identifiers"],
            cwd=REPOSITORY_ROOT, check=True, capture_output=True, text=True,
        )
        result = json.loads(completed.stdout)
        self.assertTrue(result)
        self.assertTrue(all(result.values()), result)

    def test_product_normalizer_narrows_only_unambiguous_direct_function_arguments(self):
        completed = subprocess.run(
            [str(self.binary), "--normalizer-direct-function-vector-argument"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "widerDirectArgumentNarrowed": True,
            "multipleFunctionsNarrowed": True,
            "explicitSwizzlePreserved": True,
            "sameWidthPreserved": True,
            "localAliasPreserved": True,
            "overloadedFunctionPreserved": True,
            "scalarArgumentTruncated": True,
            "scalarArgumentPreserved": True,
            "untypedArgumentPreserved": True,
            "mixedWidthArgumentPreserved": True,
        })

    def test_late_vector_arguments_preserve_writable_interface_swizzles(self):
        compiler = REPOSITORY_ROOT / "MyWallpaperX/Resources/SceneShaderCompilerTools/glslang"
        fragment = "varying vec4 carrier;\nvoid main() { gl_FragColor = carrier; }"
        for qualifier in ("out", "inout"):
            with self.subTest(qualifier=qualifier), tempfile.TemporaryDirectory(
                prefix="mwx-writable-vector-"
            ) as directory:
                root = Path(directory)
                vertex = textwrap.dedent("""
                    attribute vec3 a_Position;
                    attribute vec2 a_TexCoord;
                    varying vec4 carrier;
                    uniform int u_Count;
                    float writePair(QUALIFIER vec2 pair) {
                        pair = vec2(0.2, 0.4); return 1.0;
                    }
                    void main() {
                        carrier = vec4(0.0, 0.0, 0.6, 1.0);
                        float written = writePair(carrier);
                        for (int i = 0; i < u_Count; ++i) { carrier.z += 0.001; }
                        gl_Position = vec4(a_Position, written);
                    }
                """).replace("QUALIFIER", qualifier)
                (root / "author.vert").write_text(vertex)
                (root / "author.frag").write_text(fragment)
                result = subprocess.run(
                    [str(self.binary), "--normalizer-source", str(root / "author.frag"),
                     str(root / "author.vert")], cwd=REPOSITORY_ROOT,
                    capture_output=True, text=True, check=True,
                )
                pair = json.loads(result.stdout)
                self.assertNotIn("error", pair)
                self.assertIn("writePair(carrier.xy)", "".join(pair["vertex"].split()))
                for stage in ("vertex", "fragment"):
                    (root / ("normalized.vert" if stage == "vertex" else "normalized.frag")).write_text(pair[stage])
                linked = subprocess.run(
                    [str(compiler), "-V", "--auto-map-bindings", "--auto-map-locations",
                     "-l", "normalized.vert", "normalized.frag"],
                    cwd=root, capture_output=True, text=True,
                )
                self.assertEqual(linked.returncode, 0, linked.stdout + linked.stderr)

    def test_product_normalizer_admits_loose_builtin_compat_shapes(self):
        completed = subprocess.run(
            [str(self.binary), "--normalizer-loose-builtin-compat"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "accepted": True,
            "log10DefineEmitted": True,
            "vectorLog10Accepted": True,
            "compoundLiteralBroadcast": True,
            "scalarSiblingSpelled": True,
            "untypedCompoundPreserved": True,
            "intCompoundBroadcast": True,
            "lerpRewrittenToMix": True,
            "rsqrtDefineEmitted": True,
            "exp10DefineEmitted": True,
            "hlslCallSitesPreserved": True,
            "fmodDefineEmitted": True,
            "fmodCallSitesPreserved": True,
        })

    def test_product_normalizer_renames_metal_reserved_alternative_tokens(self):
        completed = subprocess.run(
            [str(self.binary), "--normalizer-metal-reserved-tokens"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "accepted": True,
            "orRenamedWithUses": True,
            "andFamilyRenamed": True,
            "noWholeWordLeft": True,
            "cleanInputUntouched": True,
            "collisionExtended": True,
        })

    def test_product_normalizer_narrows_only_direct_texture_sample_assignments(self):
        completed = subprocess.run(
            [str(self.binary), "--normalizer-direct-texture-sample-assignment"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "vec3Narrowed": True,
            "nestedVec2Narrowed": True,
            "scalarLodNarrowed": True,
            "explicitSwizzlePreserved": True,
            "compoundExpressionPreserved": True,
            "localOverloadPreserved": True,
        })

    def test_product_normalizer_preserves_vertex_position_contract(self):
        completed = subprocess.run(
            [str(self.binary), "--normalizer-position"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(json.loads(completed.stdout), {
            "directUsesClipSpace": True,
            "directAvoidsTargetPixels": True,
            "projectedUsesTargetPixels": True,
            "typedPositionFacts": True,
        })

    def test_request_export_and_source_keyed_artifact_acceptance(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            first, requests, cache, first_log = self.run_harness(
                root, route="observe-only"
            )
            self.assertEqual(first["status"], "unavailable")
            self.assertEqual(
                first["code"],
                "compiler-configuration-licensebundleunavailable",
            )
            self.assertTrue(first["permitsBoundedFrontend"])
            self.assertIn(
                "state=generic-only profile=ordinary-shader "
                "outcome=shared-backend-fallback",
                first_log,
            )
            request_files = list(requests.glob("*.json"))
            self.assertEqual([path.stem for path in request_files], [first["requestKey"]])
            request = json.loads(request_files[0].read_text(encoding="utf-8"))
            self.assertEqual(request["requestID"], first["requestKey"])
            self.assertEqual([stage["stage"] for stage in request["stages"]], [
                "vertex", "fragment"
            ])

            artifact = self.python_artifact(first["requestKey"])
            self.assertEqual(
                artifact["program"]["fragmentOutputChannelUse"], "unproven"
            )
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, accepted_log = self.run_harness(
                root, route="prefer-generic"
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["backend"], "genericCompilerArtifact")
            self.assertEqual(accepted["uniformBufferIndex"], 8)
            self.assertEqual(accepted["uniformNames"], [
                "mwxRenderSize",
            ])
            self.assertEqual(accepted["textureSlots"], [0])

            self.assertEqual(accepted["colorTransfer"], "passthrough")
            self.assertEqual(accepted["fragmentOutputChannelUse"], "redDefined")
            self.assertIn(
                "state=generic-only profile=ordinary-shader "
                "outcome=accepted reason=- ", accepted_log
            )
            self.assertIn("count=1", accepted_log)

            default_accepted, _, _, default_log = self.run_harness(
                root, route=None
            )
            self.assertEqual(default_accepted["status"], "accepted")
            self.assertEqual(
                default_accepted["backend"], "genericCompilerArtifact"
            )
            self.assertIn(
                "state=generic-only profile=ordinary-shader "
                "outcome=accepted reason=- ",
                default_log,
            )

            disabled, _, _, disabled_log = self.run_harness(
                root,
                route=None,
                profile_routes="ordinary-shader=disable-generic",
            )
            self.assertEqual(disabled["status"], "unavailable")
            self.assertEqual(disabled["code"], "route-disabled")
            self.assertIn(
                "state=disable-generic profile=ordinary-shader outcome=fallback "
                "reason=route-disabled ",
                disabled_log,
            )

            invalid, _, _, invalid_log = self.run_harness(
                root,
                route=None,
                profile_routes="ordinary-shader=unknown-route",
            )
            self.assertEqual(invalid["status"], "unavailable")
            self.assertEqual(invalid["code"], "route-invalid")
            self.assertFalse(invalid["permitsBoundedFrontend"])
            self.assertNotIn("outcome=accepted", invalid_log)

            changed, _, _, changed_log = self.run_harness(
                root,
                route="prefer-generic",
                fragment=FRAGMENT + "\n// distinct prepared source\n",
            )
            self.assertEqual(changed["status"], "unavailable")
            self.assertEqual(
                changed["code"],
                "compiler-configuration-licensebundleunavailable",
            )
            self.assertNotEqual(changed["requestKey"], accepted["requestKey"])
            self.assertIn(
                "profile=ordinary-shader outcome=shared-backend-fallback "
                "reason=compiler-configuration-licensebundleunavailable",
                changed_log,
            )

    def test_preserved_rgba_output_has_distinct_raw_data_artifact_contract(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-rgba-data-") as directory:
            root = Path(directory)
            color, _, _, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=PRESERVED_RGBA_FRAGMENT,
            )
            data, requests, cache, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=PRESERVED_RGBA_FRAGMENT,
                graph_slots=(0,),
                graph_input_slots=(0,),
                has_only_graph_input_sampler=True,
                preserved_rgba_output=True,
            )
            self.assertNotEqual(color["requestKey"], data["requestKey"])
            self.assertEqual(
                data["routeProfile"],
                "source-proven-preserved-rgba-state-transform",
            )
            self.assertEqual(data["routeState"], "observe-only")
            self.assertEqual(data["fallbackOwner"], "bounded-frontend")
            request = json.loads(
                (requests / f"{data['requestKey']}.json").read_text(encoding="utf-8")
            )
            self.assertEqual(request["schemaVersion"], 8)
            self.assertEqual(request["premultipliedColorInputSlots"], [])
            self.assertEqual(request["outputSemantics"], "preserved-rgba-unorm")

            missing, _, _, _ = self.run_harness(
                root,
                route=None,
                fragment=PRESERVED_RGBA_FRAGMENT,
                graph_slots=(0,),
                graph_input_slots=(0,),
                has_only_graph_input_sampler=True,
                preserved_rgba_output=True,
            )
            self.assertEqual(missing["routeState"], "generic-only")
            self.assertFalse(missing["permitsBoundedFrontend"])

            artifact = self.artifact(
                data["requestKey"],
                color_transfer="preserved-rgba-data",
                output_semantics="preserved-rgba-unorm",
            )
            (cache / f"{data['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, _ = self.run_harness(
                root,
                route=None,
                fragment=PRESERVED_RGBA_FRAGMENT,
                graph_slots=(0,),
                graph_input_slots=(0,),
                has_only_graph_input_sampler=True,
                preserved_rgba_output=True,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertEqual(accepted["colorTransfer"], "unresolved")
            self.assertEqual(accepted["fragmentOutputChannelUse"], "redDefined")

            artifact["program"]["fragmentOutputChannelUse"] = "unproven"
            (cache / f"{data['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            rejected, _, _, _ = self.run_harness(
                root,
                route=None,
                fragment=PRESERVED_RGBA_FRAGMENT,
                graph_slots=(0,),
                graph_input_slots=(0,),
                has_only_graph_input_sampler=True,
                preserved_rgba_output=True,
            )
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])

            disabled, _, _, _ = self.run_harness(
                root,
                route="disable-generic",
                fragment=PRESERVED_RGBA_FRAGMENT,
                graph_slots=(0,),
                graph_input_slots=(0,),
                has_only_graph_input_sampler=True,
                preserved_rgba_output=True,
            )
            self.assertEqual(disabled["code"], "route-disabled")
            self.assertTrue(disabled["permitsBoundedFrontend"])

            still_generic, _, _, _ = self.run_harness(
                root,
                route="prefer-generic",
                fragment=PRESERVED_RGBA_FRAGMENT,
                graph_slots=(0,),
                graph_input_slots=(0,),
                has_only_graph_input_sampler=True,
                preserved_rgba_output=True,
            )
            self.assertEqual(still_generic["routeState"], "generic-only")

    def test_preserved_rgba_state_profile_is_structural_and_fail_closed(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-rgba-route-") as directory:
            root = Path(directory)
            for fragment, typed_mask, only_graph_sampler in (
                (PRESERVED_RGBA_MULTI_SAMPLE_FRAGMENT, False, True),
                (PRESERVED_RGBA_MASKED_FRAGMENT, True, False),
            ):
                observed, _, _, _ = self.run_harness(
                    root,
                    route="observe-only",
                    fragment=fragment,
                    graph_slots=(0,),
                    graph_input_slots=(0,),
                    has_typed_opacity_mask=typed_mask,
                    has_only_graph_input_sampler=only_graph_sampler,
                    preserved_rgba_output=True,
                )
                self.assertEqual(
                    observed["routeProfile"],
                    "source-proven-preserved-rgba-state-transform",
                )

            controls = (
                {},
                {"graph_slots": (0, 1), "graph_input_slots": (0, 1)},
                {"has_external_provider": True},
                {"fragment": PRESERVED_RGBA_CONDITIONAL_FRAGMENT},
            )
            for overrides in controls:
                arguments = {
                    "route": "observe-only",
                    "fragment": PRESERVED_RGBA_FRAGMENT,
                    "graph_slots": (0,),
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                    "preserved_rgba_output": True,
                }
                arguments.update(overrides)
                if not overrides:
                    arguments["has_only_graph_input_sampler"] = False
                observed, _, _, _ = self.run_harness(root, **arguments)
                self.assertEqual(observed["routeProfile"], "ordinary-shader")

            color, _, _, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=PRESERVED_RGBA_FRAGMENT,
                graph_slots=(0,),
                graph_input_slots=(0,),
                has_only_graph_input_sampler=True,
            )
            self.assertEqual(color["routeProfile"], "ordinary-shader")

    def test_red_green_scalar_splat_has_typed_raw_output_owner(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-rg-splat-") as directory:
            root = Path(directory)
            color, _, _, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=RED_GREEN_SCALAR_SPLAT_FRAGMENT,
                has_only_scalar_data_inputs=True,
            )
            first, requests, cache, _ = self.run_harness(
                root,
                route=None,
                fragment=RED_GREEN_SCALAR_SPLAT_FRAGMENT,
                produces_red_green_unorm_output=True,
                has_only_scalar_data_inputs=True,
            )
            self.assertNotEqual(color["requestKey"], first["requestKey"])
            self.assertEqual(
                first["routeProfile"],
                "source-proven-red-green-unorm-scalar-splat",
            )
            self.assertEqual(first["routeState"], "generic-only")
            self.assertEqual(first["fallbackOwner"], "bounded-frontend")
            self.assertFalse(first["permitsBoundedFrontend"])
            request = json.loads(
                (requests / f"{first['requestKey']}.json").read_text(
                    encoding="utf-8"
                )
            )
            self.assertEqual(request["outputSemantics"], "red-green-unorm")

            artifact = self.artifact(
                first["requestKey"],
                color_transfer="red-green-unorm-data",
                output_semantics="red-green-unorm",
            )
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, _ = self.run_harness(
                root,
                route=None,
                fragment=RED_GREEN_SCALAR_SPLAT_FRAGMENT,
                produces_red_green_unorm_output=True,
                has_only_scalar_data_inputs=True,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["colorTransfer"], "unresolved")
            self.assertEqual(accepted["fragmentOutputChannelUse"], "redDefined")

            artifact["outputSemantics"] = "color"
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            rejected, _, _, _ = self.run_harness(
                root,
                route=None,
                fragment=RED_GREEN_SCALAR_SPLAT_FRAGMENT,
                produces_red_green_unorm_output=True,
                has_only_scalar_data_inputs=True,
            )
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])

            disabled, _, _, _ = self.run_harness(
                root,
                route="disable-generic",
                fragment=RED_GREEN_SCALAR_SPLAT_FRAGMENT,
                produces_red_green_unorm_output=True,
                has_only_scalar_data_inputs=True,
            )
            self.assertEqual(disabled["code"], "route-disabled")
            self.assertTrue(disabled["permitsBoundedFrontend"])

            vector, _, _, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=RED_GREEN_VECTOR_OUTPUT_FRAGMENT,
                produces_red_green_unorm_output=True,
                has_only_scalar_data_inputs=True,
            )
            self.assertEqual(vector["routeProfile"], "ordinary-shader")

            unseen, _, _, _ = self.run_harness(
                root,
                route=None,
                fragment=RED_GREEN_CONSTANT_SPLAT_FRAGMENT,
                produces_red_green_unorm_output=True,
                has_only_scalar_data_inputs=True,
            )
            self.assertEqual(
                unseen["routeProfile"],
                "source-proven-red-green-unorm-scalar-splat",
            )
            self.assertEqual(unseen["routeState"], "generic-only")

    def test_python_worker_rejects_typed_input_without_compatible_transfer(self):
        assert_python_worker_rejects_typed_input_without_compatible_transfer(self)

    def test_preserved_rgba_builder_requires_definite_whole_output(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-preserved-rgba-data"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        observed = json.loads(completed.stdout)
        self.assertEqual(observed, {
            "outputSemantics": "preserved-rgba-unorm",
            "colorTransfer": "preserved-rgba-data",
            "wholeOutputAccepted": True,
            "helperOutputRejected": True,
            "rawMetalPreserved": True,
        })

    def test_red_green_builder_preserves_raw_whole_output(self):
        completed = subprocess.run(
            [str(self.binary), "--builder-red-green-data"],
            cwd=REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        observed = json.loads(completed.stdout)
        self.assertEqual(observed, {
            "outputSemantics": "red-green-unorm",
            "colorTransfer": "red-green-unorm-data",
            "scalarOutputAccepted": True,
            "constantOutputAccepted": True,
            "helperOutputRejected": True,
            "rawMetalPreserved": True,
        })

    def test_normalized_sample_sum_profile_is_generic_only_and_reversible(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-sum-route-") as directory:
            root = Path(directory)
            first, _, cache, _ = self.run_harness(
                root,
                route=None,
                fragment=NORMALIZED_SAMPLE_SUM_FRAGMENT,
            )
            self.assertEqual(
                first["routeProfile"],
                "source-proven-normalized-sample-sum",
            )
            self.assertEqual(first["routeState"], "generic-only")
            self.assertFalse(first["permitsBoundedFrontend"])

            artifact = self.python_artifact(
                first["requestKey"],
                fragment_source=NORMALIZED_SAMPLE_SUM_FRAGMENT,
            )
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=NORMALIZED_SAMPLE_SUM_FRAGMENT,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertIn(
                "state=generic-only "
                "profile=source-proven-normalized-sample-sum outcome=accepted",
                accepted_log,
            )

            disabled, _, _, disabled_log = self.run_harness(
                root,
                route=None,
                profile_routes=(
                    "source-proven-normalized-sample-sum=disable-generic"
                ),
                fragment=NORMALIZED_SAMPLE_SUM_FRAGMENT,
            )
            self.assertEqual(disabled["status"], "unavailable")
            self.assertEqual(disabled["code"], "route-disabled")
            self.assertTrue(disabled["permitsBoundedFrontend"])
            self.assertIn(
                "state=disable-generic "
                "profile=source-proven-normalized-sample-sum outcome=fallback",
                disabled_log,
            )

    def test_corrupt_metal_digest_fails_closed(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            first, _, cache, _ = self.run_harness(root, route="observe-only")
            artifact = self.artifact(first["requestKey"])
            artifact["program"]["metalSourceSHA256"] = "0" * 64
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            rejected, _, _, rejected_log = self.run_harness(
                root, route="prefer-generic"
            )
            self.assertEqual(rejected["status"], "unavailable")
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")
            self.assertIn(
                "profile=ordinary-shader outcome=shared-backend-fallback "
                "reason=compiler-configuration-licensebundleunavailable", rejected_log
            )
            self.assertIn(f"request={first['requestKey']}", rejected_log)

    def test_artifact_color_fact_cannot_contradict_prepared_source(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            first, _, cache, _ = self.run_harness(root, route="observe-only")
            artifact = self.artifact(first["requestKey"], color_transfer="opaque")
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            rejected, _, _, rejected_log = self.run_harness(
                root, route="prefer-generic"
            )
            self.assertEqual(rejected["status"], "unavailable")
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")
            self.assertIn(
                "profile=ordinary-shader outcome=shared-backend-fallback "
                "reason=compiler-configuration-licensebundleunavailable",
                rejected_log,
            )

    def test_unknown_fragment_output_fact_fails_closed(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            first, _, cache, _ = self.run_harness(root, route="observe-only")
            artifact = self.artifact(first["requestKey"])
            artifact["program"]["fragmentOutputChannelUse"] = "forged"
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            rejected, _, _, _ = self.run_harness(root, route="prefer-generic")
            self.assertEqual(rejected["status"], "unavailable")
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")

    def test_valid_but_forged_fragment_output_fact_fails_closed(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            first, _, cache, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=UNPROVEN_FRAGMENT,
            )
            artifact = self.artifact(first["requestKey"])
            self.assertEqual(
                artifact["program"]["fragmentOutputChannelUse"],
                "redDefined",
            )
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            rejected, _, _, _ = self.run_harness(
                root,
                route="prefer-generic",
                fragment=UNPROVEN_FRAGMENT,
            )
            self.assertEqual(rejected["status"], "unavailable")
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")

    def test_generic_only_syntax_preserves_unproven_output_fact(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            first, _, cache, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=GENERIC_ONLY_FRAGMENT,
            )
            artifact = self.artifact(first["requestKey"])
            artifact["program"]["fragmentOutputChannelUse"] = "unproven"
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, _ = self.run_harness(
                root,
                route="prefer-generic",
                fragment=GENERIC_ONLY_FRAGMENT,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["backend"], "genericCompilerArtifact")
            self.assertEqual(accepted["colorTransfer"], "passthrough")

    def test_python_unproven_artifact_round_trips_for_unproven_source(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            first, _, cache, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=UNPROVEN_FRAGMENT,
            )
            artifact = self.python_artifact(
                first["requestKey"],
                fragment_source=UNPROVEN_FRAGMENT,
            )
            self.assertEqual(
                artifact["program"]["fragmentOutputChannelUse"], "unproven"
            )
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, _ = self.run_harness(
                root,
                route="prefer-generic",
                fragment=UNPROVEN_FRAGMENT,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["fragmentOutputChannelUse"], "unproven")

    def test_opaque_artifact_maps_to_opaque_program_contract(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            first, _, cache, _ = self.run_harness(
                root, route="observe-only", fragment=OPAQUE_FRAGMENT
            )
            artifact = self.artifact(first["requestKey"], color_transfer="opaque")
            artifact["program"]["staticLoopWork"] = 4
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, _ = self.run_harness(
                root, route="prefer-generic", fragment=OPAQUE_FRAGMENT
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["colorTransfer"], "opaque")

    def test_premultiplied_artifact_maps_to_program_contract(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            first, _, cache, _ = self.run_harness(
                root, route="observe-only", fragment=PREMULTIPLIED_FRAGMENT
            )
            artifact = self.artifact(
                first["requestKey"], color_transfer="premultiplied"
            )
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, _ = self.run_harness(
                root, route="prefer-generic", fragment=PREMULTIPLIED_FRAGMENT
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["colorTransfer"], "premultipliedAlpha")

    def test_source_independent_premultiplied_output_has_profile_local_product_authority(self):
        profile = "source-proven-independent-premultiplied-output"
        with tempfile.TemporaryDirectory(
            prefix="mwx-generic-artifact-test-"
        ) as directory:
            root = Path(directory)
            rejected, _, cache, rejected_log = self.run_harness(
                root,
                route=None,
                fragment=PREMULTIPLIED_FRAGMENT,
                source_independent_premultiplied_output=True,
            )
            self.assertEqual(rejected["status"], "unavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])
            self.assertEqual(rejected["routeProfile"], profile)
            self.assertEqual(rejected["routeState"], "generic-only")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=rejected",
                rejected_log,
            )

            artifact = self.artifact(
                rejected["requestKey"], color_transfer="premultiplied"
            )
            (cache / f"{rejected['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=PREMULTIPLIED_FRAGMENT,
                source_independent_premultiplied_output=True,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeProfile"], profile)
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )

            rolled_back, _, _, rollback_log = self.run_harness(
                root,
                route="disable-generic",
                fragment=PREMULTIPLIED_FRAGMENT,
                source_independent_premultiplied_output=True,
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertTrue(rolled_back["permitsBoundedFrontend"])
            self.assertEqual(rolled_back["routeProfile"], profile)
            self.assertIn(
                f"state=disable-generic profile={profile} "
                "outcome=fallback reason=route-disabled",
                rollback_log,
            )

    def test_source_independent_premultiplied_output_profile_rejects_broader_ownership(self):
        cases = [
            {},
            {"has_external_provider": True},
            {"graph_slots": (0,)},
            {"graph_input_slots": (0,)},
            {"produces_scalar_output": True},
        ]
        profile = "source-proven-independent-premultiplied-output"
        for facts in cases:
            with self.subTest(facts=facts), tempfile.TemporaryDirectory(
                prefix="mwx-generic-artifact-test-"
            ) as directory:
                result, _, _, log = self.run_harness(
                    Path(directory),
                    route=None,
                    fragment=PREMULTIPLIED_FRAGMENT,
                    source_independent_premultiplied_output=bool(facts),
                    **facts,
                )
                self.assertNotEqual(result["routeProfile"], profile)
                self.assertTrue(result["permitsBoundedFrontend"])
                self.assertIn(
                    "state=generic-only profile=ordinary-shader", log
                )

    def test_conditional_straight_union_has_profile_local_product_authority(self):
        profile = "source-proven-graph-input-conditional-straight-union"
        with tempfile.TemporaryDirectory(
            prefix="mwx-generic-artifact-test-"
        ) as directory:
            root = Path(directory)
            rejected, _, cache, rejected_log = self.run_harness(
                root,
                route=None,
                fragment=CONDITIONAL_STRAIGHT_UNION_FRAGMENT,
                graph_input_slots=(0,),
            )
            self.assertEqual(rejected["status"], "unavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])
            self.assertEqual(rejected["routeProfile"], profile)
            self.assertEqual(rejected["routeState"], "generic-only")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=rejected",
                rejected_log,
            )

            artifact = self.artifact(
                rejected["requestKey"], color_transfer="straight-alpha"
            )
            artifact["program"]["fragmentOutputChannelUse"] = "unproven"
            (cache / f"{rejected['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=CONDITIONAL_STRAIGHT_UNION_FRAGMENT,
                graph_input_slots=(0,),
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeProfile"], profile)
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )

            rolled_back, _, _, rollback_log = self.run_harness(
                root,
                route=None,
                profile_routes=f"{profile}=disable-generic",
                fragment=CONDITIONAL_STRAIGHT_UNION_FRAGMENT,
                graph_input_slots=(0,),
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertTrue(rolled_back["permitsBoundedFrontend"])
            self.assertEqual(rolled_back["routeProfile"], profile)
            self.assertEqual(rolled_back["fallbackOwner"], "bounded-frontend")
            self.assertIn(
                f"state=disable-generic profile={profile} "
                "outcome=fallback reason=route-disabled",
                rollback_log,
            )

    def test_conditional_straight_union_profile_is_source_derived_and_narrow(self):
        profile = "source-proven-graph-input-conditional-straight-union"
        renamed = CONDITIONAL_STRAIGHT_UNION_FRAGMENT.replace(
            "g_Shadow", "g_UnseenTint"
        ).replace("g_ScalarWeight", "g_UnseenWeight")
        cases = [
            (renamed, {"graph_input_slots": (0,)}, profile, False),
            (STRAIGHT_ALPHA_FRAGMENT, {"graph_input_slots": (0,)}, None, True),
            (
                CONDITIONAL_STRAIGHT_UNION_FRAGMENT,
                {"graph_input_slots": ()},
                None,
                True,
            ),
            (
                CONDITIONAL_STRAIGHT_UNION_FRAGMENT,
                {"graph_input_slots": (0, 1)},
                None,
                True,
            ),
            (
                CONDITIONAL_STRAIGHT_UNION_FRAGMENT,
                {"graph_input_slots": (0,), "graph_slots": (1,)},
                None,
                True,
            ),
            (
                CONDITIONAL_STRAIGHT_UNION_FRAGMENT,
                {"graph_input_slots": (0,), "has_external_provider": True},
                None,
                True,
            ),
        ]
        for fragment, facts, expected_profile, permits_bounded in cases:
            with self.subTest(
                expected_profile=expected_profile, facts=facts
            ), tempfile.TemporaryDirectory(
                prefix="mwx-generic-artifact-test-"
            ) as directory:
                result, _, _, log = self.run_harness(
                    Path(directory),
                    route=None,
                    fragment=fragment,
                    **facts,
                )
                if expected_profile is not None:
                    self.assertEqual(result["routeProfile"], expected_profile)
                    self.assertFalse(result["permitsBoundedFrontend"])
                    self.assertIn("state=generic-only", log)
                else:
                    self.assertNotEqual(result["routeProfile"], profile)
                    self.assertEqual(
                        result["permitsBoundedFrontend"], permits_bounded
                    )
                    if result["routeProfile"] == "ordinary-shader":
                        self.assertIn(
                            "state=generic-only profile=ordinary-shader", log
                        )
                    else:
                        self.assertEqual(
                            result["routeProfile"],
                            "source-proven-graph-input-straight-alpha",
                        )
                        self.assertIn(
                            "state=generic-only profile="
                            "source-proven-graph-input-straight-alpha",
                            log,
                        )

    def test_straight_alpha_artifact_maps_color_source_slot(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            first, _, cache, _ = self.run_harness(
                root, route="observe-only", fragment=STRAIGHT_ALPHA_FRAGMENT
            )
            artifact = self.artifact(
                first["requestKey"], color_transfer="straight-alpha"
            )
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, _ = self.run_harness(
                root, route="prefer-generic", fragment=STRAIGHT_ALPHA_FRAGMENT
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["colorTransfer"], "straightAlpha")

    def test_audio_stage_uniform_mutable_straight_alpha_has_narrow_product_authority(
        self,
    ):
        profile = (
            "source-proven-graph-input-audio-stage-uniform-straight-alpha-"
            "no-auxiliary"
        )
        facts = {
            "graph_input_slots": (0,),
            "has_only_graph_input_sampler": True,
        }
        with tempfile.TemporaryDirectory(
            prefix="mwx-generic-artifact-test-"
        ) as directory:
            root = Path(directory)
            rejected, _, cache, rejected_log = self.run_harness(
                root,
                route=None,
                fragment=AUDIO_STAGE_UNIFORM_MUTABLE_STRAIGHT_ALPHA_FRAGMENT,
                **facts,
            )
            self.assertEqual(rejected["status"], "unavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])
            self.assertEqual(rejected["routeProfile"], profile)
            self.assertEqual(rejected["routeState"], "generic-only")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=rejected",
                rejected_log,
            )

            artifact = self.artifact(
                rejected["requestKey"], color_transfer="straight-alpha"
            )
            (cache / f"{rejected['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=AUDIO_STAGE_UNIFORM_MUTABLE_STRAIGHT_ALPHA_FRAGMENT,
                **facts,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeProfile"], profile)
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )

            rolled_back, _, _, rollback_log = self.run_harness(
                root,
                route=None,
                profile_routes=f"{profile}=disable-generic",
                fragment=AUDIO_STAGE_UNIFORM_MUTABLE_STRAIGHT_ALPHA_FRAGMENT,
                **facts,
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertTrue(rolled_back["permitsBoundedFrontend"])
            self.assertEqual(rolled_back["fallbackOwner"], "bounded-frontend")
            self.assertIn(
                f"state=disable-generic profile={profile} "
                "outcome=fallback reason=route-disabled",
                rollback_log,
            )

    def test_audio_stage_uniform_mutable_straight_alpha_profile_is_structurally_narrow(
        self,
    ):
        profile = (
            "source-proven-graph-input-audio-stage-uniform-straight-alpha-"
            "no-auxiliary"
        )
        without_right = AUDIO_STAGE_UNIFORM_MUTABLE_STRAIGHT_ALPHA_FRAGMENT.replace(
            "uniform float g_AudioSpectrum64Right[64];\n", ""
        ).replace(" + g_AudioSpectrum64Right[bin]", "")
        cases = [
            (without_right, {"graph_input_slots": (0,), "has_only_graph_input_sampler": True}),
            (
                AUDIO_STAGE_UNIFORM_MUTABLE_STRAIGHT_ALPHA_FRAGMENT,
                {"graph_input_slots": (0,)},
            ),
            (
                AUDIO_STAGE_UNIFORM_MUTABLE_STRAIGHT_ALPHA_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                    "has_external_provider": True,
                },
            ),
            (
                AUDIO_STAGE_UNIFORM_MUTABLE_STRAIGHT_ALPHA_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "graph_slots": (1,),
                    "has_only_graph_input_sampler": True,
                },
            ),
        ]
        for fragment, facts in cases:
            with self.subTest(facts=facts), tempfile.TemporaryDirectory(
                prefix="mwx-generic-artifact-test-"
            ) as directory:
                result, _, _, log = self.run_harness(
                    Path(directory), route=None, fragment=fragment, **facts
                )
                self.assertNotEqual(result["routeProfile"], profile)
                self.assertTrue(result["permitsBoundedFrontend"])
                if result["routeProfile"] == "ordinary-shader":
                    self.assertIn(
                        "state=generic-only profile=ordinary-shader", log
                    )
                else:
                    self.assertEqual(
                        result["routeProfile"],
                        "source-proven-graph-input-straight-alpha",
                    )
                    self.assertIn(
                        "state=generic-only profile="
                        "source-proven-graph-input-straight-alpha",
                        log,
                    )

    def test_audio_stage_uniform_straight_alpha_without_varying_mutation_has_narrow_product_authority(
        self,
    ):
        profile = (
            "source-proven-graph-input-audio-stage-uniform-straight-alpha-"
            "no-auxiliary"
        )
        fragment = AUDIO_STAGE_UNIFORM_MUTABLE_STRAIGHT_ALPHA_FRAGMENT.replace(
            "    v_TexCoord.y = 1.0 - v_TexCoord.y;\n", ""
        )
        facts = {
            "graph_input_slots": (0,),
            "has_only_graph_input_sampler": True,
        }
        with tempfile.TemporaryDirectory(
            prefix="mwx-generic-artifact-test-"
        ) as directory:
            root = Path(directory)
            observed, _, cache, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=fragment,
                **facts,
            )
            self.assertEqual(observed["routeProfile"], profile)
            artifact = self.artifact(
                observed["requestKey"], color_transfer="straight-alpha"
            )
            (cache / f"{observed['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=fragment,
                **facts,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeProfile"], profile)
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )

    def test_stage_uniform_static_auxiliary_straight_alpha_preserving_has_narrow_product_authority(
        self,
    ):
        profile = (
            "source-proven-graph-input-typed-data-rgb-filter"
        )
        facts = {
            "graph_input_slots": (0,),
            "active_slots": (0, 1),
            "typed_static_data_auxiliary_slots": (1,),
        }
        with tempfile.TemporaryDirectory(
            prefix="mwx-generic-artifact-test-"
        ) as directory:
            root = Path(directory)
            observed, _, cache, observed_log = self.run_harness(
                root,
                route="observe-only",
                fragment=STATIC_AUXILIARY_STAGE_UNIFORM_STRAIGHT_PRESERVING_FRAGMENT,
                **facts,
            )
            self.assertEqual(observed["routeProfile"], profile)
            self.assertFalse(observed["permitsBoundedFrontend"])
            self.assertIn(f"profile={profile} outcome=observed", observed_log)

            artifact = self.artifact(
                observed["requestKey"],
                color_transfer="straight-alpha-preserving",
                auxiliary_channel_uses={1: "redOnly"},
            )
            artifact_path = cache / f"{observed['requestKey']}.json"
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=STATIC_AUXILIARY_STAGE_UNIFORM_STRAIGHT_PRESERVING_FRAGMENT,
                **facts,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )

            artifact["program"]["metalSourceSHA256"] = "0" * 64
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            rejected, _, _, rejected_log = self.run_harness(
                root,
                route=None,
                fragment=STATIC_AUXILIARY_STAGE_UNIFORM_STRAIGHT_PRESERVING_FRAGMENT,
                **facts,
            )
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])
            self.assertIn(
                f"state=generic-only profile={profile} outcome=rejected",
                rejected_log,
            )

            rolled_back, _, _, rollback_log = self.run_harness(
                root,
                route=None,
                profile_routes=f"{profile}=disable-generic",
                fragment=STATIC_AUXILIARY_STAGE_UNIFORM_STRAIGHT_PRESERVING_FRAGMENT,
                **facts,
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertFalse(rolled_back["permitsBoundedFrontend"])
            self.assertIn(
                f"state=disable-generic profile={profile} outcome=fallback",
                rollback_log,
            )

        negative_facts = [
            {"graph_input_slots": (0,), "active_slots": (0, 1)},
            {
                "graph_input_slots": (0,),
                "active_slots": (0, 1),
                "typed_static_data_auxiliary_slots": (2,),
            },
            {
                "graph_input_slots": (0,),
                "active_slots": (0, 1),
                "typed_static_data_auxiliary_slots": (1,),
                "has_external_provider": True,
            },
            {
                "graph_input_slots": (0,),
                "graph_slots": (2,),
                "active_slots": (0, 1),
                "typed_static_data_auxiliary_slots": (1,),
            },
        ]
        for invalid_facts in negative_facts:
            with self.subTest(facts=invalid_facts), tempfile.TemporaryDirectory(
                prefix="mwx-generic-artifact-test-"
            ) as directory:
                result, _, _, _ = self.run_harness(
                    Path(directory),
                    route=None,
                    fragment=STATIC_AUXILIARY_STAGE_UNIFORM_STRAIGHT_PRESERVING_FRAGMENT,
                    **invalid_facts,
                )
                self.assertNotEqual(result["routeProfile"], profile)

    def test_interpolated_color_artifact_requires_sorted_bound_slots(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            first, _, cache, _ = self.run_harness(
                root, route="observe-only", fragment=INTERPOLATED_FRAGMENT
            )
            artifact = self.artifact(
                first["requestKey"],
                color_transfer="interpolated-color",
                auxiliary_channel_use="unproven",
            )
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, accepted_log = self.run_harness(
                root, route="prefer-generic", fragment=INTERPOLATED_FRAGMENT
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["colorTransfer"], "interpolatedColor")
            self.assertIn(
                "state=generic-only "
                "profile=source-proven-scalar-color-interpolation "
                "outcome=accepted",
                accepted_log,
            )

            artifact["program"]["colorTransfer"]["slots"] = [1, 0]
            (cache / f"{first['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            rejected, _, _, rejected_log = self.run_harness(
                root, route="prefer-generic", fragment=INTERPOLATED_FRAGMENT
            )
            self.assertEqual(rejected["status"], "unavailable")
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])
            self.assertIn(
                "state=generic-only "
                "profile=source-proven-scalar-color-interpolation "
                "outcome=rejected reason=compiler-configuration-licensebundleunavailable",
                rejected_log,
            )

    def test_interpolated_profile_revokes_bounded_owner_until_explicit_rollback(
        self,
    ):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            rejected, _, _, rejected_log = self.run_harness(
                root, route=None, fragment=INTERPOLATED_FRAGMENT
            )
            self.assertEqual(rejected["status"], "unavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])
            self.assertIn("state=generic-only", rejected_log)
            self.assertIn(
                "profile=source-proven-scalar-color-interpolation",
                rejected_log,
            )
            self.assertIn("outcome=rejected", rejected_log)

            observed, _, _, _ = self.run_harness(
                root, route="observe-only", fragment=INTERPOLATED_FRAGMENT
            )
            self.assertEqual(observed["code"], "route-observe-only")
            self.assertFalse(observed["permitsBoundedFrontend"])

            invalid, _, _, _ = self.run_harness(
                root, route="unknown-route", fragment=INTERPOLATED_FRAGMENT
            )
            self.assertEqual(invalid["code"], "route-invalid")
            self.assertFalse(invalid["permitsBoundedFrontend"])

            rolled_back, _, _, rollback_log = self.run_harness(
                root, route="disable-generic", fragment=INTERPOLATED_FRAGMENT
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertTrue(rolled_back["permitsBoundedFrontend"])
            self.assertIn(
                "state=disable-generic "
                "profile=source-proven-scalar-color-interpolation "
                "outcome=fallback reason=route-disabled",
                rollback_log,
            )

    def test_provider_backed_interpolation_uses_shared_product_owner(self):
        with tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
            root = Path(directory)
            profile = "provider-backed-scalar-color-interpolation"
            unavailable, _, cache, log = self.run_harness(
                root,
                route=None,
                fragment=INTERPOLATED_FRAGMENT,
                has_external_provider=True,
            )
            self.assertEqual(unavailable["status"], "unavailable")
            self.assertTrue(unavailable["permitsBoundedFrontend"])
            self.assertIn(
                f"state=generic-only profile={profile} "
                "outcome=shared-backend-fallback",
                log,
            )
            self.assertIn("reason=compiler-configuration-", log)

            artifact = self.artifact(
                unavailable["requestKey"],
                color_transfer="interpolated-color",
                auxiliary_channel_use="unproven",
            )
            artifact_path = cache / f"{unavailable['requestKey']}.json"
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=INTERPOLATED_FRAGMENT,
                has_external_provider=True,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["backend"], "genericCompilerArtifact")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )

            legacy_disabled, _, _, legacy_log = self.run_harness(
                root,
                route="disable-generic",
                fragment=INTERPOLATED_FRAGMENT,
                has_external_provider=True,
            )
            self.assertEqual(legacy_disabled["status"], "accepted")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                legacy_log,
            )

            artifact["program"]["metalSourceSHA256"] = "0" * 64
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            fallback, _, _, fallback_log = self.run_harness(
                root,
                route=None,
                fragment=INTERPOLATED_FRAGMENT,
                has_external_provider=True,
            )
            self.assertEqual(fallback["code"], "compiler-configuration-licensebundleunavailable")
            self.assertTrue(fallback["permitsBoundedFrontend"])
            self.assertIn(
                f"state=generic-only profile={profile} "
                "outcome=shared-backend-fallback "
                "reason=compiler-configuration-licensebundleunavailable",
                fallback_log,
            )

            rolled_back, _, _, rollback_log = self.run_harness(
                root,
                route=None,
                profile_routes=f"{profile}=disable-generic",
                fragment=INTERPOLATED_FRAGMENT,
                has_external_provider=True,
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertTrue(rolled_back["permitsBoundedFrontend"])
            self.assertIn(
                f"state=disable-generic profile={profile} "
                "outcome=fallback reason=route-disabled",
                rollback_log,
            )

    def test_profile_local_route_rollback_does_not_disable_other_profiles(self):
        profile_routes = "source-proven-opaque-scalar-output=disable-generic"
        with tempfile.TemporaryDirectory(
            prefix="mwx-generic-artifact-test-"
        ) as directory:
            root = Path(directory)
            rolled_back, _, _, rollback_log = self.run_harness(
                root,
                route=None,
                profile_routes=profile_routes,
                fragment=OPAQUE_FRAGMENT,
                produces_scalar_output=True,
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertTrue(rolled_back["permitsBoundedFrontend"])
            self.assertEqual(
                rolled_back["routeProfile"],
                "source-proven-opaque-scalar-output",
            )
            self.assertEqual(rolled_back["routeState"], "disable-generic")
            self.assertEqual(rolled_back["fallbackOwner"], "bounded-frontend")
            self.assertIn(
                "state=disable-generic "
                "profile=source-proven-opaque-scalar-output",
                rollback_log,
            )

            still_generic, _, _, generic_log = self.run_harness(
                root,
                route=None,
                profile_routes=profile_routes,
                fragment=STAGE_UNIFORM_PASSTHROUGH_FRAGMENT,
                graph_input_slots=(0,),
            )
            self.assertEqual(still_generic["status"], "unavailable")
            self.assertFalse(still_generic["permitsBoundedFrontend"])
            self.assertNotEqual(still_generic["code"], "route-disabled")
            self.assertEqual(
                still_generic["routeProfile"],
                "source-proven-graph-input-stage-uniform-passthrough",
            )
            self.assertEqual(still_generic["routeState"], "generic-only")
            self.assertIn(
                "state=generic-only "
                "profile=source-proven-graph-input-stage-uniform-passthrough",
                generic_log,
            )

    def test_profile_local_prefer_generic_cannot_downgrade_generic_only(self):
        with tempfile.TemporaryDirectory(
            prefix="mwx-generic-artifact-test-"
        ) as directory:
            result, _, _, log = self.run_harness(
                Path(directory),
                route=None,
                profile_routes=(
                    "source-proven-opaque-scalar-output=prefer-generic"
                ),
                fragment=OPAQUE_FRAGMENT,
                produces_scalar_output=True,
            )
            self.assertEqual(result["code"], "route-invalid")
            self.assertFalse(result["permitsBoundedFrontend"])
            self.assertIn(
                "route-invalid profile=source-proven-opaque-scalar-output",
                log,
            )

    def test_profile_local_route_rejects_invalid_or_unauthorized_mapping(self):
        cases = [
            (
                "source-proven-opaque-scalar-output=not-a-route",
                OPAQUE_FRAGMENT,
                {"produces_scalar_output": True},
                False,
            ),
            (
                "source-proven-opaque-scalar-output=disable-generic,"
                "source-proven-opaque-scalar-output=prefer-generic",
                OPAQUE_FRAGMENT,
                {"produces_scalar_output": True},
                False,
            ),
        ]
        for profile_routes, fragment, facts, permits_bounded in cases:
            with self.subTest(profile_routes=profile_routes), tempfile.TemporaryDirectory(
                prefix="mwx-generic-artifact-test-"
            ) as directory:
                result, _, _, invalid_log = self.run_harness(
                    Path(directory),
                    route=None,
                    profile_routes=profile_routes,
                    fragment=fragment,
                    **facts,
                )
                self.assertEqual(result["code"], "route-invalid")
                self.assertEqual(result["permitsBoundedFrontend"], permits_bounded)
                self.assertIn("route-invalid profile=", invalid_log)
                self.assertIn("reason=route-configuration-invalid", invalid_log)

    def test_profile_registry_isolated_from_legacy_global_route(self):
        with tempfile.TemporaryDirectory(
            prefix="mwx-generic-artifact-test-"
        ) as directory:
            result, _, _, log = self.run_harness(
                Path(directory),
                route="disable-generic",
                profile_routes=(
                    "source-proven-graph-input-stage-uniform-passthrough="
                    "disable-generic"
                ),
                fragment=FRAGMENT,
            )
            self.assertNotEqual(result["code"], "route-disabled")
            self.assertIn(
                "state=generic-only profile=ordinary-shader",
                log,
            )

            rollback, _, _, rollback_log = self.run_harness(
                Path(directory),
                route=None,
                profile_routes="ordinary-shader=disable-generic",
                fragment=FRAGMENT,
            )
            self.assertEqual(rollback["code"], "route-disabled")
            self.assertTrue(rollback["permitsBoundedFrontend"])
            self.assertIn(
                "state=disable-generic profile=ordinary-shader "
                "outcome=fallback reason=route-disabled",
                rollback_log,
            )

    def test_profile_routes_preserve_only_evidenced_owner_authority(self):
        cases = [
            (
                PREMULTIPLIED_FRAGMENT,
                {"source_independent_premultiplied_output": True},
                "source-proven-independent-premultiplied-output",
            ),
            (
                GRAPH_INPUT_COLOR_BLEND_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "color_blend_source_slot": 0,
                },
                "source-proven-graph-input-color-blend",
            ),
            (
                ALPHA_ATTENUATION_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "alpha_attenuation_source_slot": 0,
                },
                "source-proven-graph-input-alpha-attenuation",
            ),
            (
                SINGLE_SAMPLER_ALPHA_MUTATION_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                },
                "source-proven-graph-input-single-sampler-alpha-mutation",
            ),
            (
                SAME_SLOT_CHANNEL_RECONSTRUCTION_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                },
                "source-proven-graph-input-same-slot-channel-reconstruction",
            ),
            (
                FILM_GRAIN_STOCK_FRAGMENT,
                {"graph_input_slots": (0,)},
                "source-proven-graph-input-auxiliary-rgb-blend-alpha-preserving",
            ),
            (
                AUXILIARY_RGB_GREYSCALE_PROCESSED_FRAGMENT,
                {"graph_input_slots": (0,)},
                "source-proven-graph-input-auxiliary-rgb-blend-alpha-preserving",
            ),
            (
                AUXILIARY_RGB_MIX_RENAMED_FRAGMENT,
                {"graph_input_slots": (0,)},
                "source-proven-graph-input-auxiliary-rgb-blend-alpha-preserving",
            ),
            (
                STAGE_UNIFORM_PASSTHROUGH_FRAGMENT,
                {"graph_input_slots": (0,)},
                "source-proven-graph-input-stage-uniform-passthrough",
            ),
            (
                STAGE_UNIFORM_STRAIGHT_PRESERVING_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_defaulted_opacity_mask": True,
                },
                "source-proven-graph-input-stage-uniform-straight-alpha-preserving",
            ),
            (
                STAGE_UNIFORM_NO_AUX_STRAIGHT_PRESERVING_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                },
                "source-proven-graph-input-stage-uniform-straight-alpha-preserving-no-auxiliary",
            ),
            (
                FRAGMENT,
                {"graph_slots": (0,)},
                "source-proven-graph-target-passthrough",
            ),
            (
                OPAQUE_FRAGMENT,
                {"produces_scalar_output": True},
                "source-proven-opaque-scalar-output",
            ),
            (
                STRAIGHT_PRESERVING_R8_FRAGMENT,
                {"r8_slots": (1,)},
                "source-proven-straight-alpha-r8-signal",
            ),
        ]
        for fragment, facts, profile in cases:
            shared_backend = profile in {
                "source-proven-graph-input-stage-uniform-straight-alpha-preserving",
                "source-proven-graph-input-stage-uniform-straight-alpha-preserving-no-auxiliary",
            }
            with self.subTest(profile=profile), tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
                root = Path(directory)
                rejected, _, _, rejected_log = self.run_harness(
                    root, route="prefer-generic", fragment=fragment, **facts
                )
                self.assertEqual(rejected["status"], "unavailable")
                self.assertEqual(rejected["permitsBoundedFrontend"], shared_backend)
                self.assertIn(f"state=generic-only profile={profile}", rejected_log)
                self.assertIn("outcome=shared-backend-fallback" if shared_backend else "outcome=rejected",
                              rejected_log)

                observed, _, _, _ = self.run_harness(
                    root, route="observe-only", fragment=fragment, **facts
                )
                self.assertEqual(observed["code"], "route-observe-only")
                self.assertFalse(observed["permitsBoundedFrontend"])

                invalid, _, _, _ = self.run_harness(
                    root, route="unknown-route", fragment=fragment, **facts
                )
                self.assertEqual(invalid["code"], "route-invalid")
                self.assertFalse(invalid["permitsBoundedFrontend"])

                rolled_back, _, _, rollback_log = self.run_harness(
                    root, route="disable-generic", fragment=fragment, **facts
                )
                self.assertEqual(rolled_back["code"], "route-disabled")
                self.assertTrue(rolled_back["permitsBoundedFrontend"])
                self.assertIn(
                    f"state=disable-generic profile={profile} "
                    "outcome=fallback reason=route-disabled",
                    rollback_log,
                )

        generic_only_graph_input_cases = [
            (
                STRAIGHT_ALPHA_FRAGMENT,
                {"graph_input_slots": (0,)},
                "source-proven-graph-input-straight-alpha",
            ),
            (
                CHANNEL_RECONSTRUCTION_FRAGMENT,
                {"graph_input_slots": (0,)},
                "source-proven-graph-input-straight-alpha-preserving",
            ),
            (
                STAGE_UNIFORM_STRAIGHT_PRESERVING_FRAGMENT,
                {"graph_input_slots": (0,)},
                "source-proven-graph-input-straight-alpha-preserving",
            ),
        ]
        for fragment, facts, profile in generic_only_graph_input_cases:
            with self.subTest(profile=profile), tempfile.TemporaryDirectory(
                prefix="mwx-generic-artifact-test-"
            ) as directory:
                root = Path(directory)
                unavailable, _, _, fallback_log = self.run_harness(
                    root, route=None, fragment=fragment, **facts
                )
                self.assertEqual(unavailable["status"], "unavailable")
                self.assertTrue(unavailable["permitsBoundedFrontend"])
                self.assertIn(
                    f"state=generic-only profile={profile} "
                    "outcome=shared-backend-fallback",
                    fallback_log,
                )
                self.assertIn("reason=compiler-configuration-", fallback_log)
                self.assertIn("count=1", fallback_log)

                observed, _, _, _ = self.run_harness(
                    root,
                    route=None,
                    profile_routes=f"{profile}=observe-only",
                    fragment=fragment,
                    **facts,
                )
                self.assertEqual(observed["code"], "route-invalid")
                self.assertFalse(observed["permitsBoundedFrontend"])

                invalid, _, _, _ = self.run_harness(
                    root,
                    route=None,
                    profile_routes=f"{profile}=unknown-route",
                    fragment=fragment,
                    **facts,
                )
                self.assertEqual(invalid["code"], "route-invalid")
                self.assertFalse(invalid["permitsBoundedFrontend"])

                legacy_disabled, _, _, legacy_disabled_log = self.run_harness(
                    root, route="disable-generic", fragment=fragment, **facts
                )
                self.assertNotEqual(legacy_disabled["code"], "route-disabled")
                self.assertTrue(legacy_disabled["permitsBoundedFrontend"])
                self.assertIn(
                    f"state=generic-only profile={profile} "
                    "outcome=shared-backend-fallback",
                    legacy_disabled_log,
                )

                rolled_back, _, _, rollback_log = self.run_harness(
                    root,
                    route=None,
                    profile_routes=f"{profile}=disable-generic",
                    fragment=fragment,
                    **facts,
                )
                self.assertEqual(rolled_back["code"], "route-disabled")
                self.assertTrue(rolled_back["permitsBoundedFrontend"])
                self.assertIn(
                    f"state=disable-generic profile={profile} "
                    "outcome=fallback reason=route-disabled",
                    rollback_log,
                )

        with tempfile.TemporaryDirectory(
            prefix="mwx-generic-artifact-test-"
        ) as directory:
            ordinary, _, _, ordinary_log = self.run_harness(
                Path(directory),
                route="prefer-generic",
                fragment=STRAIGHT_PRESERVING_R8_FRAGMENT,
            )
            self.assertTrue(ordinary["permitsBoundedFrontend"])
            self.assertIn(
                "state=generic-only profile=ordinary-shader "
                "outcome=shared-backend-fallback",
                ordinary_log,
            )

        for fragment, facts in (
            (FRAGMENT, {"graph_slots": (1,)}),
            (FRAGMENT, {"graph_slots": (0,), "has_external_provider": True}),
            (FRAGMENT, {"graph_input_slots": (0,)}),
            (
                STAGE_UNIFORM_PASSTHROUGH_FRAGMENT,
                {"graph_input_slots": (1,)},
            ),
            (
                STAGE_UNIFORM_PASSTHROUGH_FRAGMENT,
                {"graph_input_slots": (0,), "has_external_provider": True},
            ),
            (STRAIGHT_ALPHA_FRAGMENT, {"graph_input_slots": (1,)}),
            (
                STRAIGHT_ALPHA_FRAGMENT,
                {"graph_input_slots": (0,), "has_external_provider": True},
            ),
            (
                CHANNEL_RECONSTRUCTION_FRAGMENT,
                {"graph_input_slots": (1,)},
            ),
            (
                CHANNEL_RECONSTRUCTION_FRAGMENT,
                {"graph_input_slots": (0,), "has_external_provider": True},
            ),
            (
                GRAPH_INPUT_COLOR_BLEND_FRAGMENT,
                {
                    "graph_input_slots": (1,),
                    "color_blend_source_slot": 0,
                },
            ),
            (
                GRAPH_INPUT_COLOR_BLEND_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "color_blend_source_slot": 0,
                    "has_external_provider": True,
                },
            ),
        ):
            with self.subTest(facts=facts), tempfile.TemporaryDirectory(
                prefix="mwx-generic-artifact-test-"
            ) as directory:
                ordinary, _, _, ordinary_log = self.run_harness(
                    Path(directory), route="prefer-generic", fragment=fragment,
                    **facts,
                )
                self.assertTrue(ordinary["permitsBoundedFrontend"])
                self.assertIn(
                    "state=generic-only profile=ordinary-shader "
                    "outcome=shared-backend-fallback",
                    ordinary_log,
                )

    def test_conditional_generated_rgb_uses_narrow_generic_only_route(self):
        profile = (
            "source-proven-graph-input-conditional-generated-rgb-preserved-alpha"
        )
        facts = {
            "graph_input_slots": (2,),
            "active_slots": (0, 1, 2),
        }
        with tempfile.TemporaryDirectory(
            prefix="mwx-conditional-generated-rgb-route-test-"
        ) as directory:
            root = Path(directory)
            observed, _, cache, observed_log = self.run_harness(
                root,
                route="disable-generic",
                fragment=CONDITIONAL_GENERATED_RGB_FRAGMENT,
                **facts,
            )
            self.assertEqual(observed["routeProfile"], profile)
            self.assertEqual(observed["routeState"], "generic-only")
            self.assertNotEqual(observed["code"], "route-disabled")
            self.assertFalse(observed["permitsBoundedFrontend"])
            self.assertIn(
                f"state=generic-only profile={profile} outcome=rejected",
                observed_log,
            )

            artifact = self.artifact(
                observed["requestKey"],
                color_transfer="straight-alpha-preserving",
                auxiliary_channel_uses={
                    1: "redOnly",
                    2: "unproven",
                },
            )
            artifact["program"]["colorTransfer"]["slot"] = 2
            artifact_path = cache / f"{observed['requestKey']}.json"
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=CONDITIONAL_GENERATED_RGB_FRAGMENT,
                **facts,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["backend"], "genericCompilerArtifact")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )

            artifact["program"]["metalSourceSHA256"] = "0" * 64
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            rejected, _, _, rejected_log = self.run_harness(
                root,
                route=None,
                fragment=CONDITIONAL_GENERATED_RGB_FRAGMENT,
                **facts,
            )
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])
            self.assertIn(
                f"state=generic-only profile={profile} outcome=rejected "
                "reason=compiler-configuration-licensebundleunavailable",
                rejected_log,
            )

            rolled_back, _, _, rollback_log = self.run_harness(
                root,
                route=None,
                profile_routes=f"{profile}=disable-generic",
                fragment=CONDITIONAL_GENERATED_RGB_FRAGMENT,
                **facts,
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertTrue(rolled_back["permitsBoundedFrontend"])
            self.assertIn(
                f"state=disable-generic profile={profile} outcome=fallback "
                "reason=route-disabled",
                rollback_log,
            )

    def test_conditional_generated_rgb_profile_stays_source_and_slot_exact(self):
        profile = (
            "source-proven-graph-input-conditional-generated-rgb-preserved-alpha"
        )
        renamed = CONDITIONAL_GENERATED_RGB_FRAGMENT.replace(
            "vec4 base = texSample2D", "vec4 alphaCarrier = texSample2D"
        ).replace(
            "vec3 color = base.rgb;", "vec3 generated = alphaCarrier.rgb;"
        ).replace(
            "color = texSample2D", "generated = texSample2D"
        ).replace(
            "color += texSample2D", "generated += texSample2D"
        ).replace(
            "color *= 0.4 * g_Tint;", "generated *= 0.4 * g_Tint;"
        ).replace(
            "color.rgb = ApplyBlending(0, base.rgb, color, mask);",
            "generated.rgb = ApplyBlending("
            "0, alphaCarrier.rgb, generated, mask);",
        ).replace(
            "vec4(color, base.a)", "vec4(generated, alphaCarrier.a)"
        )
        additional_generated_slot = renamed.replace(
            "uniform sampler2D g_Texture2;",
            "uniform sampler2D g_Texture2;\nuniform sampler2D g_Texture3;",
        ).replace(
            "generated *= 0.4 * g_Tint;",
            "generated += texSample2D(g_Texture3, v_TexCoord).rgb;\n"
            "        generated *= 0.4 * g_Tint;",
        )
        positives = [
            (renamed, (0, 1, 2), {}),
            (additional_generated_slot, (0, 1, 2, 3), {}),
            (
                renamed,
                (0, 1, 2),
                {
                    "has_external_provider": True,
                    "premultiplied_color_auxiliary_slots": (0,),
                },
            ),
        ]
        for fragment, active_slots, extra_facts in positives:
            with self.subTest(active_slots=active_slots), tempfile.TemporaryDirectory(
                prefix="mwx-conditional-generated-rgb-unseen-test-"
            ) as directory:
                result, requests, _, log = self.run_harness(
                    Path(directory),
                    route=None,
                    fragment=fragment,
                    graph_input_slots=(2,),
                    active_slots=active_slots,
                    **extra_facts,
                )
                self.assertEqual(result["routeProfile"], profile)
                self.assertIn(f"profile={profile}", log)
                if extra_facts:
                    request = json.loads(next(requests.glob("*.json")).read_text())
                    self.assertEqual(
                        request["premultipliedColorInputSlots"], [0]
                    )
                    self.assertEqual(
                        request["expectedColorTransfer"],
                        {"kind": "straight-alpha-preserving", "slot": 2},
                    )

        negatives = [
            (
                CONDITIONAL_GENERATED_RGB_FRAGMENT.replace(
                    "vec4(color, base.a)", "vec4(color, 1.0)"
                ),
                {"graph_input_slots": (2,), "active_slots": (0, 1, 2)},
            ),
            (
                CONDITIONAL_GENERATED_RGB_FRAGMENT,
                {"graph_input_slots": (2,), "active_slots": (0, 2)},
            ),
            (
                CONDITIONAL_GENERATED_RGB_FRAGMENT,
                {"graph_input_slots": (0,), "active_slots": (0, 1, 2)},
            ),
            (
                CONDITIONAL_GENERATED_RGB_FRAGMENT,
                {
                    "graph_input_slots": (2,),
                    "active_slots": (0, 1, 2),
                    "has_external_provider": True,
                },
            ),
        ]
        for fragment, facts in negatives:
            with self.subTest(facts=facts), tempfile.TemporaryDirectory(
                prefix="mwx-conditional-generated-rgb-negative-test-"
            ) as directory:
                result, _, _, log = self.run_harness(
                    Path(directory),
                    route=None,
                    fragment=fragment,
                    **facts,
                )
                self.assertNotEqual(result["routeProfile"], profile)
                self.assertNotIn(f"profile={profile}", log)

    def test_narrow_alpha_and_channel_profiles_reject_unproven_shapes(self):
        cases = [
            (
                SINGLE_SAMPLER_ALPHA_MUTATION_FRAGMENT,
                {"graph_input_slots": (0,)},
                "source-proven-graph-input-single-sampler-alpha-mutation",
            ),
            (
                SINGLE_SAMPLER_ALPHA_MUTATION_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                    "has_external_provider": True,
                },
                "source-proven-graph-input-single-sampler-alpha-mutation",
            ),
            (
                SINGLE_SAMPLER_ALPHA_MUTATION_FRAGMENT,
                {
                    "graph_input_slots": (1,),
                    "has_only_graph_input_sampler": True,
                },
                "source-proven-graph-input-single-sampler-alpha-mutation",
            ),
            (
                SINGLE_SAMPLER_ALPHA_MUTATION_CONTROL_FLOW_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                },
                "source-proven-graph-input-single-sampler-alpha-mutation",
            ),
            (
                SAME_SLOT_CHANNEL_RECONSTRUCTION_WRONG_SLOT_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                },
                "source-proven-graph-input-same-slot-channel-reconstruction",
            ),
            (
                SAME_SLOT_CHANNEL_RECONSTRUCTION_ALPHA_WRITE_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                },
                "source-proven-graph-input-same-slot-channel-reconstruction",
            ),
            (
                SAME_SLOT_CHANNEL_RECONSTRUCTION_EXTRA_SAMPLE_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                },
                "source-proven-graph-input-same-slot-channel-reconstruction",
            ),
            (
                SAME_SLOT_CHANNEL_RECONSTRUCTION_CONTROL_FLOW_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                },
                "source-proven-graph-input-same-slot-channel-reconstruction",
            ),
        ]
        for fragment, facts, rejected_profile in cases:
            with self.subTest(fragment=fragment[:80]), tempfile.TemporaryDirectory(
                prefix="mwx-generic-artifact-test-"
            ) as directory:
                result, _, _, log = self.run_harness(
                    Path(directory),
                    route="prefer-generic",
                    fragment=fragment,
                    **facts,
                )
                self.assertTrue(result["permitsBoundedFrontend"])
                self.assertNotIn(f"profile={rejected_profile}", log)

    def test_migrated_profiles_accept_generic_artifacts_and_fail_closed(self):
        cases = [
            (
                GRAPH_INPUT_COLOR_BLEND_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "color_blend_source_slot": 0,
                },
                "straight-alpha-preserving",
                "source-proven-graph-input-color-blend",
                False,
            ),
            (
                ALPHA_ATTENUATION_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "alpha_attenuation_source_slot": 0,
                },
                "straight-alpha",
                "source-proven-graph-input-alpha-attenuation",
                False,
            ),
            (
                SINGLE_SAMPLER_ALPHA_MUTATION_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                },
                "straight-alpha",
                "source-proven-graph-input-single-sampler-alpha-mutation",
                False,
            ),
            (
                SAME_SLOT_CHANNEL_RECONSTRUCTION_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                },
                "straight-alpha-preserving",
                "source-proven-graph-input-same-slot-channel-reconstruction",
                False,
            ),
            (
                FILM_GRAIN_STOCK_FRAGMENT,
                {"graph_input_slots": (0,)},
                "straight-alpha-preserving",
                "source-proven-graph-input-auxiliary-rgb-blend-alpha-preserving",
                True,
            ),
            (
                AUXILIARY_RGB_GREYSCALE_PROCESSED_FRAGMENT,
                {"graph_input_slots": (0,)},
                "straight-alpha-preserving",
                "source-proven-graph-input-auxiliary-rgb-blend-alpha-preserving",
                True,
            ),
            (
                AUXILIARY_RGB_MIX_RENAMED_FRAGMENT,
                {"graph_input_slots": (0,)},
                "straight-alpha-preserving",
                "source-proven-graph-input-auxiliary-rgb-blend-alpha-preserving",
                True,
            ),
            (
                STAGE_UNIFORM_PASSTHROUGH_FRAGMENT,
                {"graph_input_slots": (0,)},
                "passthrough",
                "source-proven-graph-input-stage-uniform-passthrough",
                False,
            ),
            (
                STAGE_UNIFORM_STRAIGHT_PRESERVING_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_defaulted_opacity_mask": True,
                },
                "straight-alpha-preserving",
                "source-proven-graph-input-stage-uniform-straight-alpha-preserving",
                True,
            ),
            (
                STAGE_UNIFORM_NO_AUX_STRAIGHT_PRESERVING_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "has_only_graph_input_sampler": True,
                },
                "straight-alpha-preserving",
                "source-proven-graph-input-stage-uniform-straight-alpha-preserving-no-auxiliary",
                False,
            ),
            (
                FRAGMENT,
                {"graph_slots": (0,)},
                "passthrough",
                "source-proven-graph-target-passthrough",
                False,
            ),
            (
                OPAQUE_FRAGMENT,
                {"produces_scalar_output": True},
                "opaque",
                "source-proven-opaque-scalar-output",
                False,
            ),
            (
                STRAIGHT_PRESERVING_R8_FRAGMENT,
                {"r8_slots": (1,)},
                "straight-alpha-preserving",
                "source-proven-straight-alpha-r8-signal",
                True,
            ),
        ]
        for fragment, facts, transfer, profile, needs_aux in cases:
            shared_backend = profile in {
                "source-proven-graph-input-stage-uniform-straight-alpha-preserving",
                "source-proven-graph-input-stage-uniform-straight-alpha-preserving-no-auxiliary",
            }
            with self.subTest(profile=profile), tempfile.TemporaryDirectory(prefix="mwx-generic-artifact-test-") as directory:
                root = Path(directory)
                observed, _, cache, _ = self.run_harness(
                    root, route="observe-only", fragment=fragment, **facts
                )
                artifact = self.artifact(
                    observed["requestKey"],
                    color_transfer=transfer,
                    auxiliary_channel_use="redOnly" if needs_aux else None,
                )
                artifact_path = cache / f"{observed['requestKey']}.json"
                artifact_path.write_text(json.dumps(artifact), encoding="utf-8")

                accepted, _, _, accepted_log = self.run_harness(
                    root, route="prefer-generic", fragment=fragment, **facts
                )
                self.assertEqual(accepted["status"], "accepted")
                self.assertEqual(accepted["backend"], "genericCompilerArtifact")
                self.assertIn(
                    f"state=generic-only profile={profile} outcome=accepted",
                    accepted_log,
                )

                artifact["program"]["metalSourceSHA256"] = "0" * 64
                artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
                rejected, _, _, rejected_log = self.run_harness(
                    root, route="prefer-generic", fragment=fragment, **facts
                )
                self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")
                self.assertEqual(rejected["permitsBoundedFrontend"], shared_backend)
                self.assertIn(
                    f"profile={profile} outcome="
                    f"{'shared-backend-fallback' if shared_backend else 'rejected'} "
                    "reason=compiler-configuration-licensebundleunavailable",
                    rejected_log,
                )

    def test_spatial_weighted_profile_requires_exact_typed_auxiliaries(self):
        profile = "source-proven-graph-input-spatial-weighted-color-blend"
        complete = {
            "graph_input_slots": (0,),
            "spatial_weighted_source_slot": 0,
            "spatial_weighted_active_slots": (0, 1, 2),
            "spatial_weighted_typed_auxiliary_slots": (1, 2),
        }
        with tempfile.TemporaryDirectory(
            prefix="mwx-spatial-weighted-route-test-"
        ) as directory:
            root = Path(directory)
            accepted, _, _, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=SPATIAL_WEIGHTED_COLOR_BLEND_FRAGMENT,
                **complete,
            )
            self.assertEqual(accepted["routeProfile"], profile)

            for facts in (
                {**complete, "spatial_weighted_typed_auxiliary_slots": (1,)},
                {**complete, "spatial_weighted_active_slots": (0, 1, 2, 3)},
                {**complete, "graph_input_slots": (0, 1)},
            ):
                with self.subTest(facts=facts):
                    rejected, _, _, _ = self.run_harness(
                        root,
                        route="observe-only",
                        fragment=SPATIAL_WEIGHTED_COLOR_BLEND_FRAGMENT,
                        **facts,
                    )
                    self.assertNotEqual(rejected["routeProfile"], profile)

    def test_overlay_alpha_blend_uses_generic_only_shared_backends(self):
        profile = "source-proven-graph-input-overlay-alpha-blend"
        facts = {
            "graph_input_slots": (0,),
            "active_slots": (0, 1),
            "typed_static_data_auxiliary_slots": (1,),
        }
        with tempfile.TemporaryDirectory(
            prefix="mwx-generic-artifact-test-"
        ) as directory:
            root = Path(directory)
            observed, _, cache, observed_log = self.run_harness(
                root,
                route="observe-only",
                fragment=OVERLAY_ALPHA_BLEND_FRAGMENT,
                **facts,
            )
            self.assertEqual(observed["routeProfile"], profile)
            self.assertEqual(observed["routeState"], "observe-only")
            self.assertFalse(observed["permitsBoundedFrontend"])
            self.assertIn(f"profile={profile} outcome=observed", observed_log)

            artifact = self.artifact(
                observed["requestKey"],
                color_transfer="straight-alpha",
                auxiliary_channel_use="unproven",
            )
            artifact_path = cache / f"{observed['requestKey']}.json"
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=OVERLAY_ALPHA_BLEND_FRAGMENT,
                **facts,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertEqual(accepted["backend"], "genericCompilerArtifact")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )
            artifact["program"]["metalSourceSHA256"] = "0" * 64
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            fallback, _, _, fallback_log = self.run_harness(
                root,
                route=None,
                fragment=OVERLAY_ALPHA_BLEND_FRAGMENT,
                **facts,
            )
            self.assertEqual(fallback["code"], "compiler-configuration-licensebundleunavailable")
            self.assertTrue(fallback["permitsBoundedFrontend"])
            self.assertEqual(fallback["fallbackOwner"], "bounded-frontend")
            self.assertIn(
                f"profile={profile} outcome=shared-backend-fallback ",
                fallback_log,
            )

            rolled_back, _, _, rollback_log = self.run_harness(
                root,
                route=None,
                profile_routes=f"{profile}=disable-generic",
                fragment=OVERLAY_ALPHA_BLEND_FRAGMENT,
                **facts,
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertTrue(rolled_back["permitsBoundedFrontend"])
            self.assertEqual(rolled_back["fallbackOwner"], "bounded-frontend")
            self.assertIn(
                f"state=disable-generic profile={profile} outcome=fallback",
                rollback_log,
            )

            provider_facts = {
                "has_external_provider": True,
                "graph_input_slots": (0,),
                "active_slots": (0, 1),
                "premultiplied_color_auxiliary_slots": (1,),
            }
            provider_observed, requests, _, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=OVERLAY_ALPHA_BLEND_FRAGMENT,
                **provider_facts,
            )
            self.assertEqual(provider_observed["routeProfile"], profile)
            self.assertNotEqual(
                provider_observed["requestKey"], observed["requestKey"]
            )
            request = json.loads(
                (
                    requests / f"{provider_observed['requestKey']}.json"
                ).read_text(encoding="utf-8")
            )
            self.assertEqual(request["premultipliedColorInputSlots"], [1])
            provider_artifact = self.artifact(
                provider_observed["requestKey"],
                color_transfer="straight-alpha",
                auxiliary_channel_use="unproven",
                premultiplied_color_input_slots=(1,),
            )
            provider_artifact_path = (
                cache / f"{provider_observed['requestKey']}.json"
            )
            provider_artifact_path.write_text(
                json.dumps(provider_artifact), encoding="utf-8"
            )
            provider_accepted, _, _, provider_log = self.run_harness(
                root,
                route=None,
                fragment=OVERLAY_ALPHA_BLEND_FRAGMENT,
                **provider_facts,
            )
            self.assertEqual(provider_accepted["status"], "accepted")
            self.assertEqual(
                provider_accepted["backend"], "genericCompilerArtifact"
            )
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                provider_log,
            )

            provider_artifact["program"]["premultipliedColorInputSlots"] = []
            provider_artifact_path.write_text(
                json.dumps(provider_artifact), encoding="utf-8"
            )
            mismatched, _, _, mismatch_log = self.run_harness(
                root,
                route=None,
                fragment=OVERLAY_ALPHA_BLEND_FRAGMENT,
                **provider_facts,
            )
            self.assertEqual(mismatched["code"], "compiler-configuration-licensebundleunavailable")
            self.assertIn(
                f"profile={profile} outcome=shared-backend-fallback ",
                mismatch_log,
            )

    def test_overlay_alpha_blend_profile_stays_structurally_narrow(self):
        profile = "source-proven-graph-input-overlay-alpha-blend"
        cases = [
            (
                OVERLAY_ALPHA_BLEND_FRAGMENT.replace(
                    "carrier.a = overlay.a * g_AlphaMultiply;",
                    "carrier.a = g_AlphaMultiply;",
                ),
                {
                    "graph_input_slots": (0,),
                    "active_slots": (0, 1),
                    "typed_static_data_auxiliary_slots": (1,),
                },
            ),
            (
                OVERLAY_ALPHA_BLEND_FRAGMENT.replace(
                    "texSample2D(g_Texture1, v_TexCoord)",
                    "texSample2D(g_Texture0, v_TexCoord)",
                ),
                {
                    "graph_input_slots": (0,),
                    "active_slots": (0, 1),
                    "typed_static_data_auxiliary_slots": (1,),
                },
            ),
            (
                OVERLAY_ALPHA_BLEND_FRAGMENT,
                {
                    "graph_input_slots": (0, 1),
                    "active_slots": (0, 1),
                    "typed_static_data_auxiliary_slots": (1,),
                },
            ),
            (
                OVERLAY_ALPHA_BLEND_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "active_slots": (0, 1),
                    "typed_static_data_auxiliary_slots": (1,),
                    "has_external_provider": True,
                },
            ),
            (OVERLAY_ALPHA_BLEND_FRAGMENT, {"graph_input_slots": (0,)}),
            (
                OVERLAY_ALPHA_BLEND_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "active_slots": (0, 1),
                    "typed_static_data_auxiliary_slots": (2,),
                },
            ),
            (
                OVERLAY_ALPHA_BLEND_FRAGMENT,
                {
                    "graph_input_slots": (0,),
                    "active_slots": (0, 1),
                    "typed_static_data_auxiliary_slots": (1, 2),
                },
            ),
        ]
        for fragment, facts in cases:
            with self.subTest(facts=facts), tempfile.TemporaryDirectory(
                prefix="mwx-generic-artifact-test-"
            ) as directory:
                result, _, _, log = self.run_harness(
                    Path(directory),
                    route=None,
                    fragment=fragment,
                    **facts,
                )
                self.assertNotEqual(result["routeProfile"], profile)
                if result["routeProfile"] == "ordinary-shader":
                    self.assertIn(
                        "state=generic-only profile=ordinary-shader", log
                    )
                else:
                    self.assertEqual(
                        result["routeProfile"],
                        "source-proven-graph-input-straight-alpha",
                    )
                    self.assertIn(
                        "state=generic-only profile="
                        "source-proven-graph-input-straight-alpha",
                        log,
                    )

    def test_graph_input_profiles_use_expected_artifact_route(
        self,
    ):
        cases = [
            (
                STRAIGHT_ALPHA_FRAGMENT,
                {"graph_input_slots": (0,)},
                "straight-alpha",
                "source-proven-graph-input-straight-alpha",
                "generic-only",
                "shared-backend-fallback",
            ),
            (
                CHANNEL_RECONSTRUCTION_FRAGMENT,
                {"graph_input_slots": (0,)},
                "straight-alpha-preserving",
                "source-proven-graph-input-straight-alpha-preserving",
                "generic-only",
                "shared-backend-fallback",
            ),
        ]
        for (
            fragment,
            facts,
            transfer,
            profile,
            route_state,
            fallback_outcome,
        ) in cases:
            with self.subTest(profile=profile), tempfile.TemporaryDirectory(
                prefix="mwx-generic-artifact-test-"
            ) as directory:
                root = Path(directory)
                observed, _, cache, _ = self.run_harness(
                    root, route="observe-only", fragment=fragment, **facts
                )
                artifact = self.artifact(
                    observed["requestKey"],
                    color_transfer=transfer,
                )
                artifact_path = cache / f"{observed['requestKey']}.json"
                artifact_path.write_text(json.dumps(artifact), encoding="utf-8")

                accepted, _, _, accepted_log = self.run_harness(
                    root, route=None, fragment=fragment, **facts
                )
                self.assertEqual(accepted["status"], "accepted")
                self.assertEqual(accepted["backend"], "genericCompilerArtifact")
                self.assertIn(
                    f"state={route_state} profile={profile} outcome=accepted",
                    accepted_log,
                )

                artifact["program"]["metalSourceSHA256"] = "0" * 64
                artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
                fallback, _, _, fallback_log = self.run_harness(
                    root, route=None, fragment=fragment, **facts
                )
                self.assertEqual(fallback["code"], "compiler-configuration-licensebundleunavailable")
                self.assertTrue(fallback["permitsBoundedFrontend"])
                self.assertIn(
                    f"state={route_state} profile={profile} "
                    f"outcome={fallback_outcome} "
                    "reason=compiler-configuration-licensebundleunavailable",
                    fallback_log,
                )

    def test_spatial_weighted_profile_is_generic_only_with_shared_disable_rollback(
        self,
    ):
        profile = "source-proven-graph-input-spatial-weighted-color-blend"
        facts = {
            "graph_input_slots": (0,),
            "spatial_weighted_source_slot": 0,
            "spatial_weighted_active_slots": (0, 1, 2),
            "spatial_weighted_typed_auxiliary_slots": (1, 2),
        }
        with tempfile.TemporaryDirectory(
            prefix="mwx-spatial-weighted-owner-route-test-"
        ) as directory:
            root = Path(directory)
            observed, _, cache, observed_log = self.run_harness(
                root,
                route="observe-only",
                fragment=SPATIAL_WEIGHTED_COLOR_BLEND_FRAGMENT,
                **facts,
            )
            self.assertEqual(observed["routeProfile"], profile)
            self.assertEqual(observed["routeState"], "observe-only")
            self.assertFalse(observed["permitsBoundedFrontend"])
            self.assertIn(f"profile={profile} outcome=observed", observed_log)

            artifact = self.artifact(
                observed["requestKey"],
                color_transfer="straight-alpha-preserving",
                auxiliary_channel_uses={1: "wholeVector", 2: "wholeVector"},
            )
            artifact_path = cache / f"{observed['requestKey']}.json"
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=SPATIAL_WEIGHTED_COLOR_BLEND_FRAGMENT,
                **facts,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertEqual(accepted["backend"], "genericCompilerArtifact")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )

            artifact["program"]["metalSourceSHA256"] = "0" * 64
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            rejected, _, _, rejected_log = self.run_harness(
                root,
                route=None,
                fragment=SPATIAL_WEIGHTED_COLOR_BLEND_FRAGMENT,
                **facts,
            )
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])
            self.assertEqual(rejected["fallbackOwner"], "bounded-frontend")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=rejected ",
                rejected_log,
            )

            rolled_back, _, _, rollback_log = self.run_harness(
                root,
                route=None,
                profile_routes=f"{profile}=disable-generic",
                fragment=SPATIAL_WEIGHTED_COLOR_BLEND_FRAGMENT,
                **facts,
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertTrue(rolled_back["permitsBoundedFrontend"])
            self.assertEqual(rolled_back["fallbackOwner"], "bounded-frontend")
            self.assertIn(
                f"state=disable-generic profile={profile} outcome=fallback",
                rollback_log,
            )

    def test_provider_backed_spatial_weighted_profile_requires_exact_typed_input_metadata(
        self,
    ):
        assert_provider_backed_spatial_weighted_profile(
            self,
            vertex=VERTEX,
            fragment=SPATIAL_WEIGHTED_COLOR_BLEND_FRAGMENT,
        )

    def test_straight_rgb_scalar_alpha_profile_owns_only_exact_typed_data_shape(
        self,
    ):
        profile = "source-proven-graph-input-straight-rgb-scalar-alpha"
        facts = {
            "graph_input_slots": (0,),
            "active_slots": (0, 1),
            "typed_static_data_auxiliary_slots": (1,),
        }
        with tempfile.TemporaryDirectory(
            prefix="mwx-scalar-alpha-owner-route-test-"
        ) as directory:
            root = Path(directory)
            observed, _, cache, observed_log = self.run_harness(
                root,
                route="observe-only",
                fragment=STRAIGHT_RGB_SCALAR_ALPHA_FRAGMENT,
                **facts,
            )
            self.assertEqual(observed["routeProfile"], profile)
            self.assertEqual(observed["routeState"], "observe-only")
            self.assertFalse(observed["permitsBoundedFrontend"])
            self.assertEqual(observed["fallbackOwner"], "none")
            self.assertIn(f"profile={profile} outcome=observed", observed_log)

            artifact = self.artifact(
                observed["requestKey"],
                color_transfer="straight-alpha",
                auxiliary_channel_use="redOnly",
            )
            artifact_path = cache / f"{observed['requestKey']}.json"
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=STRAIGHT_RGB_SCALAR_ALPHA_FRAGMENT,
                **facts,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertEqual(accepted["routeProfile"], profile)
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )

            artifact["program"]["metalSourceSHA256"] = "0" * 64
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            rejected, _, _, rejected_log = self.run_harness(
                root,
                route=None,
                fragment=STRAIGHT_RGB_SCALAR_ALPHA_FRAGMENT,
                **facts,
            )
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])
            self.assertEqual(rejected["fallbackOwner"], "none")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=rejected ",
                rejected_log,
            )

            disabled, _, _, disabled_log = self.run_harness(
                root,
                route=None,
                profile_routes=f"{profile}=disable-generic",
                fragment=STRAIGHT_RGB_SCALAR_ALPHA_FRAGMENT,
                **facts,
            )
            self.assertEqual(disabled["code"], "route-disabled")
            self.assertFalse(disabled["permitsBoundedFrontend"])
            self.assertEqual(disabled["fallbackOwner"], "none")
            self.assertIn(
                f"state=disable-generic profile={profile} outcome=fallback",
                disabled_log,
            )

        for rejected_facts in (
            {"graph_input_slots": (0,)},
            {
                "graph_input_slots": (0,),
                "active_slots": (0, 1),
                "typed_static_data_auxiliary_slots": (2,),
            },
            {
                "graph_input_slots": (0,),
                "active_slots": (0, 1),
                "typed_static_data_auxiliary_slots": (1,),
                "has_external_provider": True,
            },
            {
                "graph_slots": (0,),
                "graph_input_slots": (0,),
                "active_slots": (0, 1),
                "typed_static_data_auxiliary_slots": (1,),
            },
            {
                "graph_input_slots": (0,),
                "active_slots": (0, 1, 2),
                "typed_static_data_auxiliary_slots": (1,),
            },
        ):
            with self.subTest(facts=rejected_facts), tempfile.TemporaryDirectory(
                prefix="mwx-scalar-alpha-rejection-test-"
            ) as directory:
                result, _, _, log = self.run_harness(
                    Path(directory),
                    route="observe-only",
                    fragment=STRAIGHT_RGB_SCALAR_ALPHA_FRAGMENT,
                    **rejected_facts,
                )
                self.assertNotEqual(result["routeProfile"], profile)
                self.assertNotIn(f"profile={profile}", log)

    def test_straight_rgb_scalar_alpha_profile_accepts_no_auxiliary_texture(
        self,
    ):
        profile = "source-proven-graph-input-straight-rgb-scalar-alpha"
        facts = {
            "graph_input_slots": (0,),
            "active_slots": (0,),
        }
        with tempfile.TemporaryDirectory(
            prefix="mwx-scalar-alpha-no-aux-route-test-"
        ) as directory:
            root = Path(directory)
            observed, _, cache, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=STRAIGHT_RGB_SCALAR_ALPHA_NO_AUX_FRAGMENT,
                **facts,
            )
            self.assertEqual(observed["routeProfile"], profile)
            artifact = self.artifact(
                observed["requestKey"], color_transfer="straight-alpha"
            )
            (cache / f"{observed['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, log = self.run_harness(
                root,
                route=None,
                fragment=STRAIGHT_RGB_SCALAR_ALPHA_NO_AUX_FRAGMENT,
                **facts,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertEqual(accepted["routeProfile"], profile)
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted", log
            )

            rejected, _, _, rejected_log = self.run_harness(
                root,
                route="observe-only",
                fragment=STRAIGHT_RGB_SCALAR_ALPHA_NO_AUX_FRAGMENT,
                graph_input_slots=(0,),
                active_slots=(0, 1),
            )
            self.assertNotEqual(rejected["routeProfile"], profile)
            self.assertNotIn(f"profile={profile}", rejected_log)

    def test_overlay_color_blend_preserving_alpha_has_atomic_shared_rollback(
        self,
    ):
        profile = (
            "source-proven-graph-input-overlay-color-blend-alpha-preserving"
        )
        fragment = OVERLAY_ALPHA_BLEND_FRAGMENT.replace(
            "    carrier.a = overlay.a * g_AlphaMultiply;\n",
            "",
        )
        facts = {
            "graph_input_slots": (0,),
            "active_slots": (0, 1),
            "typed_static_data_auxiliary_slots": (1,),
        }
        with tempfile.TemporaryDirectory(
            prefix="mwx-generic-artifact-test-"
        ) as directory:
            root = Path(directory)
            observed, requests, cache, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=fragment,
                **facts,
            )
            self.assertEqual(observed["routeProfile"], profile)
            request = json.loads(
                (
                    requests / f"{observed['requestKey']}.json"
                ).read_text(encoding="utf-8")
            )
            self.assertEqual(
                request["expectedColorTransfer"],
                {
                    "kind": "straight-alpha-preserving",
                    "slot": 0,
                },
            )

            artifact = self.artifact(
                observed["requestKey"],
                color_transfer="straight-alpha-preserving",
                auxiliary_channel_use="unproven",
            )
            artifact_path = cache / f"{observed['requestKey']}.json"
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=fragment,
                **facts,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )

            artifact["program"]["metalSourceSHA256"] = "0" * 64
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            fallback, _, _, fallback_log = self.run_harness(
                root,
                route=None,
                fragment=fragment,
                **facts,
            )
            self.assertEqual(fallback["code"], "compiler-configuration-licensebundleunavailable")
            self.assertTrue(fallback["permitsBoundedFrontend"])
            self.assertEqual(fallback["fallbackOwner"], "bounded-frontend")
            self.assertIn(
                f"profile={profile} outcome=shared-backend-fallback ",
                fallback_log,
            )

            rolled_back, _, _, rollback_log = self.run_harness(
                root,
                route=None,
                profile_routes=f"{profile}=disable-generic",
                fragment=fragment,
                **facts,
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertTrue(rolled_back["permitsBoundedFrontend"])
            self.assertEqual(rolled_back["fallbackOwner"], "bounded-frontend")
            self.assertIn(
                f"state=disable-generic profile={profile} outcome=fallback",
                rollback_log,
            )

    def test_straight_rgb_scalar_alpha_profile_accepts_exact_optional_mask(
        self,
    ):
        profile = "source-proven-graph-input-straight-rgb-scalar-alpha"
        facts = {
            "graph_input_slots": (0,),
            "active_slots": (0, 1, 2),
            "active_opacity_mask_slots": (2,),
            "typed_static_data_auxiliary_slots": (1, 2),
        }
        with tempfile.TemporaryDirectory(
            prefix="mwx-scalar-alpha-mask-route-test-"
        ) as directory:
            root = Path(directory)
            observed, _, cache, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=STRAIGHT_RGB_SCALAR_ALPHA_MASKED_FRAGMENT,
                **facts,
            )
            self.assertEqual(observed["routeProfile"], profile)
            artifact = self.artifact(
                observed["requestKey"],
                color_transfer="straight-alpha",
                auxiliary_channel_use="redOnly",
            )
            (cache / f"{observed['requestKey']}.json").write_text(
                json.dumps(artifact), encoding="utf-8"
            )
            accepted, _, _, log = self.run_harness(
                root,
                route=None,
                fragment=STRAIGHT_RGB_SCALAR_ALPHA_MASKED_FRAGMENT,
                **facts,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["routeState"], "generic-only")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted", log
            )

        for rejected_facts in (
            {
                "graph_input_slots": (0,),
                "active_slots": (0, 1),
                "typed_static_data_auxiliary_slots": (1, 2),
            },
            {
                "graph_input_slots": (0,),
                "active_slots": (0, 1, 2),
                "typed_static_data_auxiliary_slots": (1,),
            },
            {
                "graph_input_slots": (0,),
                "active_slots": (0, 1, 2),
                "typed_static_data_auxiliary_slots": (1, 2),
            },
        ):
            with self.subTest(facts=rejected_facts), tempfile.TemporaryDirectory(
                prefix="mwx-scalar-alpha-mask-rejection-test-"
            ) as directory:
                rejected, _, _, rejected_log = self.run_harness(
                    Path(directory),
                    route="observe-only",
                    fragment=STRAIGHT_RGB_SCALAR_ALPHA_MASKED_FRAGMENT,
                    **rejected_facts,
                )
                self.assertNotEqual(rejected["routeProfile"], profile)
                self.assertNotIn(f"profile={profile}", rejected_log)

    def test_auxiliary_rgb_mix_shape_uses_narrow_generic_only_route(
        self,
    ):
        facts = {"graph_input_slots": (0,)}
        profile = (
            "source-proven-graph-input-auxiliary-rgb-blend-alpha-preserving"
        )
        with tempfile.TemporaryDirectory(
            prefix="mwx-film-grain-shared-artifact-test-"
        ) as directory:
            root = Path(directory)
            observed, _, cache, _ = self.run_harness(
                root,
                route="observe-only",
                fragment=FILM_GRAIN_STOCK_FRAGMENT,
                **facts,
            )
            artifact = self.artifact(
                observed["requestKey"],
                color_transfer="straight-alpha-preserving",
            )
            artifact_path = cache / f"{observed['requestKey']}.json"
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")

            accepted, _, _, accepted_log = self.run_harness(
                root,
                route=None,
                fragment=FILM_GRAIN_STOCK_FRAGMENT,
                **facts,
            )
            self.assertEqual(accepted["status"], "accepted")
            self.assertEqual(accepted["backend"], "genericCompilerArtifact")
            self.assertIn(
                f"state=generic-only profile={profile} outcome=accepted",
                accepted_log,
            )

            artifact["program"]["metalSourceSHA256"] = "0" * 64
            artifact_path.write_text(json.dumps(artifact), encoding="utf-8")
            rejected, _, _, rejected_log = self.run_harness(
                root,
                route=None,
                fragment=FILM_GRAIN_STOCK_FRAGMENT,
                **facts,
            )
            self.assertEqual(rejected["code"], "compiler-configuration-licensebundleunavailable")
            self.assertFalse(rejected["permitsBoundedFrontend"])
            self.assertIn(
                f"state=generic-only profile={profile} outcome=rejected "
                "reason=compiler-configuration-licensebundleunavailable",
                rejected_log,
            )

            rolled_back, _, _, rollback_log = self.run_harness(
                root,
                route=None,
                profile_routes=f"{profile}=disable-generic",
                fragment=FILM_GRAIN_STOCK_FRAGMENT,
                **facts,
            )
            self.assertEqual(rolled_back["code"], "route-disabled")
            self.assertTrue(rolled_back["permitsBoundedFrontend"])
            self.assertIn(
                f"state=disable-generic profile={profile} outcome=fallback "
                "reason=route-disabled",
                rollback_log,
            )

    def test_auxiliary_rgb_mix_profile_rejects_broader_alpha_preserving_shapes(
        self,
    ):
        profile = (
            "source-proven-graph-input-auxiliary-rgb-blend-alpha-preserving"
        )
        cases = [
            FILM_GRAIN_STOCK_FRAGMENT.replace(
                "g_Texture1", "g_Texture0"
            ),
            FILM_GRAIN_STOCK_FRAGMENT.replace(
                "albedo.rgb = ApplyBlending",
                "albedo.a *= 0.5;\n    albedo.rgb = ApplyBlending",
            ),
            FILM_GRAIN_STOCK_FRAGMENT.replace(
                "float blend = g_NoiseAlpha;", "float blend = noise.r;"
            ),
            FILM_GRAIN_STOCK_FRAGMENT.replace(
                "gl_FragColor = albedo;",
                "vec4 hidden = texSample2D(g_Texture1, v_TexCoord);\n"
                "    gl_FragColor = albedo;",
            ),
            AUXILIARY_RGB_MIX_RENAMED_FRAGMENT.replace(
                "void main() {",
                "vec4 hiddenSample() {\n"
                "    return texSample2D(g_Texture3, v_UV);\n"
                "}\n"
                "void main() {",
            ),
            AUXILIARY_RGB_GREYSCALE_PROCESSED_FRAGMENT.replace(
                "    noise2 = CAST3(greyscale(noise2));\n", ""
            ),
            AUXILIARY_RGB_GREYSCALE_PROCESSED_FRAGMENT.replace(
                "noise2 = CAST3(greyscale(noise2))",
                "noise2 = CAST3(greyscale(noise))",
            ),
            AUXILIARY_RGB_GREYSCALE_PROCESSED_FRAGMENT.replace(
                "void main() {",
                "float mutate(inout float value) {\n"
                "    value = 0.0;\n"
                "    return 0.0;\n"
                "}\n"
                "void main() {",
            ).replace(
                "v_TexCoordNoise.xy",
                "v_TexCoordNoise.xy + vec2(mutate(albedo.a))",
            ),
            AUXILIARY_RGB_MIX_RENAMED_FRAGMENT.replace(
                "void main() {",
                "float mutate(inout float value) {\n"
                "    value = 0.0;\n"
                "    return 0.0;\n"
                "}\n"
                "void main() {",
            ).replace(
                "g_Texture3, v_UV",
                "g_Texture3, v_UV + vec2(mutate(carrier.a))",
            ),
        ]
        for fragment in cases:
            with self.subTest(fragment=fragment[-160:]), tempfile.TemporaryDirectory(
                prefix="mwx-auxiliary-rgb-mix-route-test-"
            ) as directory:
                result, _, _, log = self.run_harness(
                    Path(directory),
                    route=None,
                    fragment=fragment,
                    graph_input_slots=(0,),
                )
                self.assertTrue(result["permitsBoundedFrontend"])
                self.assertNotIn(f"profile={profile}", log)


if __name__ == "__main__":
    unittest.main()
