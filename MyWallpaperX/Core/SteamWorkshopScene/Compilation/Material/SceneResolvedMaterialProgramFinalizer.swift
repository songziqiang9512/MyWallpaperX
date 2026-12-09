import Foundation
import simd

nonisolated struct SceneResolvedMaterialFrameSnapshot {
    typealias Failure = SceneResolvedMaterialFailure

    fileprivate let textureSnapshot: SceneFrameTextureRegistrySnapshot
    fileprivate let dynamicSnapshot: SceneDynamicSnapshot
    fileprivate let frameInputs: SceneAuthoredShaderFrameInputs

    var frameIndex: UInt64 { frameInputs.frameIndex }
    var dynamicGeneration: UInt64 { dynamicSnapshot.generation }

    var audioSpectrum: SceneAuthoredShaderAudioSpectrumInputs {
        frameInputs.audioSpectrum
    }

    var textureRegistrySnapshot: SceneFrameTextureRegistrySnapshot {
        textureSnapshot
    }

    static func validated(
        textureSnapshot: SceneFrameTextureRegistrySnapshot,
        dynamicSnapshot: SceneDynamicSnapshot,
        frameInputs: SceneAuthoredShaderFrameInputs
    ) -> Result<Self, Failure> {
        guard textureSnapshot.frameIndex == dynamicSnapshot.frameIndex,
              dynamicSnapshot.frameIndex == frameInputs.frameIndex else {
            return .failure(.init(
                phase: .invariant,
                code: .frameSnapshotMismatch
            ))
        }
        return .success(.init(
            textureSnapshot: textureSnapshot,
            dynamicSnapshot: dynamicSnapshot,
            frameInputs: frameInputs
        ))
    }

    func finalizationInput(
        layerID: Int = 0,
        renderSize: CGSize,
        modelViewProjection: simd_float4x4,
        layerModelMatrix: simd_float4x4,
        effectOutputModelViewProjection: simd_float4x4,
        effectUnitModelMatrix: simd_float4x4? = nil,
        effectTextureProjectionMatrixInverse: simd_float4x4,
        effectDrawAlpha: Float = 1,
        effectDrawColor: SIMD3<Float> = .init(repeating: 1),
        sourceDrawColor4: SIMD4<Float>? = nil,
        makeSourceTransforms: (() -> SceneAuthoredShaderSourceTransforms?)? = nil,
        implicitFramebufferIdentity: SceneAuthoredEffectRenderPlan.TextureIdentity? = nil,
        vertexCoordinates: SceneShaderQuadCoordinates = .unit,
        vertexInputSize: CGSize? = nil
    ) -> SceneResolvedMaterialFinalizationInput {
        .init(
            layerID: layerID,
            frameSnapshot: self,
            renderSize: renderSize,
            modelViewProjection: modelViewProjection,
            layerModelMatrix: layerModelMatrix,
            effectOutputModelViewProjection: effectOutputModelViewProjection,
            effectUnitModelMatrix: effectUnitModelMatrix,
            effectTextureProjectionMatrixInverse: effectTextureProjectionMatrixInverse,
            effectDrawAlpha: effectDrawAlpha,
            effectDrawColor: effectDrawColor,
            sourceDrawColor4: sourceDrawColor4,
            makeSourceTransforms: makeSourceTransforms,
            implicitFramebufferIdentity: implicitFramebufferIdentity,
            vertexCoordinates: vertexCoordinates,
            vertexInputSize: vertexInputSize
        )
    }

    func replacingTextureSnapshot(
        _ replacement: SceneFrameTextureRegistrySnapshot
    ) -> Self? {
        guard replacement.frameEpoch == textureSnapshot.frameEpoch,
              replacement.frameIndex == textureSnapshot.frameIndex else {
            return nil
        }
        return .init(
            textureSnapshot: replacement,
            dynamicSnapshot: dynamicSnapshot,
            frameInputs: frameInputs
        )
    }

    func overlayingGraphResources(
        _ resources: [
            SceneAuthoredEffectRenderPlan.TextureIdentity: SceneFrameTextureResource
        ]
    ) -> Self? {
        guard let replacement = textureSnapshot.overlayingGraphResources(resources) else {
            return nil
        }
        return replacingTextureSnapshot(replacement)
    }

    func overlayingSceneBackground(
        consumerLayerID: Int,
        resource: SceneFrameTextureResource
    ) -> Self? {
        guard let replacement = textureSnapshot.overlayingSceneBackground(
            consumerLayerID: consumerLayerID,
            resource: resource
        ) else { return nil }
        return replacingTextureSnapshot(replacement)
    }

    func overlayingNamedLayerTarget(
        _ reference: SceneNamedTextureReference,
        resource: SceneFrameTextureResource
    ) -> Self? {
        guard let replacement = textureSnapshot.overlayingNamedLayerTarget(
            reference,
            resource: resource
        ) else { return nil }
        return replacingTextureSnapshot(replacement)
    }

}

nonisolated struct SceneResolvedMaterialFinalizationInput {
    /// Consumer layer identity for same-layer composite provenance.
    let layerID: Int
    fileprivate let frameSnapshot: SceneResolvedMaterialFrameSnapshot
    let renderSize: CGSize
    let modelViewProjection: simd_float4x4
    let layerModelMatrix: simd_float4x4
    let effectOutputModelViewProjection: simd_float4x4
    var effectUnitModelMatrix: simd_float4x4? = nil
    let effectTextureProjectionMatrixInverse: simd_float4x4
    /// Consumer opacity; source capture and named provider alpha remain separate.
    var effectDrawAlpha: Float = 1
    var effectDrawColor: SIMD3<Float> = .init(repeating: 1)
    var sourceDrawColor4: SIMD4<Float>? = nil
    var makeSourceTransforms: (() -> SceneAuthoredShaderSourceTransforms?)? = nil
    /// Current full-frame graph input for shader samplers that explicitly
    /// declare a `framebuffer` or `previous` material alias without an authored
    /// texture binding.
    let implicitFramebufferIdentity: SceneAuthoredEffectRenderPlan.TextureIdentity?
    var vertexCoordinates: SceneShaderQuadCoordinates = .unit
    var vertexInputSize: CGSize? = nil

    var textureSnapshot: SceneFrameTextureRegistrySnapshot {
        frameSnapshot.textureSnapshot
    }

    var dynamicSnapshot: SceneDynamicSnapshot {
        frameSnapshot.dynamicSnapshot
    }

    fileprivate func uniformInputs(usesSourceTransforms: Bool) -> SceneAuthoredShaderUniformInputs {
        .init(
            frameIndex: frameSnapshot.frameInputs.frameIndex,
            renderSize: renderSize,
            screenSize: frameSnapshot.frameInputs.screenSize,
            modelViewProjection: modelViewProjection,
            layerModelMatrix: layerModelMatrix,
            effectUnitModelMatrix: effectUnitModelMatrix,
            effectOutputModelViewProjection:
                effectOutputModelViewProjection,
            effectTextureProjectionMatrixInverse: effectTextureProjectionMatrixInverse,
            effectDrawAlpha: effectDrawAlpha,
            effectDrawColor: effectDrawColor,
            sourceDrawColor4: sourceDrawColor4,
            sourceTransforms: usesSourceTransforms ? makeSourceTransforms?() : nil,
            sceneTime: frameSnapshot.frameInputs.sceneTime,
            dayTime: frameSnapshot.frameInputs.dayTime,
            frameTime: frameSnapshot.frameInputs.frameTime,
            pointerCurrentNDC: frameSnapshot.frameInputs.pointerCurrentNDC,
            pointerPreviousNDC: frameSnapshot.frameInputs.pointerPreviousNDC,
            pointerPrimaryButtonDown:
                frameSnapshot.frameInputs.pointerPrimaryButtonDown,
            parallaxPositionNDC:
                frameSnapshot.frameInputs.parallaxPositionNDC,
            audioSpectrum: frameSnapshot.frameInputs.audioSpectrum,
            lighting: frameSnapshot.frameInputs.lighting,
            vertexCoordinates: vertexCoordinates,
            vertexInputSize: vertexInputSize
        )
    }

}

nonisolated enum SceneResolvedMaterialProgramFinalizer {
    typealias Failure = SceneResolvedMaterialFailure
    typealias Program = SceneResolvedMaterialProgram
    typealias Template = SceneResolvedMaterialTemplate
    typealias PreparedUniformBinding =
        SceneResolvedMaterialPreparedUniformBinding

    /// Compiles the complete uniform ownership table for one shader variant.
    /// Frame finalization must never rediscover whether a field is host,
    /// authored-static, dynamic, or texture metadata.
    static func prepareUniformBindings(
        template: Template,
        fields: [SceneAuthoredShaderUniformLayout.Field],
        activeUniforms: [String: SceneResolvedMaterialShaderSchema.Uniform],
        activeTextureSlots: Set<Int>,
        neutralTextureResolution:
            SceneAuthoredShaderNeutralTextureResolutionFact?,
        usesSourceRasterProjection: Bool = false
    ) throws -> [PreparedUniformBinding] {
        let declarations = Dictionary(uniqueKeysWithValues: template.uniformDeclarations.map {
            ($0.name, $0.value)
        })
        let prepared: [PreparedUniformBinding] = try fields.map { field in
            let schema = activeUniforms[field.name]
            if let host = SceneResolvedMaterialHostUniformSchema.resolve(
                field,
                activeTextureSlots: activeTextureSlots,
                hasEffectContext: template.effectContext != nil,
                usesSourceRasterProjection: usesSourceRasterProjection,
                sourceLighting: template.sourceLighting
            ) {
                let reservedKeys = schema?.materialKeys ?? [field.name]
                guard !reservedKeys.contains(where: { declarations[$0] != nil }) else {
                    throw failure(
                        .uniform,
                        .hostUniformDeclarationConflict,
                        details: [field.name]
                    )
                }
                return .init(field: field, source: .host(host))
            }
            guard !SceneResolvedMaterialHostUniformSchema
                .requiresTextureCompanionHost(field.authoredName),
                  !SceneResolvedMaterialHostUniformSchema.requiresEffectHost(
                      field.authoredName,
                      hasEffectContext: template.effectContext != nil
                  ),
                  !usesSourceRasterProjection || !SceneResolvedMaterialHostUniformSchema.requiresSourceTransformHost(field.authoredName)
            else {
                throw failure(
                    .uniform,
                    .staticUniformBindingInvalid,
                    details: [field.name]
                )
            }
            guard let schema else {
                throw failure(
                    .uniform,
                    .activeUniformSchemaMissing,
                    details: [field.name]
                )
            }
            // The annotated material key is last, after the GLSL identity used for reflection.
            let bindingKey = schema.materialKeys.last ?? field.authoredName
            guard let declaration = declarations[bindingKey] else {
                if template.bindsImageLayerColor, field.authoredName == "g_Color4",
                   field.type == .float4, field.arrayCount == nil,
                   schema.materialKeys == [field.authoredName], schema.defaultValue == nil {
                    return .init(field: field, source: .host(.sourceDrawColor4))
                }
                if let fact = preparedNeutralTextureResolution(
                    field: field,
                    schema: schema,
                    template: template,
                    activeTextureSlots: activeTextureSlots,
                    fact: neutralTextureResolution
                ) {
                    return .init(
                        field: field,
                        source: .neutralMissingTextureResolution(fact)
                    )
                }
                if let source = preparedSelfCompositeTextureResolution(
                    field: field,
                    schema: schema,
                    template: template,
                    activeTextureSlots: activeTextureSlots
                ) {
                    return .init(field: field, source: source)
                }
                guard let fallback = schema.defaultValue,
                      let encoded = SceneResolvedMaterialUniformEncoder.encode(
                          fallback,
                          as: field.type
                      ) else {
                    throw failure(
                        .uniform,
                        .staticUniformBindingInvalid,
                        details: [field.name]
                    )
                }
                return .init(field: field, source: .staticValue(encoded))
            }
            switch declaration {
            case let .staticExact(value):
                guard let encoded = SceneResolvedMaterialUniformProjection
                        .encodeAuthoredStatic(
                            value,
                            schema: schema,
                            field: field
                        ) else {
                    throw failure(
                        .uniform,
                        .staticUniformBindingInvalid,
                        details: [field.name]
                    )
                }
                return .init(field: field, source: .staticValue(encoded))
            case let .dynamic(dynamic):
                guard let contributor = dynamic.primaryValueContributor else {
                    throw failure(
                        .uniform, .uniformContributorPolicyUnproven,
                        details: [field.name]
                    )
                }
                try validateScriptAttachments(
                    dynamic.scriptAttachments,
                    name: field.name
                )
                if case .userProperty = contributor, let type = dynamic.directUserShaderValueType,
                   !SceneResolvedMaterialUniformEncoder.acceptsDynamicType(type, field: field) {
                    let authored = dynamic.authoredFallback.flatMap {
                        SceneResolvedMaterialUniformProjection.encodeAuthoredStatic($0, schema: schema, field: field)
                    }
                    guard let encoded = authored ?? schema.defaultValue.flatMap({
                        SceneResolvedMaterialUniformEncoder.encode($0, as: field.type)
                    }) else {
                        throw failure(.uniform, .staticUniformBindingInvalid, details: [field.name])
                    }
                    return .init(field: field, source: .staticValue(encoded))
                }
                return .init(
                    field: field,
                    source: .dynamic(SceneResolvedMaterialUniformProjection.prepareDynamic(
                        dynamic,
                        contributor: contributor,
                        schema: schema,
                        field: field
                    ))
                )
            }
        }
        if template.bindsImageLayerColor,
           !prepared.contains(where: { $0.source == .host(.sourceDrawColor4) }) {
            throw failure(.uniform, .activeUniformSchemaMissing, details: ["g_Color4"])
        }
        return prepared
    }

    static func finalize(
        _ input: SceneResolvedMaterialFinalizationInput,
        variantCache: SceneResolvedMaterialVariantCache,
        outputStorage: SceneResolvedMaterialProgram.OutputStorage = .color
    ) -> Result<Program, Failure> {
        do {
            let variant: SceneResolvedMaterialCompiledVariant
            switch variantCache.resolveSelection(input) {
            case let .success(value): variant = value
            case let .failure(error): throw error
            }
            let texture = try SceneResolvedMaterialTextureResolver.resolve(
                input,
                textureSlots: variantCache.template.textureSlots,
                variant: variant
            )
            switch outputStorage {
            case .color:
                if let failure = colorSampleFailure(
                    variant: variant,
                    textureSlots: texture.slots
                ) { throw failure }
                guard SceneResolvedMaterialProgramDerivation.hasResolvedColorContract(
                    transfer: texture.frontend.colorTransfer,
                    textureSlots: texture.slots,
                    conditionalGeneratedRGBInputContract:
                        variant.conditionalGeneratedRGBInputContract,
                    associatedOverOverlaySlot:
                        variant.associatedOverOverlaySlot,
                    premultipliedColorInputSlots:
                        variant.premultipliedColorInputSlots,
                    colorBoundary: texture.frontend.colorBoundary
                ) else {
                    throw failure(
                        .color,
                        .colorContractUnproven,
                        details: colorContractFailureDetails(
                            transfer: texture.frontend.colorTransfer,
                            slots: texture.slots
                        )
                    )
                }
            case .scalarRedUnorm, .scalarRedFloat16:
                guard texture.frontend.fragmentOutputChannelUse == .redDefined else {
                    throw failure(.color, .colorContractUnproven)
                }
            case .redGreenUnorm, .redGreenFloat16:
                guard texture.frontend.fragmentOutputChannelUse == .redDefined else {
                    throw failure(.color, .colorContractUnproven)
                }
            case .preservedRGBAUnorm:
                guard texture.frontend.fragmentOutputChannelUse == .redDefined else {
                    throw failure(.color, .colorContractUnproven)
                }
            }
            let uniformInputs = input.uniformInputs(usesSourceTransforms: variant.usesSourceTransforms)
            let uniforms = try resolvedUniforms(
                input,
                uniformInputs: uniformInputs,
                variant: variant,
                slots: texture.slots
            )
            guard let graphRole = effectiveGraphRole(
                variantCache.template.graphRole,
                slots: texture.slots
            ) else {
                throw failure(.invariant, .graphRoleIdentityInvariant)
            }
            guard let program = Program.assemblePrepared(.init(
                textureSlots: texture.slots,
                resolvedUniforms: uniforms,
                graphRole: graphRole,
                outputStorage: outputStorage
            ), prepared: variant.preparedAssembly,
                routeDecision: variant.routeDecision,
                supportsLocalTerminalRaster: variant.supportsLocalTerminalRaster
            ) else {
                throw failure(.invariant, .programAssemblyIdentityInvariant)
            }
            return .success(program)
        } catch let error as Failure {
            return .failure(error)
        } catch {
            return .failure(failure(.invariant, .finalizerUnexpectedFailure))
        }
    }

    private static func effectiveGraphRole(
        _ authored: Template.GraphRole,
        slots: [Program.TextureSlot?]
    ) -> Template.GraphRole? {
        var bindings = authored.bindings
        var bindingBySlot: [Int: Template.GraphBindingRole] = [:]
        for binding in bindings {
            guard bindingBySlot.updateValue(
                binding,
                forKey: binding.slot
            ) == nil else { return nil }
        }
        for slot in slots.compactMap({ $0 }) {
            guard let fact = slot.graphInputSourceFact else {
                continue
            }
            guard case let .graph(identity) = slot.reference,
                  identity == fact.inputIdentity,
                  slot.index == fact.slot,
                  slot.diagnosticSelectionProvenance
                    == fact.selectionProvenance,
                  let texture = Template.GraphTextureRole(
                      rawValue: identity.kind.rawValue
                  ) else { return nil }
            let binding = Template.GraphBindingRole(
                slot: slot.index,
                texture: texture
            )
            if let existing = bindingBySlot[slot.index] {
                guard existing == binding else { return nil }
            } else {
                bindingBySlot[slot.index] = binding
                bindings.append(binding)
            }
        }
        return .init(
            effectInput: authored.effectInput,
            effectOutput: authored.effectOutput,
            nodeTarget: authored.nodeTarget,
            bindings: bindings.sorted { $0.slot < $1.slot }
        )
    }

    private static func resolvedUniforms(
        _ input: SceneResolvedMaterialFinalizationInput,
        uniformInputs: SceneAuthoredShaderUniformInputs,
        variant: SceneResolvedMaterialCompiledVariant,
        slots: [Program.TextureSlot?]
    ) throws -> [Program.ResolvedUniform] {
        var forwardProjectionBytes: Data?
        return try variant.preparedUniformBindings.map { binding in
            let field = binding.field
            switch binding.source {
            case let .host(host):
                let value: Data
                if host == .effectTextureProjectionMatrix,
                   let encoded = forwardProjectionBytes {
                    value = encoded
                } else {
                    switch SceneResolvedMaterialUniformEncoder.resolveHost(
                        host, type: field.type, inputs: uniformInputs, slots: slots
                    ) {
                    case let .encoded(encoded): value = encoded
                    case .inputUnavailable:
                        throw failure(
                            .uniform, .hostUniformInputUnavailable,
                            details: [field.name]
                        )
                    case .invalid:
                        throw failure(
                            .uniform, .hostUniformBindingInvalid,
                            details: [field.name]
                        )
                    }
                }
                if host == .effectTextureProjectionMatrix,
                   forwardProjectionBytes == nil {
                    forwardProjectionBytes = value
                }
                return .init(encodedValue: value)
            case .staticValue:
                return try Program.resolvedAuthoredUniform(binding, snapshot: input.dynamicSnapshot)
            case let .neutralMissingTextureResolution(fact):
                guard let neutral = neutralTextureResolutionUniform(
                    field: field,
                    slots: slots,
                    fact: fact
                ) else {
                    throw failure(
                        .uniform,
                        .staticUniformBindingInvalid,
                        details: [field.name]
                    )
                }
                return neutral
            case let .selfCompositeTextureResolution(_, providerLayerID):
                guard let selfComposite = selfCompositeTextureResolutionUniform(
                    field: field,
                    input: input,
                    providerLayerID: providerLayerID
                ) else {
                    throw failure(
                        .uniform,
                        .staticUniformBindingInvalid,
                        details: [field.name]
                    )
                }
                return selfComposite
            case .dynamic:
                return try Program.resolvedAuthoredUniform(binding, snapshot: input.dynamicSnapshot)
            }
        }
    }

    /// A same-layer composite slot may exist purely as metadata for host
    /// uniforms (e.g. `g_Texture0Resolution`) without any authored sampler.
    /// The layer's graph owns that reference and captures the base composite
    /// at the execution render size, so the resolution uniform encodes that
    /// size directly instead of inventing a texture identity.
    private static func selfCompositeTextureResolutionUniform(
        field: SceneAuthoredShaderUniformLayout.Field,
        input: SceneResolvedMaterialFinalizationInput,
        providerLayerID: Int
    ) -> Program.ResolvedUniform? {
        guard providerLayerID == input.layerID,
              let encoded = SceneResolvedMaterialUniformEncoder.encodeComponents(
                  [
                      input.renderSize.width,
                      input.renderSize.height,
                      input.renderSize.width,
                      input.renderSize.height,
                  ],
                  as: field.type
              )
        else { return nil }
        return .init(encodedValue: encoded)
    }

    private static func neutralTextureResolutionUniform(
        field: SceneAuthoredShaderUniformLayout.Field,
        slots: [Program.TextureSlot?],
        fact: SceneAuthoredShaderNeutralTextureResolutionFact
    ) -> Program.ResolvedUniform? {
        guard slots.indices.contains(fact.resolutionSlot),
              slots[fact.resolutionSlot] == nil,
              let encoded = SceneResolvedMaterialUniformEncoder.encodeComponents(
                  [2, 2, 2, 2],
                  as: field.type
              )
        else { return nil }
        return .init(encodedValue: encoded)
    }

    private static func preparedSelfCompositeTextureResolution(
        field: SceneAuthoredShaderUniformLayout.Field,
        schema: SceneResolvedMaterialShaderSchema.Uniform,
        template: Template,
        activeTextureSlots: Set<Int>
    ) -> PreparedUniformBinding.Source? {
        guard field.type == .float4,
              field.arrayCount == nil,
              field.authoredName == field.name,
              field.name.hasPrefix("g_Texture"),
              field.name.hasSuffix("Resolution"),
              schema.defaultValue == nil,
              schema.materialKeys == [field.name],
              let slot = Int(field.name.dropFirst("g_Texture".count)
                  .dropLast("Resolution".count)),
              (0 ..< 8).contains(slot),
              !activeTextureSlots.contains(slot),
              template.textureSlots.indices.contains(slot),
              let templateSlot = template.textureSlots[slot],
              let terminal = templateSlot.candidates.last,
              case let .provider(.namedLayerTarget(reference)) =
                  terminal.reference,
              reference.variant == .primary else { return nil }
        return .selfCompositeTextureResolution(
            slot: slot,
            providerLayerID: reference.providerLayerID
        )
    }

    private static func preparedNeutralTextureResolution(
        field: SceneAuthoredShaderUniformLayout.Field,
        schema: SceneResolvedMaterialShaderSchema.Uniform,
        template: Template,
        activeTextureSlots: Set<Int>,
        fact: SceneAuthoredShaderNeutralTextureResolutionFact?
    ) -> SceneAuthoredShaderNeutralTextureResolutionFact? {
        guard let fact,
              field.name == fact.resolutionUniformName,
              field.authoredName == fact.resolutionUniformName,
              field.type == .float4,
              field.arrayCount == nil,
              schema.defaultValue == nil,
              schema.materialKeys == [fact.resolutionUniformName],
              template.textureSlots.indices.contains(fact.resolutionSlot),
              template.textureSlots[fact.resolutionSlot] == nil,
              !activeTextureSlots.contains(fact.resolutionSlot)
        else { return nil }
        return fact
    }

    private static func validateScriptAttachments(
        _ attachments: [Template.DynamicUniformScriptAttachment],
        name: String
    ) throws {
        guard attachments.isEmpty else {
            throw failure(.uniform, .uniformScriptAttachmentUnproven, details: [name])
        }
    }

    static func failure(
        _ phase: Failure.Phase, _ code: Failure.Code,
        details: [String] = []
    ) -> Failure {
        .init(phase: phase, code: code, details: details)
    }
}
