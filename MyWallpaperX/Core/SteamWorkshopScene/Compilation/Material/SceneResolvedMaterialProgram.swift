import Foundation
import simd

nonisolated struct SceneResolvedMaterialFailure: Error, Equatable {
    nonisolated enum GenericOwnerFailure: String, Equatable {
        /// The generic route owns product output and exposes no shared
        /// rollback for this failure.
        case productOwnerRevoked = "generic-product-owner-revoked"
        /// A migrated profile selected its explicit shared rollback, but that
        /// rollback could not compile. No retained dedicated product owner may
        /// be revived after this point.
        case sharedRollbackExhausted = "generic-shared-rollback-exhausted"
    }

    nonisolated enum EffectLocalVisualFallback: String, Equatable {
        case assetUnavailable = "material-finalizer-asset-unavailable"
        case namedProviderUnavailable = "material-finalizer-named-provider-unavailable"
        case optionalTextureUnavailable =
            "material-finalizer-optional-texture-unavailable"
        case optionalTexturePurposeMismatch =
            "material-finalizer-optional-texture-purpose-mismatch"
        case optionalTextureContentMismatch =
            "material-finalizer-optional-texture-content-mismatch"
        case optionalTextureSamplingUnresolved =
            "material-finalizer-optional-texture-sampling-unresolved"
        case sceneEnvironmentUnavailable =
            "material-finalizer-scene-environment-unavailable"
        case systemProviderUnavailable =
            "material-finalizer-system-provider-unavailable"
        case systemProviderPending =
            "material-finalizer-system-provider-pending"
        case systemProviderPurposeMismatch =
            "material-finalizer-system-provider-purpose-mismatch"
        case systemProviderSamplingUnresolved =
            "material-finalizer-system-provider-sampling-unresolved"
    }

    nonisolated enum Phase: String, Equatable {
        case graph
        case shaderContract
        case preparation
        case texture
        case uniform
        case state
        case frontend
        case color
        case invariant
    }

    nonisolated enum Code: String, Equatable {
        case graphNodeInvalid
        case shaderIdentityMismatch
        case shaderContractInvalid
        case shaderSourceGraphMissing
        case textureSlotsInvalid
        case textureReferenceInvalid
        case userTextureUnknown
        case uniformDeclarationInvalid
        case uniformContributorPolicyUnproven
        case uniformScriptAttachmentUnproven
        case renderStateInvalid
        case resourceSnapshotUnresolved
        case textureBindingInvalid
        case animatedFrameMetadataInvalid
        case texturePurposeUnproven
        case textureMetadataIncomplete
        case shaderPreparationFailed
        case samplerBindingOrderInvalid
        case samplerBindingDuplicateSlot
        case samplerBindingIdentityMismatch
        case samplerInternalTargetUnsupported
        case activePassUnsupported
        case samplerVariantSchemaDivergence
        case authoredSamplerSchemaInvalid
        case shaderFrontendFailed
        case uniformBindingInvalid
        case activeUniformSchemaMissing
        case staticUniformBindingInvalid
        case hostUniformDeclarationConflict
        case hostUniformBindingInvalid
        case hostUniformInputUnavailable
        case dynamicUniformBindingInvalid
        case colorContractUnproven
        case frameSnapshotMismatch
        case identityInvariant
        case variantSelectionReachabilityIdentityInvariant
        case variantSelectionKeyInvariant
        case variantSelectionUnexpectedFailure
        case finalizerUnexpectedFailure
        case textureReadinessIdentityInvariant
        case textureVariantKeyIdentityInvariant
        case graphRoleIdentityInvariant
        case programAssemblyIdentityInvariant
    }

    let phase: Phase
    let code: Code
    let slot: Int?
    let provenance: SceneResolvedMaterialNode.TextureProvenance?
    /// A typed local-failure hint, never standalone fallback authority.
    /// GraphExecutor must still prove the exact shared capability profile,
    /// optional sampler role, pair topology and previous-current rollback.
    let effectLocalVisualFallback: EffectLocalVisualFallback?
    /// Typed product-owner authority propagated from generic artifact routing.
    /// This is separate from bounded diagnostic strings so owner revocation
    /// cannot be inferred from compiler prose.
    let genericOwnerFailure: GenericOwnerFailure?
    let boundedDetails: [String]

    init(
        phase: Phase,
        code: Code,
        slot: Int? = nil,
        provenance: SceneResolvedMaterialNode.TextureProvenance? = nil,
        effectLocalVisualFallback: EffectLocalVisualFallback? = nil,
        genericOwnerFailure: GenericOwnerFailure? = nil,
        details: [String] = []
    ) {
        self.phase = phase
        self.code = code
        self.slot = slot
        self.provenance = provenance
        self.effectLocalVisualFallback = effectLocalVisualFallback
        self.genericOwnerFailure = genericOwnerFailure
        boundedDetails = details.prefix(8).map { String($0.prefix(160)) }
    }

    func withGenericOwnerFailure(
        _ failure: GenericOwnerFailure?
    ) -> Self {
        guard let failure, genericOwnerFailure == nil else { return self }
        return .init(
            phase: phase,
            code: code,
            slot: slot,
            provenance: provenance,
            effectLocalVisualFallback: effectLocalVisualFallback,
            genericOwnerFailure: failure,
            details: boundedDetails
        )
    }

    var mapsToGenericOwnerRevokedVisualFailure: Bool {
        switch genericOwnerFailure {
        case .productOwnerRevoked?:
            true
        case .sharedRollbackExhausted?:
            code == .shaderFrontendFailed
        case nil:
            false
        }
    }
}

/// Static authored facts. Runtime texture metadata, readiness, purpose and
/// concrete dynamic values enter only while finalizing one immutable Program.
nonisolated struct SceneResolvedMaterialTemplate {
    static let slotCounts = 8...10
    static let samplerSlots = 0..<slotCounts.upperBound

    typealias Graph = SceneAuthoredEffectRenderPlan

    nonisolated struct EffectContext: Hashable {
        let key: Graph.EffectKey
        let input: Graph.TextureIdentity
    }

    nonisolated struct UserPropertyRequest: Hashable { let key: String }

    nonisolated enum KnownProviderRequest: Hashable {
        case system(String)
        case namedLayerTarget(SceneNamedTextureReference)
        case sceneBackground(consumerLayerID: Int)
        case sceneEnvironment
    }

    nonisolated enum TextureReference: Hashable {
        case asset(SceneVFSAssetPath)
        case userProperty(UserPropertyRequest)
        case provider(KnownProviderRequest)
        case graph(SceneAuthoredEffectRenderPlan.TextureIdentity)
    }

    nonisolated struct TextureCandidate: Hashable {
        let reference: TextureReference
        let provenance: SceneResolvedMaterialNode.TextureProvenance
    }

    nonisolated struct TextureSlot: Hashable {
        let index: Int
        /// Resolver precedence from low to high. The last candidate is the
        /// selected override; earlier entries are provenance, not load fallback.
        let candidates: [TextureCandidate]
    }

    nonisolated struct Combo: Hashable { let name: String; let value: Int }

    nonisolated struct SourceLighting {
        let pointCount: Int
        let spotCount: Int
    }

    nonisolated struct StaticUniformValue: Hashable {
        let valueKind: String
        let componentBitPatterns: [UInt64]
        let authoredBindingKeys: [String]
        /// True only when the original authored token parsed in full as one
        /// finite scalar. Lowered components alone cannot prove that malformed
        /// trailing tokens were not discarded.
        let authoredScalarProjectionProven: Bool

        init(
            valueKind: String,
            componentBitPatterns: [UInt64],
            authoredBindingKeys: [String],
            authoredScalarProjectionProven: Bool = false
        ) {
            self.valueKind = valueKind
            self.componentBitPatterns = componentBitPatterns
            self.authoredBindingKeys = authoredBindingKeys
            self.authoredScalarProjectionProven =
                authoredScalarProjectionProven
        }
    }

    nonisolated enum DynamicUniformSource: Hashable {
        case userProperty(String)
        case timeline
        case sceneScript
    }

    nonisolated enum DynamicUniformScriptAttachment: Hashable {
        case unproven
    }

    nonisolated struct DynamicUniform: Hashable {
        let target: SceneDynamicTarget
        /// Proven value producers stay separate from SceneScript attachments.
        /// An unproven attachment may still produce a value and must fail closed.
        let valueContributors: [DynamicUniformSource]
        let scriptAttachments: [DynamicUniformScriptAttachment]
        let authoredFallback: StaticUniformValue?
        let authoredBindingKeys: [String]
        var directUserShaderValueType: SceneDynamicValueType? = nil

        var primaryValueContributor: DynamicUniformSource? {
            if valueContributors.count == 1 { return valueContributors[0] }
            if valueContributors.count == 2,
               valueContributors[0] == .timeline,
               valueContributors[1] == .sceneScript { return .sceneScript }
            return nil
        }
    }

    nonisolated enum UniformValue: Hashable {
        case staticExact(StaticUniformValue)
        case dynamic(DynamicUniform)
    }

    nonisolated struct UniformDeclaration: Hashable {
        let name: String
        let value: UniformValue
    }

    nonisolated enum GraphTextureRole: String, Hashable {
        case layerSource
        case effectOutput
        case framebuffer
    }

    nonisolated struct GraphBindingRole: Hashable {
        let slot: Int
        let texture: GraphTextureRole
    }

    nonisolated struct GraphRole: Hashable {
        let effectInput: GraphTextureRole
        let effectOutput: GraphTextureRole
        let nodeTarget: GraphTextureRole
        let bindings: [GraphBindingRole]
    }

    nonisolated struct DiagnosticProvenance: Equatable {
        nonisolated struct TextureSource: Equatable {
            let slot: Int
            let candidateIndex: Int
            let provenance: SceneResolvedMaterialNode.TextureProvenance
            let authoredValue: String
        }
        nonisolated struct UniformSource: Equatable {
            let name: String
            let rawValue: String?
            let authoredBindingKeys: [String]
        }
        let nodeIndex: Int
        let authoredShaderPath: String
        let contractIdentity: String
        let contractCanonicalSHA256: String
        let textureSources: [TextureSource]
        let uniformSources: [UniformSource]
    }

    /// Always eight entries; authored holes remain nil.
    let textureSlots: [TextureSlot?]
    var hasAuthoredSceneEnvironmentCandidate: Bool {
        textureSlots.contains { slot in
            slot?.candidates.contains { $0.reference == .provider(.sceneEnvironment) } == true
        }
    }
    let combos: [Combo]
    let inheritedInactiveCombos: [String]
    let uniformDeclarations: [UniformDeclaration]
    let renderState: SceneMaterialRenderState
    let graphRole: GraphRole
    /// Exact authored effect ingress retained for source-derived graph-input
    /// facts. GraphTextureRole alone deliberately cannot distinguish another
    /// layer, a named target, or a non-contiguous effect output.
    let effectContext: EffectContext?
    let bindsImageLayerColor: Bool
    let usesPuppetAtlas: Bool
    let sourceLighting: SourceLighting?
    /// Host-selected author-language compatibility for this one immutable
    /// Program candidate. Resource reachability and final compilation must
    /// consume this exact value rather than choosing a target independently.
    let compatibilityTarget: SceneShaderCompatibilityTarget
    let shaderContract: SceneShaderContract
    let diagnosticProvenance: DiagnosticProvenance

    var comboValues: [String: Int] {
        combos.reduce(into: [:]) { $0[$1.name] = $1.value }
    }

    var sourceWithoutReflection: Self? {
        guard sourceLighting != nil, !inheritedInactiveCombos.contains("REFLECTION"),
              combos.first(where: { $0.name == "REFLECTION" }).map({ $0.value > 0 }) != false else { return nil }
        let unreflected = combos.filter { $0.name != "REFLECTION" } + [Combo(name: "REFLECTION", value: 0)]
        return Self(textureSlots: textureSlots, combos: unreflected.sorted { $0.name < $1.name },
            inheritedInactiveCombos: inheritedInactiveCombos,
            uniformDeclarations: uniformDeclarations, renderState: renderState, graphRole: graphRole,
            effectContext: effectContext, bindsImageLayerColor: bindsImageLayerColor, usesPuppetAtlas: usesPuppetAtlas, sourceLighting: sourceLighting,
            compatibilityTarget: compatibilityTarget, shaderContract: shaderContract, diagnosticProvenance: diagnosticProvenance)
    }

    static func validated(
        textureSlots: [TextureSlot?],
        combos: [Combo],
        inheritedInactiveCombos: Set<String> = [],
        uniformDeclarations: [UniformDeclaration],
        renderState: SceneMaterialRenderState,
        graphRole: GraphRole,
        effectContext: EffectContext? = nil,
        bindsImageLayerColor: Bool = false, usesPuppetAtlas: Bool = false,
        sourceLighting: SourceLighting? = nil,
        compatibilityTarget: SceneShaderCompatibilityTarget = .unprofiledMetal,
        shaderContract: SceneShaderContract,
        diagnosticProvenance: DiagnosticProvenance
    ) -> Self? {
        guard SceneResolvedMaterialTemplate.slotCounts.contains(textureSlots.count),
              textureSlots.enumerated().allSatisfy({ index, slot in
                  slot.map { $0.index == index && !$0.candidates.isEmpty } ?? true
              }),
              Set(combos.map(\.name)).count == combos.count,
              combos.allSatisfy({ !$0.name.isEmpty }),
              inheritedInactiveCombos.allSatisfy({ !$0.isEmpty }),
              inheritedInactiveCombos.isDisjoint(with: combos.map(\.name)),
              Set(uniformDeclarations.map(\.name)).count == uniformDeclarations.count,
              uniformDeclarations.allSatisfy({ !$0.name.isEmpty }),
              graphRole.bindings.allSatisfy({ textureSlots.indices.contains($0.slot) }),
              Set(graphRole.bindings.map(\.slot)).count == graphRole.bindings.count
        else { return nil }
        return Self(
            textureSlots: textureSlots,
            combos: combos.sorted { $0.name < $1.name },
            inheritedInactiveCombos: inheritedInactiveCombos.sorted(),
            uniformDeclarations: uniformDeclarations.sorted { $0.name < $1.name },
            renderState: renderState,
            graphRole: graphRole,
            effectContext: effectContext,
            bindsImageLayerColor: bindsImageLayerColor, usesPuppetAtlas: usesPuppetAtlas,
            sourceLighting: sourceLighting,
            compatibilityTarget: compatibilityTarget,
            shaderContract: shaderContract,
            diagnosticProvenance: diagnosticProvenance
        )
    }

    private init(
        textureSlots: [TextureSlot?], combos: [Combo],
        inheritedInactiveCombos: [String],
        uniformDeclarations: [UniformDeclaration], renderState: SceneMaterialRenderState,
        graphRole: GraphRole,
        effectContext: EffectContext?,
        bindsImageLayerColor: Bool, usesPuppetAtlas: Bool,
        sourceLighting: SourceLighting?,
        compatibilityTarget: SceneShaderCompatibilityTarget,
        shaderContract: SceneShaderContract,
        diagnosticProvenance: DiagnosticProvenance
    ) {
        self.textureSlots = textureSlots
        self.combos = combos
        self.inheritedInactiveCombos = inheritedInactiveCombos
        self.uniformDeclarations = uniformDeclarations
        self.renderState = renderState
        self.graphRole = graphRole
        self.effectContext = effectContext
        self.bindsImageLayerColor = bindsImageLayerColor
        self.usesPuppetAtlas = usesPuppetAtlas
        self.sourceLighting = sourceLighting
        self.compatibilityTarget = compatibilityTarget
        self.shaderContract = shaderContract
        self.diagnosticProvenance = diagnosticProvenance
    }
}

/// Classifies the authored shape of a direct user-property value wrapper.
/// Unknown keys remain loss-preserving metadata; keys with producer semantics
/// stay fail-closed until their producer is modeled by the shared Program.
nonisolated enum SceneResolvedMaterialDirectUserBindingContract {
    typealias Template = SceneResolvedMaterialTemplate

    private static let requiredKeys: Set<String> = ["user", "value"]
    private static let producerKeys: Set<String> = [
        "animation", "script", "scriptproperties",
    ]

    static func matches(
        dynamic: Template.DynamicUniform,
        fallback: Template.StaticUniformValue
    ) -> Bool {
        let keys = dynamic.authoredBindingKeys
        guard keys == fallback.authoredBindingKeys else { return false }
        let keySet = Set(keys)
        return keySet.count == keys.count
            && requiredKeys.isSubset(of: keySet)
            && keySet.isDisjoint(with: producerKeys)
    }
}

/// One fully resolved material pass for one immutable resource/dynamic snapshot.
nonisolated struct SceneResolvedMaterialProgram {
    nonisolated enum OutputStorage: Hashable {
        case color
        case scalarRedUnorm
        case redGreenUnorm
        case scalarRedFloat16
        case redGreenFloat16
        case preservedRGBAUnorm
    }

    nonisolated enum OutputContract: Hashable {
        case color(SceneShaderColorContract)
        case scalarRedUnorm
        case redGreenUnorm
        case scalarRedFloat16
        case redGreenFloat16
        case preservedRGBAUnorm
    }

    nonisolated enum HostUniform: Hashable {
        case renderSize, modelViewProjection, modelViewProjectionInverse
        case vertexCoordinates01, vertexCoordinates23
        case premultipliedColorInputMask
        case effectDrawAlpha
        case effectDrawColor, effectDrawColor4, sourceDrawColor4
        case sourceModel, sourceNormalModel, sourceViewProjection, sourceEyePosition, sourceRasterProjection
        case sourceModelViewProjection, sourceModelViewProjectionInverse
        case textureReductionScale
        case layerModelMatrix
        case effectModelMatrix
        case lightsPosition, lightsColorPremultiplied, lightAmbientColor
        case sourceDirectLight(SceneAuthoredShaderHostArrayShape.ModernLightField)
        case effectModelViewProjection
        case effectTextureProjectionMatrix
        case effectTextureProjectionMatrixInverse
        case time, dayTime, frameTime
        case pointerPosition, pointerPositionLast, pointerState
        case parallaxPosition, screen
        case texelSize(scaleBitPattern: UInt64)
        case textureResolution(slot: Int)
        case textureMipLevelCount(slot: Int)
        case textureRotation(slot: Int)
        case textureTranslation(slot: Int)
        case audioSpectrumLeft(count: Int)
        case audioSpectrumRight(count: Int)
    }

    nonisolated enum DynamicSourceKind: Hashable { case userProperty, timeline, sceneScript }

    nonisolated enum TextureSelectionProvenance: Hashable {
        case authored(SceneResolvedMaterialNode.TextureProvenance)
        case shaderDefault
        case implicitFramebuffer
        case materialGraphInputAlias
        case dormantUnresolvedMaterialGraphInput
    }

    nonisolated enum UniformSourceSchema: Hashable {
        case host(HostUniform)
        case staticValue
        case dynamic(DynamicSourceKind)
        case neutralMissingTextureResolution(
            SceneAuthoredShaderNeutralTextureResolutionFact
        )
    }

    nonisolated struct ResolvedUniform {
        let encodedValue: Data
        var resolvedSource: SceneDynamicSource? = nil
    }

    nonisolated struct TextureSlot {
        let index: Int
        let reference: SceneResolvedMaterialTemplate.TextureReference
        let registryIdentity: SceneFrameTextureIdentity
        /// Audit-only origin. Cache identities intentionally describe the
        /// selected executable atom rather than how that atom was selected.
        let diagnosticSelectionProvenance: TextureSelectionProvenance
        let graphInputSourceFact:
            SceneResolvedMaterialGraphInputSourceSlotFact?
        let expectedPurpose: SceneTextureLoadPurpose
        let resource: SceneFrameTextureResource

        init(
            index: Int,
            reference: SceneResolvedMaterialTemplate.TextureReference,
            registryIdentity: SceneFrameTextureIdentity,
            diagnosticSelectionProvenance: TextureSelectionProvenance,
            graphInputSourceFact:
                SceneResolvedMaterialGraphInputSourceSlotFact? = nil,
            expectedPurpose: SceneTextureLoadPurpose,
            resource: SceneFrameTextureResource
        ) {
            self.index = index
            self.reference = reference
            self.registryIdentity = registryIdentity
            self.diagnosticSelectionProvenance = diagnosticSelectionProvenance
            self.graphInputSourceFact = graphInputSourceFact
            self.expectedPurpose = expectedPurpose
            self.resource = resource
        }
    }

    /// Current frame facts. Static shader/ABI facts come only from a validated
    /// PreparedAssembly; callers cannot replace them while binding a frame.
    nonisolated struct FrameAssemblyInput {
        let textureSlots: [TextureSlot?]
        let resolvedUniforms: [ResolvedUniform]
        let graphRole: SceneResolvedMaterialTemplate.GraphRole
        let outputStorage: OutputStorage
    }

    nonisolated struct Derived {
        let preparedAssembly: PreparedAssembly
        let uniformBytes: Data
        let outputContract: OutputContract
        let semanticIdentity: SemanticIdentity
        let exactIdentity: ExactIdentity
    }

    let preparedAssembly: PreparedAssembly
    var preparedShader: SceneShaderPreparedProgram { preparedAssembly.preparedShader }
    let routeDecision: SceneGenericShaderRouteDecision?
    var frontendProgram: SceneAuthoredShaderProgram { preparedAssembly.frontendProgram }
    let supportsLocalTerminalRaster: Bool
    let textureSlots: [TextureSlot?]
    let resolvedUniforms: [ResolvedUniform]
    let uniformBytes: Data
    var renderState: SceneMaterialRenderState { preparedAssembly.renderState }
    let outputContract: OutputContract
    let semanticIdentity: SemanticIdentity
    let exactIdentity: ExactIdentity
    var runtimeLoopBounds: SceneAuthoredShaderRuntimeLoopBounds {
        preparedAssembly.runtimeLoopBounds
    }

    static func assemblePrepared(
        _ frame: FrameAssemblyInput,
        prepared: PreparedAssembly,
        routeDecision: SceneGenericShaderRouteDecision,
        supportsLocalTerminalRaster: Bool = false
    ) -> Self? {
        guard let derived = SceneResolvedMaterialProgramDerivation.derive(
            frame, prepared: prepared
        ) else { return nil }
        return Self(frame: frame, derived: derived, routeDecision: routeDecision,
                    supportsLocalTerminalRaster: supportsLocalTerminalRaster)
    }

    /// Replays the same finalized values at terminal raster density. Logical
    /// render size, texture identities, selected variant and source bindings
    /// remain frozen; only placement matrices and their exact bytes change.
    func terminalReplay(unitModelViewProjection: simd_float4x4) -> Self? {
        let bindings = preparedAssembly.preparedUniformBindings
        guard frontendProgram.supportsTerminalMaterialReplay,
              let sizeIndex = bindings.firstIndex(where: { $0.source == .host(.renderSize) }),
              bindings.contains(where: { $0.source == .host(.modelViewProjection) })
        else { return nil }
        let size = resolvedUniforms[sizeIndex].encodedValue.withUnsafeBytes {
            $0.loadUnaligned(as: SIMD2<Float>.self)
        }
        guard size.x.isFinite, size.y.isFinite, size.x > 0, size.y > 0 else {
            return nil
        }
        let matrix = unitModelViewProjection * simd_float4x4(diagonal:
            SIMD4<Float>(1 / size.x, 1 / size.y, 1, 1))
        func finite(_ value: simd_float4x4) -> Bool {
            (0..<4).allSatisfy { column in
                (0..<4).allSatisfy { value[column][$0].isFinite }
            }
        }
        guard finite(matrix) else { return nil }
        var inverse = matrix_identity_float4x4
        if bindings.contains(where: { $0.source == .host(.modelViewProjectionInverse) }) {
            inverse = simd_inverse(matrix)
            guard finite(inverse) else { return nil }
        }
        var replacementBytes = uniformBytes
        var replacementUniforms: [ResolvedUniform] = []
        for (binding, uniform) in zip(bindings, resolvedUniforms) {
            var replacement: simd_float4x4
            switch binding.source {
            case .host(.modelViewProjection): replacement = matrix
            case .host(.modelViewProjectionInverse): replacement = inverse
            default:
                replacementUniforms.append(uniform)
                continue
            }
            let field = binding.field
            let encoded = withUnsafeBytes(of: &replacement) { Data($0) }
            replacementBytes.replaceSubrange(
                field.offset ..< field.offset + field.storageByteSize, with: encoded)
            replacementUniforms.append(.init(encodedValue: encoded))
        }
        return Self(replaying: self, uniforms: replacementUniforms,
                    bytes: replacementBytes)
    }

    private init(replaying program: Self, uniforms: [ResolvedUniform], bytes: Data) {
        preparedAssembly = program.preparedAssembly
        routeDecision = program.routeDecision
        supportsLocalTerminalRaster = program.supportsLocalTerminalRaster
        textureSlots = program.textureSlots
        resolvedUniforms = uniforms
        uniformBytes = bytes
        outputContract = program.outputContract
        semanticIdentity = program.semanticIdentity
        exactIdentity = .init(
            semanticIdentity: semanticIdentity,
            prepared: program.exactIdentity.prepared,
            textureSlots: program.exactIdentity.textureSlots,
            uniformBytes: bytes,
            dynamicUniforms: program.exactIdentity.dynamicUniforms)
    }

    private init(
        frame: FrameAssemblyInput,
        derived: Derived,
        routeDecision: SceneGenericShaderRouteDecision? = nil,
        supportsLocalTerminalRaster: Bool
    ) {
        preparedAssembly = derived.preparedAssembly
        self.routeDecision = routeDecision
        self.supportsLocalTerminalRaster = supportsLocalTerminalRaster
        textureSlots = frame.textureSlots
        resolvedUniforms = frame.resolvedUniforms
        uniformBytes = derived.uniformBytes
        outputContract = derived.outputContract
        semanticIdentity = derived.semanticIdentity
        exactIdentity = derived.exactIdentity
    }
}

/// One typed source fact for an active sampler that consumes the exact
/// renderer-owned ingress of its authored effect. This is classification only:
/// frame publication, purpose, generation, sampling and target safety remain
/// owned by the normal texture resolver and GraphExecutor gates.
nonisolated struct SceneResolvedMaterialGraphInputSourceSlotFact: Hashable {
    typealias Graph = SceneAuthoredEffectRenderPlan

    nonisolated enum Provenance: String, Hashable {
        case explicitMaterialAlias
        case implicitMissingAlias
        case dormantUnresolvedMaterialAlias
        case sameLayerCompositeDefault
    }

    let slot: Int
    let inputIdentity: Graph.TextureIdentity
    let provenance: Provenance
    let selectionProvenance:
        SceneResolvedMaterialProgram.TextureSelectionProvenance

    var diagnosticIdentity: String {
        let effect = inputIdentity.effect.map {
            "\($0.layerID):\($0.effectIndex):\($0.descriptorID)"
        } ?? "-"
        return [
            "slot\(slot)", provenance.rawValue, inputIdentity.kind.rawValue,
            String(inputIdentity.layerID), effect, inputIdentity.name ?? "-",
        ].joined(separator: ":")
    }
}
