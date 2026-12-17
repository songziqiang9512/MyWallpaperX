import Foundation
import QuartzCore

private nonisolated func normalBlendIdentifiers(
    _ combos: [String: Int]
) -> Set<String> {
    Set(combos.compactMap { name, value in value == 0 ? name : nil })
}

nonisolated extension SceneResolvedMaterialVariantCache {
    static func usesSourceRasterProjection(
        template: Template, sources: SceneAuthoredShaderBackendCanonicalizer.Pair
    ) -> Bool {
        guard template.bindsImageLayerColor,
              sources.vertex.contains("g_ViewProjectionMatrix") || sources.vertex.contains("g_ModelViewProjectionMatrix")
        else { return false }
        func unit(_ source: String, stage: SceneShaderContract.StageKind) -> SceneAuthoredShaderSyntaxUnit? {
            SceneAuthoredShaderSyntaxAnalyzer.analyzeForTypeConversions(
                lexerOutput: SceneAuthoredShaderLexer.lex(source: source, stage: stage), stage: stage
            ).unit
        }
        func reads(
            _ names: [String: SceneAuthoredShaderValueType], in unit: SceneAuthoredShaderSyntaxUnit
        ) -> Bool {
            unit.declarations.contains { declaration in
                guard declaration.storage == .uniform, declaration.arraySize == nil,
                      let type = names[declaration.name],
                      SceneAuthoredShaderValueType(authoredName: declaration.typeName) == type else { return false }
                return !SceneAuthoredShaderGlobalReferenceAnalyzer.referenceIndices(declaration.name, in: unit).isEmpty
            }
        }
        guard let vertex = unit(sources.vertex, stage: .vertex),
              SceneAuthoredShaderSamePixelSourceAnalyzer.writesSceneClipPosition(vertex)
        else { return false }
        let worldInputs: [String: SceneAuthoredShaderValueType] = [
            "g_ModelMatrix": .float4x4, "g_NormalModelMatrix": .float3x3,
            "g_ViewProjectionMatrix": .float4x4, "g_EyePosition": .float3,
        ]
        return reads(worldInputs, in: vertex)
            || unit(sources.fragment, stage: .fragment).map { reads(worldInputs, in: $0) } == true
    }

    static func prepareVariantSources(
        template: Template,
        seedSamplers: [Int: SceneResolvedMaterialShaderSchema.Sampler],
        variantKey: SceneResolvedMaterialVariantKey,
        readinessMask: UInt16,
        readiness: [Int: Bool],
        implicitFramebufferIdentity: Graph.TextureIdentity?,
        outputIsRGBA8Unorm: Bool
    ) throws -> (
        prepared: SceneShaderPreparedProgram,
        variantAnalysisKey: String?,
        cachedAnalysis: SceneResolvedMaterialVariantAnalysisCache.Record?,
        compilerSources: SceneAuthoredShaderBackendCanonicalizer.Pair,
        compatibilityTargetAdmissionPending: Bool,
        analysisStart: Double,
        runtimeLoopBounds: SceneAuthoredShaderRuntimeLoopBounds,
        resolvedIntegerCombos: [String: Int],
        activeSamplerNames: Set<String>,
        sourceActiveSamplers: [Int: SceneResolvedMaterialShaderSchema.Sampler]
    ) {
#if DEBUG
        let profileStart = CACurrentMediaTime()
#else
        let profileStart = 0.0
#endif
        let boundTextureSlots = Set(template.textureSlots.indices.filter {
            template.textureSlots[$0] != nil
        })
        let prepared: SceneShaderPreparedProgram
        switch SceneAuthoredShaderPreparation.prepareShaderStages(
            contract: template.shaderContract,
            compatibilityTarget: template.compatibilityTarget,
            combos: template.comboValues,
            inactiveComboProviders: Set(template.inheritedInactiveCombos),
            textureReadiness: readiness,
            textureFormats: variantKey.resolvedTextureFormats
        ) {
        case let .accepted(value): prepared = value
        case let .rejected(rejection):
            throw failure(
                .shaderPreparationFailed,
                phase: .preparation,
                details: [rejection.phase.rawValue, rejection.code.rawValue]
                    + rejection.details
            )
        case .notApplicable:
            throw failure(.identityInvariant, phase: .invariant)
        }
#if DEBUG
        SceneResolvedMaterialVariantCompileProfile.add(
            prepare: (CACurrentMediaTime() - profileStart) * 1000
        )
#endif
        let variantAnalysisKey = SceneResolvedMaterialVariantAnalysisCache
            .keyDigest(
                contractIdentity: template.shaderContract.identity,
                contractCanonicalSHA256: template.shaderContract
                    .canonicalSHA256,
                sourceGraphCacheSHA256: template.shaderContract
                    .sourceGraphCacheSHA256,
                textureSlotShapes: template.textureSlots.map { slot in
                    slot.map {
                        "\($0.index):"
                            + $0.candidates.map { candidate in
                                switch candidate.reference {
                                case .asset: "a"
                                case .userProperty: "u"
                                case .provider: "p"
                                case .graph: "g"
                                }
                            }.joined(separator: ",")
                    }
                },
                combos: template.comboValues,
                inheritedInactiveCombos: Set(
                    template.inheritedInactiveCombos
                ),
                uniformDeclarations: template.uniformDeclarations,
                compatibilityTarget: template.compatibilityTarget,
                implicitFramebufferIdentity: implicitFramebufferIdentity,
                bindsImageLayerColor: template.bindsImageLayerColor,
                readinessMask: readinessMask,
                resolvedTextureFormats: variantKey.resolvedTextureFormats,
                outputIsRGBA8Unorm: outputIsRGBA8Unorm
            )
        let cachedAnalysis = variantAnalysisKey.flatMap {
            SceneResolvedMaterialVariantAnalysisCache.load(keySHA256: $0)
        }
        let resolvedIntegerCombos: [String: Int]
        if let cachedAnalysis {
            resolvedIntegerCombos = cachedAnalysis.resolvedIntegerCombos
        } else {
            guard let resolved = SceneAuthoredShaderPreparation.resolvedIntegerCombos(
                contract: template.shaderContract, prepared: prepared, combos: template.comboValues,
                inactiveComboProviders: Set(template.inheritedInactiveCombos),
                textureReadiness: readiness, textureFormats: variantKey.resolvedTextureFormats)
            else { throw failure(.shaderPreparationFailed, phase: .preparation) }
            resolvedIntegerCombos = resolved
        }
#if DEBUG
        let canonicalizeStart = CACurrentMediaTime()
#endif
        let compatibilityTargetAdmissionPending = prepared.all.allSatisfy {
            $0.compatibilityTarget == .windowsDX11ShaderModel4
        } && prepared.all.contains {
            !$0.compatibilityMacroDependencies.isEmpty
        }
        let compilerSources: SceneAuthoredShaderBackendCanonicalizer.Pair
        if let cachedAnalysis, !cachedAnalysis.canonicalVertex.isEmpty,
           !cachedAnalysis.canonicalFragment.isEmpty {
            compilerSources = SceneAuthoredShaderBackendCanonicalizer.Pair(
                vertex: cachedAnalysis.canonicalVertex,
                fragment: cachedAnalysis.canonicalFragment
            )
        } else {
            compilerSources = SceneAuthoredShaderBackendCanonicalizer
                .canonicalize(
                    vertex: prepared.vertex.source,
                    fragment: prepared.fragment.source,
                    boundTextureSlots: boundTextureSlots,
                    unboundTextureResolutionSlots: SceneResolvedMaterialShaderSchema.unboundOptionalTextureResolutionSlots(
                        template: template, samplers: seedSamplers, resolvedCombos: resolvedIntegerCombos)
                )
        }
#if DEBUG
        SceneResolvedMaterialVariantCompileProfile.add(
            canonicalize: (CACurrentMediaTime() - canonicalizeStart) * 1000
        )

        let analysisStart = CACurrentMediaTime()
#else

        let analysisStart = 0.0
#endif
        let runtimeLoopBounds: SceneAuthoredShaderRuntimeLoopBounds
        if let cachedAnalysis {
            runtimeLoopBounds = cachedAnalysis.runtimeLoopBounds
        } else {
            runtimeLoopBounds = SceneResolvedMaterialRuntimeLoopBoundResolver
                .resolve(
                    template: template,
                    prepared: prepared
                )
        }
        let activeSamplerNames: Set<String>
        let sourceActiveSamplers: [
            Int: SceneResolvedMaterialShaderSchema.Sampler
        ]
        if let cachedAnalysis {
            activeSamplerNames = cachedAnalysis.activeSamplerNames
            sourceActiveSamplers = cachedAnalysis.sourceActiveSamplers
        } else {
            activeSamplerNames = SceneAuthoredShaderDeadBindingAnalyzer
                .activeSamplerNamesForSchema(
                    vertexSource: compilerSources.vertex,
                    fragmentSource: compilerSources.fragment,
                    runtimeLoopBounds: runtimeLoopBounds,
                    boundTextureSlots: boundTextureSlots
                ) ?? []
            do {
                // Source-proven texture typing reads the prepared source:
                // the canonical pair is a derived compiler input shape, and
                // feeding it here would weld backend lowering details into
                // the semantics layer. Cached analyses keep their stored
                // descriptors instead of recomputing (fail-closed).
                sourceActiveSamplers = try SceneResolvedMaterialShaderSchema
                    .activeSamplers(
                        prepared,
                        activeNames: Set(activeSamplerNames),
                        normalBlendModeIdentifiers: normalBlendIdentifiers(
                            resolvedIntegerCombos
                        ),
                        bindsImageLayerColor: template.bindsImageLayerColor
                    )
            } catch {
                throw failure(.authoredSamplerSchemaInvalid)
            }
        }
        return (
            prepared,
            variantAnalysisKey,
            cachedAnalysis,
            compilerSources,
            compatibilityTargetAdmissionPending,
            analysisStart,
            runtimeLoopBounds,
            resolvedIntegerCombos,
            activeSamplerNames,
            sourceActiveSamplers
        )
    }
}
