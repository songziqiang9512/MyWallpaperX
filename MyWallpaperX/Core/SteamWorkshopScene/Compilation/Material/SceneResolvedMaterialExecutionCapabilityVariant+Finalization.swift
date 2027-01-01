import Foundation
import QuartzCore

nonisolated extension SceneResolvedMaterialVariantCache {
    static func finalizeVariantBindings(
        template: Template,
        variantKey: SceneResolvedMaterialVariantKey,
        prepared: SceneShaderPreparedProgram,
        compilerSources: SceneAuthoredShaderBackendCanonicalizer.Pair,
        routeDecision: SceneGenericShaderRouteDecision,
        compatibilityTargetAdmissionPending: Bool,
        frontend: SceneAuthoredShaderProgram,
        boundedOutput: SceneAuthoredShaderFrontendOutput?,
        artifactFailure: [String],
        sourceActiveSamplers: [Int: SceneResolvedMaterialShaderSchema.Sampler],
        implicitFramebufferIdentity: Graph.TextureIdentity?,
        sourceGraphInputFacts: [Int: SceneResolvedMaterialGraphInputSourceSlotFact],
        neutralTextureResolution: SceneAuthoredShaderNeutralTextureResolutionFact?,
        runtimeLoopBounds: SceneAuthoredShaderRuntimeLoopBounds,
        conditionalGeneratedRGBInputContract:
            SceneResolvedMaterialProgramDerivation.ConditionalGeneratedRGBInputContract?,
        premultipliedColorInputSlots: Set<Int>
    ) throws -> (
        sourceProvenOpaqueColorSlots: Set<Int>,
        samplers: [Int: SceneResolvedMaterialShaderSchema.Sampler],
        graphInputFacts: [Int: SceneResolvedMaterialGraphInputSourceSlotFact],
        uniforms: [String: SceneResolvedMaterialShaderSchema.Uniform],
        preparedAssembly: SceneResolvedMaterialProgram.PreparedAssembly
    ) {
        let sourceProvenOpaqueColorSlots: Set<Int>
        if routeDecision.profile
            == SceneGenericShaderCapabilityProfile
                .sourceProvenGraphTargetOpaqueAlphaWeightedLoopAverage.rawValue {
            guard let fact =
                    SceneAuthoredShaderOpaqueAlphaWeightedLoopAverageAnalyzer
                        .analyze(fragmentSource: compilerSources.fragment) else {
                throw failure(
                    .identityInvariant,
                    phase: .invariant,
                    details: ["opaque-color-source-contract-missing"]
                )
            }
            sourceProvenOpaqueColorSlots = [fact.sourceSlot]
        } else {
            sourceProvenOpaqueColorSlots = []
        }
        // Compatibility-target branch selection is only a Program candidate.
        // The route decision becomes product ownership when every admission
        // check below succeeds and the compiled Variant is returned.
        let genericOwnerFailure = compatibilityTargetAdmissionPending
            ? nil : genericOwnerFailure(routeDecision)
        let associatedOverOverlaySlot =
            SceneResolvedMaterialProgramDerivation.associatedOverOverlaySlot(
                fragmentSource: prepared.fragment.source
            )
        let bindings = frontend.textureBindings
        let activeSlots = Set(bindings.map(\.slot))
        let samplers = sourceActiveSamplers.filter { activeSlots.contains($0.key) }
        if let internalTarget = unsupportedInternalTarget(in: samplers, template: template, inputIdentity: implicitFramebufferIdentity, readinessMask: variantKey.readinessMask) {
            throw failure(
                .samplerInternalTargetUnsupported,
                phase: .preparation,
                slot: internalTarget.slot,
                genericOwnerFailure: genericOwnerFailure,
                details: [internalTarget.name]
            )
        }
        do {
            try validateSamplerBindings(samplers, bindings: bindings)
        } catch let failure as Failure {
            throw failure.withGenericOwnerFailure(genericOwnerFailure)
        }
        let graphInputFacts = sourceGraphInputFacts.filter { activeSlots.contains($0.key) }
        if declaresActivePass(prepared) {
            throw failure(
                .activePassUnsupported,
                phase: .preparation,
                genericOwnerFailure: genericOwnerFailure,
                details: ["active-pass"]
            )
        }
        let fields = frontend.uniformLayout.fields
        // Skinned atlas vertices rasterize in UV space, so the compiler can discard
        // the raster correction even though lighting still reads scene transforms.
        let usesSourceRasterProjection = template.bindsImageLayerColor && fields.contains {
            $0.authoredName == SceneResolvedMaterialHostUniformSchema.sourceRasterProjectionName
                || (frontend.vertexPositionInput == .skinnedAtlas
                    && SceneResolvedMaterialHostUniformSchema.requiresSourceTransformHost($0.authoredName))
        }
        if usesSourceRasterProjection, frontend.fragmentReadsRasterPosition != false {
            throw failure(.shaderPreparationFailed, phase: .preparation,
                genericOwnerFailure: genericOwnerFailure, details: ["source-fragment-raster-domain"])
        }
        let nonHost = fields.filter {
            SceneResolvedMaterialHostUniformSchema.resolve(
                $0,
                activeTextureSlots: activeSlots,
                hasEffectContext: template.effectContext != nil,
                usesSourceRasterProjection: usesSourceRasterProjection,
                sourceLighting: template.sourceLighting
            ) == nil
        }
        let uniforms: [String: SceneResolvedMaterialShaderSchema.Uniform]
        do {
            uniforms = try SceneResolvedMaterialShaderSchema.activeUniforms(
                nonHost,
                prepared: prepared
            )
        } catch {
            throw failure(
                .uniformBindingInvalid,
                phase: .uniform,
                genericOwnerFailure: genericOwnerFailure,
                details: [String(describing: error)]
            )
        }
        let preparedUniformBindings: [
            SceneResolvedMaterialPreparedUniformBinding
        ]
        do {
            preparedUniformBindings = try SceneResolvedMaterialProgramFinalizer
                .prepareUniformBindings(
                    template: template,
                    fields: frontend.uniformLayout.fields,
                    activeUniforms: uniforms,
                    activeTextureSlots: activeSlots,
                    neutralTextureResolution: neutralTextureResolution,
                    usesSourceRasterProjection: usesSourceRasterProjection
                )
        } catch let failure as Failure {
            throw failure.withGenericOwnerFailure(genericOwnerFailure)
        } catch {
            throw failure(
                .uniformBindingInvalid,
                phase: .uniform,
                genericOwnerFailure: genericOwnerFailure,
                details: ["prepared-uniform-binding-unexpected-failure"]
            )
        }
        let preparedAssembly: SceneResolvedMaterialProgram.PreparedAssembly
        do {
            preparedAssembly = try .init(
                preparedShader: prepared,
                frontend: frontend,
                renderState: template.renderState,
                runtimeLoopBounds: runtimeLoopBounds,
                preparedUniformBindings: preparedUniformBindings,
                conditionalGeneratedRGBInputContract: conditionalGeneratedRGBInputContract,
                associatedOverOverlaySlot: associatedOverOverlaySlot,
                premultipliedColorInputSlots: premultipliedColorInputSlots
            )
        } catch let error as Failure {
            if error.code == .shaderFrontendFailed {
                throw failure(
                    .shaderFrontendFailed,
                    phase: .frontend,
                    genericOwnerFailure: genericOwnerFailure,
                    details: (boundedOutput.map {
                        SceneResolvedMaterialExecutionCapabilityDiagnostics
                            .frontendFailure(template: template, output: $0)
                    } ?? []) + artifactFailure
                )
            }
            throw error.withGenericOwnerFailure(genericOwnerFailure)
        }
        return (
            sourceProvenOpaqueColorSlots,
            samplers,
            graphInputFacts,
            uniforms,
            preparedAssembly
        )
    }

    private static func declaresActivePass(
        _ prepared: SceneShaderPreparedProgram
    ) -> Bool {
        prepared.all.contains { source in
            source.activeAnnotations.contains { annotation in
                annotation.annotation.marker?.caseInsensitiveCompare("[PASS]")
                    == .orderedSame
            }
        }
    }

    static func failure(
        _ code: Failure.Code,
        phase: Failure.Phase = .texture,
        slot: Int? = nil,
        genericOwnerFailure: Failure.GenericOwnerFailure? = nil,
        details: [String] = []
    ) -> Failure {
        .init(
            phase: phase,
            code: code,
            slot: slot,
            genericOwnerFailure: genericOwnerFailure,
            details: details
        )
    }

    /// A migrated generic-only profile may select the bounded frontend as its
    /// source-proven runtime-loop primary or explicit disable-generic rollback.
    /// If that shared compiler fails, the generic product owner is exhausted
    /// and Program-first must not revive a retained dedicated implementation.
    static func genericOwnerFailure(
        _ decision: SceneGenericShaderRouteDecision
    ) -> Failure.GenericOwnerFailure? {
        guard let profile = SceneGenericShaderCapabilityProfile(
                  rawValue: decision.profile
              ),
              let state = SceneGenericShaderRouteState(
                  rawValue: decision.state
              ),
              let fallbackOwner = SceneGenericShaderFallbackOwner(
                  rawValue: decision.fallbackOwner
              ),
              profile.defaultRouteState == .genericOnly else { return nil }
        if state == .disableGeneric, fallbackOwner == .boundedFrontend {
            return .sharedRollbackExhausted
        }
        return .productOwnerRevoked
    }
}
