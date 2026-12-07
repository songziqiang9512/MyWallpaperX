import Foundation

nonisolated extension SceneResolvedMaterialShaderSchema {
    typealias Graph = SceneAuthoredEffectRenderPlan

    nonisolated private struct ReachabilityVariantKey: Hashable {
        let readinessMask: UInt8
        let textureFormats: [SceneShaderTextureFormat?]
    }

    /// Enumerates the bounded readiness fixed points that launch admission can
    /// reach. The union is used only to preload typed resources; frame-time
    /// variant selection still resolves one exact immutable Program.
    nonisolated static func reachableSamplers(
        _ template: Template,
        textureFormatSlots: Set<Int>,
        implicitFramebufferIdentity: Graph.TextureIdentity?,
        textureFormatProfiles: [[Int: SceneShaderTextureFormat]]? = nil,
        sourceFormats: [Int: SourceFormatFact] = [:],
        seedSamplers: [Int: Sampler]? = nil
    ) throws -> [Int: Set<Sampler>] {
        let profiles = try textureFormatProfiles
            ?? exhaustiveTextureFormatProfiles(textureFormatSlots: textureFormatSlots, sourceFormats: sourceFormats)
        guard !profiles.isEmpty else { throw Issue.sampler("texture-format-envelope") }
        var cache: [ReachabilityVariantKey: [Int: Sampler]] = [:]
        func samplers(
            for mask: UInt8,
            textureFormats: [Int: SceneShaderTextureFormat]
        ) throws -> [Int: Sampler] {
            let formatSlots = (0 ..< 8).map { textureFormats[$0] }
            let key = ReachabilityVariantKey(
                readinessMask: mask,
                textureFormats: formatSlots
            )
            if let cached = cache[key] { return cached }
            let readiness = Dictionary(uniqueKeysWithValues: (0 ..< 8).map {
                ($0, mask & (UInt8(1) << UInt8($0)) != 0)
            })
            let prepared: SceneShaderPreparedProgram
            switch SceneAuthoredShaderPreparation.prepareShaderStages(
                contract: template.shaderContract,
                compatibilityTarget: template.compatibilityTarget,
                combos: template.comboValues,
                inactiveComboProviders: Set(template.inheritedInactiveCombos),
                textureReadiness: readiness,
                textureFormats: textureFormats
            ) {
            case let .accepted(value): prepared = value
            case let .rejected(failure):
                throw Issue.sampler(
                    (["reachable-variant", failure.phase.rawValue, failure.code.rawValue]
                        + failure.details).joined(separator: ":")
                )
            case .notApplicable:
                throw Issue.sampler("reachable-variant:not-applicable")
            }
            let result = try activeSamplers(
                prepared,
                runtimeLoopBounds: SceneResolvedMaterialRuntimeLoopBoundResolver.resolve(
                    template: template,
                    prepared: prepared
                ),
                boundTextureSlots: Set(template.textureSlots.indices.filter {
                    template.textureSlots[$0] != nil
                }),
                bindsImageLayerColor: template.bindsImageLayerColor
            )
            cache[key] = result
            return result
        }

        let bootstrap = try seedSamplers ?? unconditionalSamplers(template)
        var reachable: [Int: Set<Sampler>] = [:]
        for availability in launchAvailabilityMasks(template, seedSamplers: bootstrap) {
            var active = bootstrap
            var seen: Set<UInt8> = []
            var stable = false
            for _ in 0 ..< 8 {
                let mask = try readinessMask(
                    template,
                    samplers: active,
                    availability: availability,
                    implicitFramebufferIdentity: implicitFramebufferIdentity
                )
                guard seen.insert(mask).inserted else {
                    throw Issue.sampler("readiness-cycle")
                }
                let variants = try profiles.map {
                    try samplers(for: mask, textureFormats: $0)
                }
                guard let representative = variants.first,
                      variants.dropFirst().allSatisfy({ $0 == representative })
                else {
                    throw Issue.sampler("texture-format-schema-divergence")
                }
                active = representative
                for variant in variants {
                    for (slot, sampler) in variant {
                        reachable[slot, default: []].insert(sampler)
                    }
                }
                let next = try readinessMask(
                    template,
                    samplers: active,
                    availability: availability,
                    implicitFramebufferIdentity: implicitFramebufferIdentity
                )
                if next == mask {
                    stable = true
                    break
                }
            }
            guard stable else { throw Issue.sampler("readiness-budget") }
        }
        return reachable
    }

    nonisolated enum SourceFormatFact: Hashable {
        case texture(SceneShaderTextureFormat)
        case unbound
    }

    static func sourceFormatFacts(
        _ template: Template,
        requirements: TextureFormatRequirements,
        format: (SceneVFSAssetPath) -> SceneShaderTextureFormat?
    ) -> [Int: SourceFormatFact] {
        var facts: [Int: SourceFormatFact] = [:]
        for slot in requirements.slots {
            if let textureSlot = template.textureSlots[slot] {
                guard textureSlot.candidates.count == 1,
                      case let .asset(path) = textureSlot.candidates[0].reference,
                      let value = format(path) else { continue }
                facts[slot] = .texture(value)
            } else if !requirements.defaults.contains(slot), !requirements.withoutPresence.contains(slot) {
                facts[slot] = .unbound
            }
        }
        return facts
    }

    private static func exhaustiveTextureFormatProfiles(
        textureFormatSlots: Set<Int>,
        sourceFormats: [Int: SourceFormatFact]
    ) throws -> [[Int: SceneShaderTextureFormat]] {
        var profiles: [[Int: SceneShaderTextureFormat]] = [[:]]
        for slot in textureFormatSlots.sorted() {
            if sourceFormats[slot] == .unbound { continue }
            let choices: [SceneShaderTextureFormat]
            if case let .texture(format)? = sourceFormats[slot] {
                choices = [format]
            } else {
                choices = SceneShaderTextureFormat.allCases
            }
            var expanded: [[Int: SceneShaderTextureFormat]] = []
            for profile in profiles {
                for format in choices {
                    var next = profile
                    next[slot] = format
                    expanded.append(next)
                    guard expanded.count <= 256 else {
                        throw Issue.sampler("texture-format-envelope")
                    }
                }
            }
            profiles = expanded
        }
        return profiles
    }

    /// Sampler slots whose shader schema owns a presence combo such as
    /// `MASK` or `TIMEOFFSET`. Parse failure returns nil so callers keep the
    /// historical optional envelope instead of inventing combo facts.
    nonisolated static func readinessComboSlotMask(
        _ template: Template
    ) -> UInt8? {
        guard let graph = template.shaderContract.sourceGraph else { return nil }
        var readinessSlots: UInt8 = 0
        for node in graph.nodes {
            let parsed = SceneShaderContractSourceParser().parse(
                node.source,
                stageRelativePath: node.virtualPath
            )
            let source = SceneShaderVariantSchemaSource(
                relativePath: node.virtualPath,
                source: node.source,
                annotations: parsed.annotations,
                declarations: parsed.declarations
            )
            guard let schemas = try? SceneShaderVariantResolver.schemas(in: source)
            else { return nil }
            for slot in schemas.compactMap(\.samplerSlot) {
                guard (0 ..< 8).contains(slot) else { return nil }
                readinessSlots |= UInt8(1) << UInt8(slot)
            }
        }
        return readinessSlots
    }

    /// Enumerates only the optional-availability combinations that can affect
    /// a prepared shader. Callers that build launch envelopes must use the
    /// same projection as sampler reachability; otherwise each template pays
    /// the fixed-point cost for all 256 masks even when its graph exposes no
    /// readiness slots. When metadata cannot be projected safely, retain the
    /// exhaustive set so malformed contracts keep their historical rejection
    /// behavior. A caller that already resolved the unconditional seed for
    /// this same immutable template passes it through, avoiding a second
    /// bootstrap canonicalization and sampler analysis in this preparation.
    nonisolated static func launchAvailabilityMasks(
        _ template: Template,
        seedSamplers: [Int: Sampler]? = nil
    ) -> [UInt8] {
        guard let readinessSlots = readinessComboSlotMask(template) else {
            return Array(UInt8.min ... UInt8.max)
        }
        var optionalCandidateSlots: UInt8 = 0
        for slot in template.textureSlots.compactMap({ $0 })
            where !slot.candidates.isEmpty
        {
            guard (0 ..< 8).contains(slot.index) else {
                return Array(UInt8.min ... UInt8.max)
            }
            optionalCandidateSlots |= UInt8(1) << UInt8(slot.index)
        }
        let relevantSlots = readinessSlots & optionalCandidateSlots
        guard let graph = template.shaderContract.sourceGraph,
              let samplers = seedSamplers ?? (try? unconditionalSamplers(template)),
              let schemas = try? SceneShaderVariantSchemaSeed.unconditional(
                  contract: template.shaderContract, graph: graph
              ).flatMap(SceneShaderVariantResolver.schemas(in:)) else {
            return Array(UInt8.min ... UInt8.max)
        }
        let graphBoundSlots = Set(template.graphRole.bindings.map(\.slot))
        let sharedPresenceMasks = Dictionary(
            grouping: schemas.filter { $0.samplerSlot != nil }, by: \.combo
        ).values.compactMap { group -> UInt8? in
            // Only coactive presence facts can constrain each other. Editor
            // requirements do not make these slots runtime alternatives.
            let slots = Set(group.compactMap(\.samplerSlot))
            guard slots.count > 1 else { return nil }
            var mask: UInt8 = 0
            for index in slots {
                // Availability represents readiness only for authored optional
                // sources. Graph/provider bindings and framebuffer aliases can
                // be required independently of this hypothetical bit.
                guard (0 ..< 8).contains(index),
                      let sampler = samplers[index],
                      !usesGraphInputMaterialAlias(sampler),
                      !graphBoundSlots.contains(index),
                      let slot = template.textureSlots[index],
                      !slot.candidates.isEmpty,
                      slot.candidates.allSatisfy({ candidate in
                          switch candidate.reference {
                          case .asset, .userProperty: true
                          case .provider, .graph: false
                          }
                      }) else { return nil }
                mask |= UInt8(1) << UInt8(index)
            }
            return mask
        }
        return (UInt16(UInt8.min) ... UInt16(UInt8.max)).compactMap {
            let availability = UInt8($0)
            guard availability & ~relevantSlots == 0,
                  sharedPresenceMasks.allSatisfy({ group in
                      let selected = availability & group
                      return selected == 0 || selected == group
                  }) else { return nil }
            return availability
        }
    }

    private nonisolated static func readinessMask(
        _ template: Template,
        samplers: [Int: Sampler],
        availability: UInt8,
        implicitFramebufferIdentity: Graph.TextureIdentity?
    ) throws -> UInt8 {
        guard template.textureSlots.count == 8,
              samplers.keys.allSatisfy((0 ..< 8).contains)
        else {
            throw Issue.sampler("readiness-schema")
        }
        var required: UInt8 = 0
        var optional: UInt8 = 0
        for index in 0 ..< 8 {
            let bit = UInt8(1) << UInt8(index)
            let sampler = samplers[index]
            var reachesDefault = true
            var hasOptionalSource = false
            if let slot = template.textureSlots[index] {
                guard slot.index == index else {
                    throw Issue.sampler("g_Texture\(index)")
                }
                for candidate in slot.candidates.reversed() {
                    switch candidate.reference {
                    case .asset, .userProperty:
                        hasOptionalSource = true
                    case .provider, .graph:
                        if sampler == nil {
                            hasOptionalSource = true
                        } else {
                            required |= bit
                            reachesDefault = false
                        }
                    }
                    if !reachesDefault { break }
                }
            }
            if reachesDefault, let sampler {
                switch sampler.defaultTexture {
                case .asset where sampler.readinessCombo == nil:
                    required |= bit
                case .internalTarget where sampler.readinessCombo == nil:
                    guard SceneResolvedMaterialShaderSchema.renderTargetDefault(
                            template: template, sampler: sampler, slot: index,
                            inputIdentity: implicitFramebufferIdentity
                        ) != nil
                    else {
                        throw Issue.sampler(sampler.name)
                    }
                    required |= bit
                case .asset, .internalTarget, nil:
                    break
                }
                if usesGraphInputMaterialAlias(sampler),
                   implicitFramebufferIdentity != nil
                {
                    required |= bit
                }
            }
            if required & bit == 0, hasOptionalSource { optional |= bit }
        }
        for slot in implicitFramebufferSlots(template: template, samplers: samplers) {
            guard implicitFramebufferIdentity != nil else {
                throw Issue.sampler("implicit-framebuffer")
            }
            required |= UInt8(1) << UInt8(slot)
        }
        return required | (optional & availability)
    }
}
