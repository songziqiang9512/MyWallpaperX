import Foundation

nonisolated extension SceneResolvedMaterialShaderSchema {
    typealias Graph = SceneAuthoredEffectRenderPlan

    nonisolated private struct ReadinessProjection {
        let required: UInt16
        let optional: UInt16

        func mask(availability: UInt16) -> UInt16 {
            required | (optional & availability)
        }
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
        guard let firstFormat = profiles.first else { throw Issue.sampler("texture-format-envelope") }
        let bootstrap = try seedSamplers ?? unconditionalSamplers(template)
        let availabilities = launchAvailabilityMasks(template, seedSamplers: bootstrap)
        guard !availabilities.isEmpty else { return [:] }
        let initial = try readinessProjection(
            template, samplers: bootstrap, implicitFramebufferIdentity: implicitFramebufferIdentity
        )
        let indices = template.textureSlots.indices
        let boundSlots = Set(indices.filter { template.textureSlots[$0] != nil })
        let combos = template.comboValues
        let inactive = Set(template.inheritedInactiveCombos)
        // Match the old per-mask cache key. If a caller supplied equivalent
        // projections, the first profile (including any other keys) is authoritative.
        let otherFormats = profiles.count > 1 ? distinctFormats(after: firstFormat) : []
        func distinctFormats(after first: [Int: SceneShaderTextureFormat]) -> [[Int: SceneShaderTextureFormat]] {
            var seen: Set<[SceneShaderTextureFormat?]> = [indices.map { first[$0] }]
            return profiles.dropFirst().filter { profile in
                seen.insert(indices.map { profile[$0] }).inserted
            }
        }
        func samplers(
            readiness: [Int: Bool], textureFormats: [Int: SceneShaderTextureFormat]
        ) throws -> [Int: Sampler] {
            let prepared: SceneShaderPreparedProgram
            switch SceneAuthoredShaderPreparation.prepareShaderStages(
                contract: template.shaderContract,
                compatibilityTarget: template.compatibilityTarget,
                combos: combos,
                inactiveComboProviders: inactive,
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
            return try activeSamplers(
                prepared,
                runtimeLoopBounds: SceneResolvedMaterialRuntimeLoopBoundResolver.resolve(
                    template: template,
                    prepared: prepared
                ),
                boundTextureSlots: boundSlots,
                bindsImageLayerColor: template.bindsImageLayerColor
            )
        }

        var reachable: [Int: Set<Sampler>] = [:]
        var projections: [UInt16: ReadinessProjection] = [:]
        for availability in availabilities {
            var mask = initial.mask(availability: availability)
            var seen: Set<UInt16> = []
            var stable = false
            for _ in indices {
                guard seen.insert(mask).inserted else {
                    throw Issue.sampler("readiness-cycle")
                }
                let projection: ReadinessProjection
                if let cached = projections[mask] {
                    projection = cached
                } else {
                    let readiness = Dictionary(uniqueKeysWithValues: indices.map {
                        ($0, mask & (UInt16(1) << $0) != 0)
                    })
                    let first = try samplers(readiness: readiness, textureFormats: firstFormat)
                    var diverged = false
                    // Visit every distinct profile in order: a later preparation
                    // failure must take precedence over an earlier disagreement.
                    for format in otherFormats {
                        if try samplers(readiness: readiness, textureFormats: format) != first {
                            diverged = true
                        }
                    }
                    guard !diverged else {
                        throw Issue.sampler("texture-format-schema-divergence")
                    }
                    for (slot, sampler) in first {
                        reachable[slot, default: []].insert(sampler)
                    }
                    projection = try readinessProjection(
                        template, samplers: first, implicitFramebufferIdentity: implicitFramebufferIdentity
                    )
                    projections[mask] = projection
                }
                let next = projection.mask(availability: availability)
                if next == mask {
                    stable = true
                    break
                }
                mask = next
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
    ) -> UInt16? {
        guard let graph = template.shaderContract.sourceGraph else { return nil }
        var readinessSlots: UInt16 = 0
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
                guard SceneResolvedMaterialTemplate.samplerSlots.contains(slot) else { return nil }
                readinessSlots |= UInt16(1) << slot
            }
        }
        return readinessSlots
    }

    /// Enumerates only the optional-availability combinations that can affect
    /// a prepared shader. Callers that build launch envelopes must use the
    /// same projection as sampler reachability; otherwise each template pays
    /// the fixed-point cost for every possible mask even when its graph exposes no
    /// readiness slots. When metadata cannot be projected safely, retain the
    /// exhaustive set so malformed contracts keep their historical rejection
    /// behavior. A caller that already resolved the unconditional seed for
    /// this same immutable template passes it through, avoiding a second
    /// bootstrap canonicalization and sampler analysis in this preparation.
    nonisolated static func launchAvailabilityMasks(
        _ template: Template,
        seedSamplers: [Int: Sampler]? = nil
    ) -> [UInt16] {
        guard let readinessSlots = readinessComboSlotMask(template) else {
            return Array(0 ... UInt16((1 << template.textureSlots.count) - 1))
        }
        var optionalCandidateSlots: UInt16 = 0
        for slot in template.textureSlots.compactMap({ $0 })
            where !slot.candidates.isEmpty
        {
            guard SceneResolvedMaterialTemplate.samplerSlots.contains(slot.index) else {
                return Array(0 ... UInt16((1 << template.textureSlots.count) - 1))
            }
            optionalCandidateSlots |= UInt16(1) << slot.index
        }
        let relevantSlots = readinessSlots & optionalCandidateSlots
        guard let graph = template.shaderContract.sourceGraph,
              let samplers = seedSamplers ?? (try? unconditionalSamplers(template)),
              let schemas = try? SceneShaderVariantSchemaSeed.unconditional(
                  contract: template.shaderContract, graph: graph
              ).flatMap(SceneShaderVariantResolver.schemas(in:)) else {
            return Array(0 ... UInt16((1 << template.textureSlots.count) - 1))
        }
        let graphBoundSlots = Set(template.graphRole.bindings.map(\.slot))
        let sharedPresenceMasks = Dictionary(
            grouping: schemas.filter { $0.samplerSlot != nil }, by: \.combo
        ).values.compactMap { group -> UInt16? in
            // Only coactive presence facts can constrain each other. Editor
            // requirements do not make these slots runtime alternatives.
            let slots = Set(group.compactMap(\.samplerSlot))
            guard slots.count > 1 else { return nil }
            var mask: UInt16 = 0
            for index in slots {
                // Availability represents readiness only for authored optional
                // sources. Graph/provider bindings and framebuffer aliases can
                // be required independently of this hypothetical bit.
                guard SceneResolvedMaterialTemplate.samplerSlots.contains(index),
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
                mask |= UInt16(1) << index
            }
            return mask
        }
        return (0 ... relevantSlots).compactMap { availability in
            guard availability & ~relevantSlots == 0,
                  sharedPresenceMasks.allSatisfy({ group in
                      let selected = availability & group
                      return selected == 0 || selected == group
                  }) else { return nil }
            return availability
        }
    }

    private nonisolated static func readinessProjection(
        _ template: Template,
        samplers: [Int: Sampler],
        implicitFramebufferIdentity: Graph.TextureIdentity?
    ) throws -> ReadinessProjection {
        guard SceneResolvedMaterialTemplate.slotCounts.contains(template.textureSlots.count),
              samplers.keys.allSatisfy(template.textureSlots.indices.contains)
        else {
            throw Issue.sampler("readiness-schema")
        }
        var required: UInt16 = 0
        var optional: UInt16 = 0
        for index in template.textureSlots.indices {
            let bit = UInt16(1) << index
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
            required |= UInt16(1) << slot
        }
        return .init(required: required, optional: optional)
    }
}
