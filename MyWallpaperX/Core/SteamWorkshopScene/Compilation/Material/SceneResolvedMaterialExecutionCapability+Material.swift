import Foundation

nonisolated extension SceneResolvedMaterialExecutionCapabilityCatalog {
    nonisolated final class MaterialCapability {
        let key: MaterialKey
        let template: Template
        let variants: SceneResolvedMaterialVariantCache
        let attachmentStorage: SceneResolvedMaterialAttachmentKind
        let targetFormat: SceneGraphRenderTargetPlan.TextureFormat
        private let outputStorage: SceneResolvedMaterialProgram.OutputStorage
        let effectLocalFailureSlots: (
            optionalTexture: Set<Int>,
            sceneEnvironment: Set<Int>,
            systemProvider: Set<Int>
        )

        init(
            key: MaterialKey,
            template: Template,
            variants: SceneResolvedMaterialVariantCache,
            attachmentStorage: SceneResolvedMaterialAttachmentKind,
            targetFormat: SceneGraphRenderTargetPlan.TextureFormat
        ) {
            self.key = key
            self.template = template
            self.variants = variants
            self.attachmentStorage = attachmentStorage
            self.targetFormat = targetFormat
            outputStorage = switch attachmentStorage {
            case .color: .color
            case .scalarRedUnorm: .scalarRedUnorm
            case .redGreenUnorm: .redGreenUnorm
            case .scalarRedFloat16: .scalarRedFloat16
            case .redGreenFloat16: .redGreenFloat16
            case .preservedRGBAUnorm: .preservedRGBAUnorm
            }
            effectLocalFailureSlots = (
                Set((0 ..< 8).filter { variants.provesEffectLocalOptionalTextureFailure(slot: $0) }),
                Set((0 ..< 8).filter { variants.provesEffectLocalSceneEnvironmentTextureFailure(slot: $0) }),
                Set((0 ..< 8).filter { variants.provesEffectLocalSystemProviderTextureFailure(slot: $0) })
            )
        }

        func bindFrame(
            _ input: SceneResolvedMaterialFinalizationInput
        ) -> Result<SceneResolvedMaterialProgram, SceneResolvedMaterialFailure> {
            return SceneResolvedMaterialProgramFinalizer.finalize(
                input, variantCache: variants, outputStorage: outputStorage
            )
        }
    }
}

nonisolated extension SceneResolvedMaterialExecutionCapabilityCatalog.LayerCapability {
    private static func terminalColorNode(
        in stage: SceneResolvedMaterialExecutionCapabilityCatalog.StageCapability
    ) -> SceneAuthoredEffectRenderPlan.Node? {
        let product = stage.product
        guard product.clearFunctions.functions.isEmpty,
              product.graph.renderTargets.isEmpty, product.graph.effects.count == 1,
              product.graph.nodes.count == 1, let node = product.graph.nodes.first,
              node.kind == .material, node.target == product.graph.effects[0].output,
              node.compose == nil else { return nil }
        return node
    }

    nonisolated private enum OrdinaryColorRoute {
        case independent, possible, sampled
    }

    func capturesOrdinaryLayerColor() -> Bool {
        guard isVisibleExecutionRoot, !isGraphOutputProvider,
              sourceRoute == .capturedLayerTexture, dependencyOwnership == .none,
              sceneBackgroundRequirement == nil, !requiresSceneEnvironment,
              !stages.isEmpty else { return false }
        let hasIntermediatePasses = stages.contains { $0.product.graph.nodes.count > 1 }
        guard supportsPlacementSpaceTerminalReplay || hasIntermediatePasses else { return false }
        typealias Identity = SceneAuthoredEffectRenderPlan.TextureIdentity
        var input = Identity.layerSource(layerID: layerID)
        for stage in stages {
            let graph = stage.product.graph
            guard case .resolved = stage.execution, stage.product.clearFunctions.functions.isEmpty,
                  let effect = graph.effects.first, effect.input == input,
                  graph.nodes.last?.target == effect.output else { return false }

            // A possible read blocks data independence without proving terminal color.
            var localColors: [Identity: OrdinaryColorRoute] = [input: .sampled]
            for node in graph.nodes {
                guard node.kind == .material, node.compose == nil || node.compose == .bool(false),
                      let target = node.target, let material = material(for: node),
                      node.bindings.allSatisfy({ localColors[$0.texture] != nil }),
                      let colorRoute = Self.ordinaryEffectColorRoute(
                        material, node: node, input: input, localColors: localColors,
                        requiresSampledColor: hasIntermediatePasses
                      ) else { return false }
                localColors[target] = colorRoute
            }
            guard localColors[effect.output] == .sampled else { return false }
            input = effect.output
        }
        return true
    }

    private static func ordinaryEffectColorRoute(
        _ material: SceneResolvedMaterialExecutionCapabilityCatalog.MaterialCapability,
        node: SceneAuthoredEffectRenderPlan.Node,
        input: SceneAuthoredEffectRenderPlan.TextureIdentity,
        localColors: [SceneAuthoredEffectRenderPlan.TextureIdentity: OrdinaryColorRoute],
        requiresSampledColor: Bool
    ) -> OrdinaryColorRoute? {
        let writesData = material.attachmentStorage != .color
        if writesData, node.target?.kind != .framebuffer || node.conditions != nil { return nil }
        let envelope = material.variants.launchEnvelopeCapabilitySnapshot()
        guard envelope.inputIdentity == input, envelope.allEntriesReady, !envelope.variants.isEmpty else { return nil }
        var allVariantsSampleColor = true
        var anyVariantMayReadColor = false
        for variant in envelope.variants {
            let selections = variant.textureSelectionFacts
            var readsGraphColor = false
            for binding in variant.frontendProgram.textureBindings {
                let slot = binding.slot
                let explicitInput = node.bindings.first { $0.slot == slot }?.texture
                let hasGraphDefault: Bool
                switch selections.defaults[slot] {
                case let .reference(source)?: hasGraphDefault = source.graphInputSourceFact != nil
                case .internalTarget? where (writesData || requiresSampledColor) && explicitInput?.kind != .framebuffer:
                    return nil
                case .internalTarget?, nil: hasGraphDefault = false
                }
                guard hasGraphDefault || selections.candidates[slot]?.contains(where: {
                    $0.graphInputSourceFact != nil
                }) == true || SceneResolvedMaterialColorBlendEligibility.slotMaySelectGraphTexture(
                    slot, template: material.template, graphInputSourceSlotFacts: variant.graphInputSourceSlotFacts
                ) else { continue }
                let identity = explicitInput ?? input
                guard let route = localColors[identity] else { return nil }
                if route != .independent {
                    if writesData { return nil }
                    anyVariantMayReadColor = true
                }
                if identity == input {
                    guard SceneResolvedMaterialColorBlendEligibility.sourceSlotSelectsExactInput(
                            slot, inputIdentity: input, inputRole: material.template.graphRole.effectInput,
                            template: material.template, graphInputSourceSlotFacts: variant.graphInputSourceSlotFacts
                          ), variant.activeSamplers[slot]?.mode == .regular,
                          selections.graphInputPurposes[slot]?.isDataPurpose == false ||
                            selections.candidatePurposes[slot]?.allSatisfy({ $0?.isDataPurpose == false }) == true
                    else { return nil }
                }
                readsGraphColor = readsGraphColor ||
                    (route == .sampled && (!requiresSampledColor || binding.channelUse != .unproven))
            }
            allVariantsSampleColor = allVariantsSampleColor && readsGraphColor
        }
        if allVariantsSampleColor { return .sampled }
        return anyVariantMayReadColor ? .possible : .independent
    }

    func preservesPrivateLayerAlpha() -> Bool {
        guard isVisibleExecutionRoot, !isGraphOutputProvider,
              sourceRoute == .capturedLayerTexture, dependencyOwnership == .none,
              sceneBackgroundRequirement == nil, !requiresSceneEnvironment,
              !stages.isEmpty else { return false }
        var input = SceneAuthoredEffectRenderPlan.TextureIdentity.layerSource(layerID: layerID)
        for stage in stages {
            guard case let .resolved(_, activation) = stage.execution,
                  activation == nil || stage.supportsEffectEntryPassthrough,
                  let node = Self.terminalColorNode(in: stage),
                  stage.product.graph.effects[0].input == input,
                  let material = material(for: node), material.attachmentStorage == .color,
                  material.template.renderState.supportsResolvedMaterialFullscreenOverwrite else { return false }
            let envelope = material.variants.launchEnvelopeCapabilitySnapshot()
            guard envelope.inputIdentity == input, envelope.allEntriesReady, !envelope.variants.isEmpty,
                  envelope.variants.allSatisfy(\.preservesGraphInputAlpha) else { return false }
            input = stage.product.graph.effects[0].output
        }
        return true
    }

    /// Proves a simple color chain whose intermediates follow its real source.
    /// Every possible terminal has the same proven placement contract;
    /// the graph executor preserves inputs across trailing passthroughs.
    static func simpleColorChainCapabilities(
        admitted: SceneResolvedMaterialAdmittedLayer,
        stages: [SceneResolvedMaterialExecutionCapabilityCatalog.StageCapability],
        materials: [SceneResolvedMaterialExecutionCapabilityCatalog.MaterialKey:
            SceneResolvedMaterialExecutionCapabilityCatalog.MaterialCapability],
        dependencyOwnership: SceneResolvedMaterialDependencyOwnership,
        sceneBackgroundRequirement:
            SceneResolvedMaterialExecutionCapabilityCatalog.SceneBackgroundRequirement?
    ) -> (intermediates: Bool, terminal: Bool, placement: Bool) {
        guard admitted.isVisibleExecutionRoot,
              !admitted.isGraphOutputProvider,
              case .capturedLayerTexture = admitted.sourceRoute,
              !stages.isEmpty, !materials.isEmpty else { return (false, false, false) }
        // An admitted raster dependency is a frozen read-only input, just
        // like a static texture. Its publication keeps its own real extent.
        // Special geometry and aggregate ownership retain their existing route.
        switch dependencyOwnership {
        case .none:
            break
        case let .externalPrimary(binding):
            guard binding.kind != .geometryLayer, binding.blendMode == 0 else {
                return (false, false, false)
            }
        case .graphInternal, .externalAggregate:
            return (false, false, false)
        }
        guard stages.allSatisfy({ terminalColorNode(in: $0) != nil }),
              materials.values.allSatisfy({ $0.attachmentStorage == .color }) else {
            return (false, false, false)
        }
        if let background = sceneBackgroundRequirement {
            guard case .none = dependencyOwnership, !background.capturesTextSourcePrefixRGB else {
                return (false, false, false)
            }
            // The graph can sample the existing main attachment into its
            // local pair. A proved placement tail owns any attachment read.
            let canSizeWork = stages.allSatisfy { stage in
                switch stage.execution {
                case .resolved: true
                case .initiallyInactivePassthrough: stage.supportsEffectEntryPassthrough
                case .visualFailurePassthrough: false
                }
            }
            return (canSizeWork, false, false)
        }
        let replay = materials.mapValues { material in
            let snapshot = material.variants.launchEnvelopeCapabilitySnapshot()
            guard snapshot.allEntriesReady, !snapshot.variants.isEmpty else {
                return (terminal: false, placement: false)
            }
            return (terminal: snapshot.variants.allSatisfy {
                $0.frontendProgram.supportsTerminalMaterialReplay
            }, placement: snapshot.variants.allSatisfy {
                $0.frontendProgram.supportsPlacementSpaceTerminalReplay
            })
        }
        // Source sizing and terminal replay are separate capabilities; the
        // pass role supplies normal or admitted additive final blending.
        let lastEffect = stages.last?.product.graph.effects.first?.key
        let lastMaterial = materials.keys.first { $0.effect == lastEffect }
        let intermediates = materials.count == stages.count && stages.allSatisfy {
            if case .resolved = $0.execution { return true }; return false
        } && lastMaterial.flatMap { replay[$0]?.terminal } == true
        return (intermediates, replay.values.allSatisfy(\.terminal),
                replay.values.allSatisfy(\.placement))
    }

    static func placementTails(
        admitted: SceneResolvedMaterialAdmittedLayer,
        stages: [SceneResolvedMaterialExecutionCapabilityCatalog.StageCapability],
        materials: [SceneResolvedMaterialExecutionCapabilityCatalog.MaterialKey:
            SceneResolvedMaterialExecutionCapabilityCatalog.MaterialCapability],
        dependencyOwnership: SceneResolvedMaterialDependencyOwnership,
        sceneBackgroundRequirement: SceneResolvedMaterialExecutionCapabilityCatalog.SceneBackgroundRequirement?,
        usesSourceSizedEffects: Bool
    ) -> [SceneAuthoredEffectRenderPlan.EffectKey: SceneResolvedMaterialExecutionCapabilityCatalog.MaterialKey] {
        guard admitted.isVisibleExecutionRoot, !admitted.isGraphOutputProvider, dependencyOwnership == .none,
              stages.count > 1 else { return [:] }
        let candidates: ArraySlice<SceneResolvedMaterialExecutionCapabilityCatalog.StageCapability>
        if let background = sceneBackgroundRequirement {
            guard usesSourceSizedEffects, admitted.sourceRoute == .capturedLayerTexture,
                  admitted.terminalReplayBlendMode == 0 else { return [:] }
            if background.consumers.count > 1,
               stages.contains(where: { stage in
                   !stage.supportsEffectEntryPassthrough && background.consumers.contains {
                       $0.key.effect == stage.product.graph.effects.first?.key
                   }
               }) { return [:] }
            candidates = stages.dropFirst()
        } else {
            guard admitted.isTransparentCompositionRoot, admitted.sourceRoute == .capturedMainTargetTexture,
                  admitted.terminalReplayBlendMode == 0 || admitted.terminalReplayBlendMode == 31
            else { return [:] }
            candidates = stages.suffix(1)
        }
        return Dictionary(uniqueKeysWithValues: candidates.compactMap { stage in
            guard case .resolved = stage.execution, let node = terminalColorNode(in: stage)
            else { return nil }
            let key = SceneResolvedMaterialExecutionCapabilityCatalog.MaterialKey(
                effect: node.effect, nodeIndex: node.nodeIndex)
            guard let material = materials[key], material.attachmentStorage == .color,
                  material.template.graphRole.effectInput == .effectOutput
            else { return nil }
            let slot = sceneBackgroundRequirement?.consumers.first { $0.key == key }?.slot
            guard sceneBackgroundRequirement == nil || slot != nil else { return nil }
            let snapshot = material.variants.launchEnvelopeCapabilitySnapshot()
            guard snapshot.allEntriesReady, !snapshot.variants.isEmpty,
                  snapshot.variants.allSatisfy({ variant in
                      guard variant.frontendProgram.supportsPlacementSpaceTerminalReplay else { return false }
                      guard let slot else { return true }
                      let read = variant.frontendProgram.attachmentReadVariant
                      return read?.usesSceneProjection == true && read?.sourceSlot == slot
                  }) else { return nil }
            return (key.effect, key)
        })
    }

    /// One source-preserving material may read the current attachment instead
    /// of resampling a captured background. Earlier active stages cannot be
    /// replaced by the original background, so this cohort has one stage.
    static func backgroundAttachmentReplaySupported(
        admitted: SceneResolvedMaterialAdmittedLayer,
        stages: [SceneResolvedMaterialExecutionCapabilityCatalog.StageCapability],
        materials: [SceneResolvedMaterialExecutionCapabilityCatalog.MaterialKey:
            SceneResolvedMaterialExecutionCapabilityCatalog.MaterialCapability],
        dependencyOwnership: SceneResolvedMaterialDependencyOwnership,
        sceneBackgroundRequirement: SceneResolvedMaterialExecutionCapabilityCatalog.SceneBackgroundRequirement?
    ) -> Bool {
        guard admitted.isVisibleExecutionRoot, !admitted.isGraphOutputProvider,
              admitted.sourceRoute == .capturedMainTargetTexture,
              admitted.terminalReplayBlendMode == 0,
              dependencyOwnership == .none, sceneBackgroundRequirement == nil,
              stages.count == 1, materials.count == 1,
              case .resolved = stages[0].execution,
              let node = terminalColorNode(in: stages[0]),
              let material = materials.values.first,
              material.attachmentStorage == .color,
              material.template.graphRole.effectInput == .layerSource,
              material.variants.capturedMainTargetSourceSlot(
                  node: node, effect: stages[0].product.graph.effects[0]) == 0 else { return false }
        let snapshot = material.variants.launchEnvelopeCapabilitySnapshot()
        return snapshot.allEntriesReady && !snapshot.variants.isEmpty
            && snapshot.variants.allSatisfy {
                $0.frontendProgram.supportsTerminalMaterialReplay
                    && $0.frontendProgram.attachmentReadVariant != nil
            }
    }
}
