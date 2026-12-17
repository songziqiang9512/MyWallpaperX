/// Cross-checks a source-derived color-blend fact against the active material
/// schema and exact graph-input identity before granting product authority.
nonisolated enum SceneResolvedMaterialColorBlendEligibility {
    typealias Graph = SceneAuthoredEffectRenderPlan
    typealias Template = SceneResolvedMaterialTemplate

    static func sourceSlot(
        fragmentSource: String,
        colorTransfer: SceneShaderColorTransfer,
        samplers: [Int: SceneResolvedMaterialShaderSchema.Sampler],
        template: Template,
        implicitFramebufferIdentity: Graph.TextureIdentity?,
        graphInputSourceSlotFacts: [
            Int: SceneResolvedMaterialGraphInputSourceSlotFact
        ] = [:]
    ) -> Int? {
        guard let fact = SceneAuthoredShaderGraphInputColorBlendAnalyzer.analyze(
            fragmentSource: fragmentSource
        ), transfer(colorTransfer, matches: fact) else { return nil }
        let graphFacts = graphInputSourceSlotFacts.isEmpty
            ? SceneResolvedMaterialShaderSchema.graphInputSourceSlotFacts(
                template: template,
                samplers: samplers,
                inputIdentity: implicitFramebufferIdentity,
                sourceColorTransfer: colorTransfer
            ) : graphInputSourceSlotFacts
        guard validated(
            fact: fact,
            samplers: samplers,
            template: template,
            implicitFramebufferIdentity: implicitFramebufferIdentity,
            graphInputSourceSlotFacts: graphFacts
        ) else { return nil }
        return fact.sourceSlot
    }

    static func validated(
        fact: SceneAuthoredShaderGraphInputColorBlendFact,
        samplers: [Int: SceneResolvedMaterialShaderSchema.Sampler],
        template: Template,
        implicitFramebufferIdentity: Graph.TextureIdentity?,
        graphInputSourceSlotFacts: [
            Int: SceneResolvedMaterialGraphInputSourceSlotFact
        ] = [:]
    ) -> Bool {
        let graphFacts = graphInputSourceSlotFacts.isEmpty
            ? SceneResolvedMaterialShaderSchema.graphInputSourceSlotFacts(
                template: template,
                samplers: samplers,
                inputIdentity: implicitFramebufferIdentity
            ) : graphInputSourceSlotFacts
        guard let inputIdentity = implicitFramebufferIdentity,
              inputIdentity.name == nil,
              inputIdentity.kind == .layerSource
                || inputIdentity.kind == .effectOutput,
              let inputRole = Template.GraphTextureRole(
                rawValue: inputIdentity.kind.rawValue
              ), template.graphRole.effectInput == inputRole,
              template.graphRole.effectOutput == .effectOutput,
              template.graphRole.nodeTarget == .effectOutput,
              fact.auxiliaryRedSlots.count <= 1 else {
            return false
        }
        let factSlots = fact.auxiliaryRedSlots.union([fact.sourceSlot])
        guard Set(samplers.keys) == factSlots,
              samplers[fact.sourceSlot]?.mode == .regular,
              fact.auxiliaryRedSlots.allSatisfy({
                samplers[$0]?.mode == .opacityMask
              }), sourceSlotSelectsExactInput(
                fact.sourceSlot,
                inputIdentity: inputIdentity,
                inputRole: inputRole,
                template: template,
                graphInputSourceSlotFacts: graphFacts
              ) else { return false }
        return fact.auxiliaryRedSlots.allSatisfy {
            !slotMaySelectGraphTexture(
                $0,
                template: template,
                graphInputSourceSlotFacts: graphFacts
            )
        }
    }

    static func transfer(
        _ transfer: SceneShaderColorTransfer,
        matches fact: SceneAuthoredShaderGraphInputColorBlendFact
    ) -> Bool {
        switch (fact.alphaOutput, transfer) {
        case let (.preserved, .straightAlphaPreserving(slot)):
            slot == fact.sourceSlot
        case (.opaque, .opaque):
            true
        default:
            false
        }
    }

    static func sourceSlotSelectsExactInput(
        _ slot: Int,
        inputIdentity: Graph.TextureIdentity,
        inputRole: Template.GraphTextureRole,
        template: Template,
        graphInputSourceSlotFacts: [
            Int: SceneResolvedMaterialGraphInputSourceSlotFact
        ]
    ) -> Bool {
        if template.textureSlots.indices.contains(slot),
           let declaration = template.textureSlots[slot] {
            return !declaration.candidates.isEmpty
                && declaration.candidates.allSatisfy {
                    guard case let .graph(identity) = $0.reference else {
                        return false
                    }
                    return identity == inputIdentity
                }
        }
        if template.graphRole.bindings.contains(where: {
            $0.slot == slot && $0.texture == inputRole
        }) {
            return true
        }
        return graphInputSourceSlotFacts[slot]?.inputIdentity == inputIdentity
    }

    static func slotMaySelectGraphTexture(
        _ slot: Int,
        template: Template,
        graphInputSourceSlotFacts: [
            Int: SceneResolvedMaterialGraphInputSourceSlotFact
        ]
    ) -> Bool {
        if template.graphRole.bindings.contains(where: { $0.slot == slot }) {
            return true
        }
        if template.textureSlots.indices.contains(slot),
           template.textureSlots[slot]?.candidates.contains(where: {
               if case .graph = $0.reference { return true }
               return false
           }) == true {
            return true
        }
        return graphInputSourceSlotFacts[slot] != nil
    }
}

nonisolated extension SceneResolvedMaterialVariantCache {
    nonisolated enum SceneEnvironmentDemand {
        case absent
        case unresolved
        case required
    }

    var hasSceneEnvironmentConsumer: Bool { sceneEnvironmentDemand == .required }

    /// Immutable launch demand. Incomplete variants cannot prove absence.
    var sceneEnvironmentDemand: SceneEnvironmentDemand {
        let snapshot = launchEnvelopeCapabilitySnapshot()
        guard snapshot.hasCachedReachability, snapshot.allEntriesReady, !snapshot.variants.isEmpty
        else { return .unresolved }
        let reference = Template.TextureReference.provider(.sceneEnvironment)
        var demand = SceneEnvironmentDemand.absent
        for variant in snapshot.variants {
            for binding in variant.frontendProgram.textureBindings {
                let slot = binding.slot
                guard snapshot.template.textureSlots.indices.contains(slot),
                      let sampler = variant.activeSamplers[slot] else {
                    demand = .unresolved
                    continue
                }
                if Self.selectsSceneEnvironment(template: snapshot.template, sampler: sampler, slot: slot) {
                    return .required
                }
                if snapshot.template.textureSlots[slot]?.candidates.contains(where: { $0.reference == reference }) == true {
                    demand = .unresolved
                }
                if case let .reference(prepared)? = variant.textureSelectionFacts.defaults[slot],
                   prepared.reference == reference {
                    demand = .unresolved
                }
            }
        }
        return demand
    }

    /// Availability may discard only an effect whose cached Program envelope
    /// proves this exact renderer-owned source. Pair/history topology remains
    /// GraphExecutor's independent prerequisite for previous-current fallback.
    func provesEffectLocalSceneEnvironmentTextureFailure(slot: Int) -> Bool {
        guard SceneResolvedMaterialTemplate.samplerSlots.contains(slot) else { return false }
        let snapshot = launchEnvelopeCapabilitySnapshot()
        guard snapshot.hasCachedReachability, snapshot.allEntriesReady,
              snapshot.inputIdentity != nil, !snapshot.variants.isEmpty,
              !snapshot.template.graphRole.bindings.contains(where: { $0.slot == slot })
        else { return false }
        var consumed = false
        for variant in snapshot.variants {
            let bindings = variant.frontendProgram.textureBindings.filter { $0.slot == slot }
            guard let sampler = variant.activeSamplers[slot] else {
                guard bindings.isEmpty else { return false }
                continue
            }
            guard bindings.count == 1,
                  Self.selectsSceneEnvironment(template: snapshot.template, sampler: sampler, slot: slot)
            else { return false }
            consumed = true
        }
        return consumed
    }

    private static func selectsSceneEnvironment(
        template: Template, sampler: SceneResolvedMaterialShaderSchema.Sampler, slot: Int
    ) -> Bool {
        SceneResolvedMaterialShaderSchema.sceneEnvironmentReference(
            template: template, sampler: sampler, slot: slot) != nil
    }

    /// Pointer position is an optional frame provider. Only an envelope whose
    /// every compiled variant actively consumes the spatial-weighted profile's
    /// pointer host value may gate the complete effect as one activation unit.
    var launchEnvelopeProvesSpatialWeightedPointerProvider: Bool {
        let snapshot = launchEnvelopeCapabilitySnapshot()
        guard snapshot.allEntriesReady, !snapshot.variants.isEmpty else {
            return false
        }
        let profiles = Set([
            SceneGenericShaderCapabilityProfile
                .sourceProvenGraphInputSpatialWeightedColorBlend.rawValue,
            SceneGenericShaderCapabilityProfile
                .providerBackedGraphInputSpatialWeightedColorBlend.rawValue,
        ])
        return snapshot.variants.allSatisfy { variant in
            let activeSlots = Set(
                variant.frontendProgram.textureBindings.map(\.slot)
            )
            return profiles.contains(variant.routeDecision.profile)
                && variant.frontendProgram.uniformLayout.fields.contains {
                SceneResolvedMaterialHostUniformSchema.resolve(
                    $0,
                    activeTextureSlots: activeSlots
                ) == .pointerPosition
            }
        }
    }

    /// A finalizer hint may become an effect-local passthrough only when the
    /// complete launch envelope proves either the exact mixed optional/named
    /// slot or the readiness-driven, non-graph color-blend opacity mask.
    func provesEffectLocalOptionalTextureFailure(slot: Int) -> Bool {
        guard SceneResolvedMaterialTemplate.samplerSlots.contains(slot) else { return false }
        if provesEffectLocalUserPropertyTextureFailure(slot: slot) {
            return true
        }
        let snapshot = launchEnvelopeCapabilitySnapshot()
        guard snapshot.hasCachedReachability,
              snapshot.inputIdentity != nil,
              snapshot.allEntriesReady,
              !snapshot.variants.isEmpty,
              let reachableSamplers = snapshot.reachableSamplers?[slot],
              !reachableSamplers.isEmpty,
              reachableSamplers.allSatisfy({
                  $0.mode == .opacityMask && $0.readinessCombo != nil
              }), let declaration = snapshot.template.textureSlots[slot],
              !declaration.candidates.isEmpty,
              declaration.candidates.allSatisfy({ candidate in
                  switch candidate.reference {
                  case .asset, .userProperty:
                      return true
                  case .provider, .graph:
                      return false
                  }
              }), !snapshot.template.graphRole.bindings.contains(where: {
                  $0.slot == slot
              }), snapshot.variants.allSatisfy({ variant in
                  let sampler = variant.activeSamplers[slot]
                  let bindings = variant.frontendProgram.textureBindings.filter {
                      $0.slot == slot
                  }
                  if let sampler {
                      return sampler.mode == .opacityMask
                          && sampler.readinessCombo != nil
                          && bindings.count == 1
                          && bindings[0].channelUse == .redOnly
                  }
                  return bindings.isEmpty
              }) else {
            return false
        }
        return snapshot.variants.contains {
            $0.activeSamplers[slot] != nil
        } && snapshot.variants.contains {
            $0.activeSamplers[slot] == nil
        }
    }

    /// System textures are frame providers rather than material assets. A
    /// typed provider availability failure may skip only the current effect
    /// when the complete launch envelope proves that the failing slot selects
    /// the exact highest-precedence system request. GraphExecutor separately
    /// proves the previous-current pair topology before granting passthrough.
    func provesEffectLocalSystemProviderTextureFailure(slot: Int) -> Bool {
        guard SceneResolvedMaterialTemplate.samplerSlots.contains(slot) else { return false }
        let snapshot = launchEnvelopeCapabilitySnapshot()
        guard snapshot.hasCachedReachability,
              snapshot.inputIdentity != nil,
              snapshot.allEntriesReady,
              !snapshot.variants.isEmpty,
              let reachableSamplers = snapshot.reachableSamplers?[slot],
              !reachableSamplers.isEmpty,
              let declaration = snapshot.template.textureSlots[slot],
              declaration.index == slot,
              let selected = declaration.candidates.last,
              case let .provider(.system(systemProviderName)) =
                selected.reference,
              !snapshot.template.graphRole.bindings.contains(where: {
                  $0.slot == slot
              }) else {
            return false
        }
        if provesExactMixedNamedFallback(
            slot: slot,
            optionalInput: .system(systemProviderName)
        ) {
            return true
        }
        let lowerCandidatesAreStaticAssets = declaration.candidates.dropLast()
            .allSatisfy { candidate in
                  if case .asset = candidate.reference { return true }
                  return false
            }
        guard lowerCandidatesAreStaticAssets else { return false }
        let selectedOrdinal = declaration.candidates.index(
            before: declaration.candidates.endIndex
        )
        let purposes = reachableSamplers.compactMap {
            SceneResolvedMaterialTextureSlotPurpose.fact(
                in: declaration,
                candidateOrdinal: selectedOrdinal,
                sampler: $0
            )?.purpose
        }
        guard purposes.count == reachableSamplers.count,
              Set(purposes).count == 1,
              snapshot.variants.allSatisfy({ variant in
                  let sampler = variant.activeSamplers[slot]
                  let bindings = variant.frontendProgram.textureBindings.filter {
                      $0.slot == slot
                  }
                  if let sampler {
                      return SceneResolvedMaterialTextureSlotPurpose.fact(
                          in: declaration,
                          candidateOrdinal: selectedOrdinal,
                          sampler: sampler
                      )?.reference == selected.reference
                          && bindings.count == 1
                  }
                  return bindings.isEmpty
              }) else {
            return false
        }
        return snapshot.variants.contains {
            $0.activeSamplers[slot] != nil
        }
    }

    /// A user-selected Scene texture has the same optional publication
    /// lifecycle as other typed visual providers. Only the exact two-source
    /// property/named envelope may turn its pending or unavailable state into
    /// an effect-local previous-current fallback.
    func provesEffectLocalUserPropertyTextureFailure(slot: Int) -> Bool {
        guard SceneResolvedMaterialTemplate.samplerSlots.contains(slot) else { return false }
        let snapshot = launchEnvelopeCapabilitySnapshot()
        guard let declaration = snapshot.template.textureSlots[slot],
              let selected = declaration.candidates.last,
              case let .userProperty(request) = selected.reference else {
            return false
        }
        return provesExactMixedNamedFallback(
            slot: slot,
            optionalInput: .userProperty(request.key)
        )
    }

    /// Proves that every reachable sampler and every precompiled launch
    /// variant conserves the exact lower source / higher optional-data
    /// selection. An ingress alias keeps its prepared graph representation;
    /// external named color requires both publication ABIs below.
    func provesExactMixedNamedFallback(
        slot: Int,
        optionalInput expectedInput:
            SceneResolvedMaterialCompiledVariant.MixedProviderSlot.OptionalInput? = nil
    ) -> Bool {
        guard SceneResolvedMaterialTemplate.samplerSlots.contains(slot) else { return false }
        let snapshot = launchEnvelopeCapabilitySnapshot()
        guard snapshot.hasCachedReachability,
              let inputIdentity = snapshot.inputIdentity,
              snapshot.allEntriesReady,
              !snapshot.variants.isEmpty,
              let reachableSamplers = snapshot.reachableSamplers?[slot],
              !reachableSamplers.isEmpty,
              let declaration = snapshot.template.textureSlots[slot],
              declaration.index == slot,
              !snapshot.template.graphRole.bindings.contains(where: {
                  $0.slot == slot
              }) else {
            return false
        }
        let facts = reachableSamplers.compactMap {
            SceneResolvedMaterialMixedProviderSlotFact.resolve(
                in: declaration,
                sampler: $0
            )
        }
        guard facts.count == reachableSamplers.count,
              Set(facts).count == 1,
              let fact = facts.first,
              expectedInput == nil || fact.optionalInput == expectedInput,
              snapshot.variants.allSatisfy({ variant in
                  let sampler = variant.activeSamplers[slot]
                  let bindings = variant.frontendProgram.textureBindings.filter {
                      $0.slot == slot
                  }
                  return sampler == nil ? bindings.isEmpty : bindings.count == 1
              }) else {
            return false
        }
        if snapshot.variants.contains(where: { $0.activeSamplers[slot] != nil }),
           snapshot.variants.allSatisfy({ variant in
               guard variant.activeSamplers[slot] != nil else { return true }
               guard let source = variant.textureSelectionFacts.candidates[slot]?
                    .first?.graphInputSourceFact else { return false }
               return source.slot == slot
                   && source.inputIdentity == inputIdentity
                   && source.selectionProvenance
                    == .authored(declaration.candidates[0].provenance)
           }) {
            return true
        }
        return snapshot.variants.contains(where: {
            let colorInput = $0.frontendProgram.colorBoundary?
                .colorInputSlots.contains(slot)
                ?? $0.premultipliedColorInputSlots.contains(slot)
            return $0.activeSamplers[slot] != nil && colorInput
        }) && snapshot.variants.contains(where: {
            let colorInput = $0.frontendProgram.colorBoundary?
                .colorInputSlots.contains(slot)
                ?? $0.premultipliedColorInputSlots.contains(slot)
            return $0.activeSamplers[slot] != nil && !colorInput
                && $0.preservedChannelsProviderInputSlots.contains(slot)
        })
    }
}
