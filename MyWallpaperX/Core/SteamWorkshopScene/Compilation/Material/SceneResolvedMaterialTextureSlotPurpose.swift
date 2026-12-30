/// Proves the purpose of one exact authored candidate without losing its
/// ordinal or provenance inside the immutable eight-slot Template.
nonisolated enum SceneResolvedMaterialTextureSlotPurpose {
    typealias Sampler = SceneResolvedMaterialShaderSchema.Sampler
    typealias Template = SceneResolvedMaterialTemplate

    nonisolated struct Fact: Hashable {
        let slot: Int
        let ordinal: Int
        let reference: Template.TextureReference
        let provenance: SceneResolvedMaterialNode.TextureProvenance
        let purpose: SceneTextureLoadPurpose
    }

    static func fact(
        in slot: Template.TextureSlot,
        candidateOrdinal: Int,
        sampler: Sampler
    ) -> Fact? {
        fact(in: slot, candidateOrdinal: candidateOrdinal, sampler: sampler,
             mixedProvider: SceneResolvedMaterialMixedProviderSlotFact.resolve(in: slot, sampler: sampler))
    }

    static func fact(
        in slot: Template.TextureSlot,
        candidateOrdinal: Int,
        sampler: Sampler,
        mixedProvider: SceneResolvedMaterialCompiledVariant.MixedProviderSlot?,
        isLayerSourceMaterial: Bool = false
    ) -> Fact? {
        guard slot.index == sampler.slot,
              slot.candidates.indices.contains(candidateOrdinal) else {
            return nil
        }
        let candidate = slot.candidates[candidateOrdinal]
        if let purpose = mixedProvider?.purpose(for: candidate.reference) {
            return Fact(
                slot: slot.index,
                ordinal: candidateOrdinal,
                reference: candidate.reference,
                provenance: candidate.provenance,
                purpose: purpose
            )
        }
        let directPurpose = SceneResolvedMaterialShaderSchema.purpose(for: candidate.reference, sampler: sampler)
        let hasPublishedColor: Bool
        switch candidate.reference {
        case .graph: hasPublishedColor = true
        case let .provider(.system(name)):
            hasPublishedColor = SceneTextureProviderIdentity.mediaThumbnail(forSystemName: name) != nil
        case .provider(.sceneBackground): hasPublishedColor = isLayerSourceMaterial
        default: hasPublishedColor = false
        }
        if candidate.reference.isRendererColorProvider
            || (hasPublishedColor && sampler.sourceProvenPurpose == .straightAlbedo
                && directPurpose == .premultipliedColor) {
            // This candidate fact keeps the nominal PMA transport purpose.
            // The actual publication and storage representation stay unchanged;
            // the compiled Program's typed boundary handles input conversion.
            guard directPurpose == .premultipliedColor else { return nil }
            return Fact(
                slot: slot.index,
                ordinal: candidateOrdinal,
                reference: candidate.reference,
                provenance: candidate.provenance,
                purpose: .premultipliedColor
            )
        }
        if let sourcePurpose = sampler.sourceProvenPurpose {
            guard let directPurpose,
                  SceneResolvedMaterialShaderSchema.sourceReadPurpose(
                    sourcePurpose, accepts: directPurpose
                  ),
                  sourcePurposeIsCompatibleWithLowerCandidates(
                    in: slot,
                    before: candidateOrdinal,
                    sampler: sampler,
                    sourcePurpose: sourcePurpose
                  ) else { return nil }
            return makeFact(
                slot: slot, ordinal: candidateOrdinal,
                candidate: candidate, purpose: directPurpose
            )
        }
        guard case let .asset(path) = candidate.reference else {
            return directPurpose.map {
                Fact(
                    slot: slot.index,
                    ordinal: candidateOrdinal,
                    reference: candidate.reference,
                    provenance: candidate.provenance,
                    purpose: $0
                )
            }
        }

        let registeredPurpose = SceneStockTextureSemanticRegistry.purpose(
            for: path
        )
        // Existing mode/material/default facts remain authoritative. Slot-chain
        // inheritance applies only when an asset has no direct fact, while an
        // exact registered instance override additionally participates in the
        // lower-chain conflict check.
        if directPurpose != nil && registeredPurpose == nil {
            return makeFact(
                slot: slot,
                ordinal: candidateOrdinal,
                candidate: candidate,
                purpose: directPurpose
            )
        }
        guard candidate.provenance == .instance,
              candidateOrdinal > slot.candidates.startIndex else {
            return makeFact(
                slot: slot,
                ordinal: candidateOrdinal,
                candidate: candidate,
                purpose: directPurpose
            )
        }

        var lowerPurposes: [SceneTextureLoadPurpose] = []
        for ordinal in slot.candidates.indices where ordinal < candidateOrdinal {
            let lower = slot.candidates[ordinal]
            guard lower.provenance == .material,
                  case let .asset(lowerPath) = lower.reference,
                  let exact = SceneStockTextureSemanticRegistry.purpose(
                      for: lowerPath
                  ),
                  SceneResolvedMaterialShaderSchema.purpose(for: lower.reference, sampler: sampler) == exact else {
                return makeFact(
                    slot: slot,
                    ordinal: candidateOrdinal,
                    candidate: candidate,
                    purpose: directPurpose
                )
            }
            lowerPurposes.append(exact)
        }
        guard !lowerPurposes.isEmpty else {
            return makeFact(
                slot: slot,
                ordinal: candidateOrdinal,
                candidate: candidate,
                purpose: directPurpose
            )
        }
        let unique = Set(lowerPurposes)
        guard unique.count == 1, let inheritedPurpose = unique.first else {
            return nil
        }
        if let registeredPurpose {
            guard registeredPurpose == inheritedPurpose,
                  directPurpose == registeredPurpose else { return nil }
            return makeFact(
                slot: slot,
                ordinal: candidateOrdinal,
                candidate: candidate,
                purpose: registeredPurpose
            )
        }
        guard directPurpose == nil else {
            return makeFact(
                slot: slot,
                ordinal: candidateOrdinal,
                candidate: candidate,
                purpose: directPurpose
            )
        }
        return makeFact(
            slot: slot,
            ordinal: candidateOrdinal,
            candidate: candidate,
            purpose: inheritedPurpose
        )
    }

    private static func sourcePurposeIsCompatibleWithLowerCandidates(
        in slot: Template.TextureSlot,
        before ordinal: Int,
        sampler: Sampler,
        sourcePurpose: SceneTextureLoadPurpose
    ) -> Bool {
        for lowerOrdinal in slot.candidates.indices where lowerOrdinal < ordinal {
            let lower = slot.candidates[lowerOrdinal]
            if case let .asset(path) = lower.reference,
               let registered = SceneStockTextureSemanticRegistry.purpose(for: path),
               !SceneResolvedMaterialShaderSchema.sourceReadPurpose(
                    sourcePurpose, accepts: registered
               ) {
                return false
            }
            if let lowerPurpose = SceneResolvedMaterialShaderSchema.purpose(for: lower.reference, sampler: sampler),
               !SceneResolvedMaterialShaderSchema.sourceReadPurpose(
                    sourcePurpose, accepts: lowerPurpose
               ) {
                return false
            }
        }
        return true
    }

    private static func makeFact(
        slot: Template.TextureSlot,
        ordinal: Int,
        candidate: Template.TextureCandidate,
        purpose: SceneTextureLoadPurpose?
    ) -> Fact? {
        purpose.map {
            Fact(
                slot: slot.index,
                ordinal: ordinal,
                reference: candidate.reference,
                provenance: candidate.provenance,
                purpose: $0
            )
        }
    }
}

private nonisolated extension SceneResolvedMaterialTemplate.TextureReference {
    var isRendererColorProvider: Bool {
        switch self {
        case .provider(.namedLayerTarget), .provider(.sceneEnvironment): true
        default: false
        }
    }
}
