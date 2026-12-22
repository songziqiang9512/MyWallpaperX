import Foundation

/// Exact initial-state projection for the two stock album-cover visibility
/// scripts observed in legal Workshop assets. The system starts without a
/// published thumbnail, so these effects are inactive until a future unified
/// dynamic-topology owner supports their event lifecycle.
nonisolated enum SceneInitialMediaEffectVisibilityProjection {
    nonisolated struct EffectOwner: Hashable {
        let layerID: Int
        let effectIndex: Int
    }

    static func initiallyInactiveOwners(
        scriptBindings: [SceneScriptBindingIR],
        sourceEvidence: [SceneScriptSourceEvidenceIR] = []
    ) -> Set<EffectOwner> {
        var owners: Set<EffectOwner> = []
        for binding in scriptBindings where binding.valueType == .boolean {
            guard let owner = owner(for: binding.owner, targetKey: binding.targetKey),
                  !owners.contains(owner), isSupportedVisibilitySource(binding.source) else { continue }
            owners.insert(owner)
        }
        for evidence in sourceEvidence where evidence.wrapperKeys == ["script", "user", "value"] {
            guard let owner = owner(for: evidence.owner, targetKey: evidence.targetKey),
                  !owners.contains(owner), isSupportedVisibilitySource(evidence.source) else { continue }
            owners.insert(owner)
        }
        return owners
    }

    private static func owner(for bindingOwner: SceneScriptBindingOwner, targetKey: String) -> EffectOwner? {
        guard bindingOwner.kind == .effect, targetKey == "visible",
              let layerID = bindingOwner.objectID, let effectIndex = bindingOwner.effectIndex else { return nil }
        return .init(layerID: layerID, effectIndex: effectIndex)
    }

    static func apply(to descriptor: SceneRenderDescriptor, owners: Set<EffectOwner>) -> SceneRenderDescriptor {
        guard !owners.isEmpty else { return descriptor }
        var projected = descriptor
        for layerIndex in projected.layers.indices {
            let layerID = projected.layers[layerIndex].id
            for effectIndex in projected.layers[layerIndex].effects.indices
                where owners.contains(.init(layerID: layerID, effectIndex: effectIndex)) {
                projected.layers[layerIndex].effects[effectIndex].visible = false
            }
        }
        return projected
    }

    private static func isSupportedVisibilitySource(_ source: String) -> Bool {
        let compact = source.replacingOccurrences(
            of: #"/\*[\s\S]*?\*/"#,
            with: "",
            options: .regularExpression
        ).replacingOccurrences(
            of: #"//[^\n\r]*"#,
            with: "",
            options: .regularExpression
        ).replacingOccurrences(
            of: #"\s+"#,
            with: "",
            options: .regularExpression
        )
        let body = compact.replacingOccurrences(
            of: #"^['\"]usestrict['\"];?"#,
            with: "",
            options: .regularExpression
        ).replacingOccurrences(
            of: #"^exportlet__workshopId=['\"][^'\"]+['\"];?"#,
            with: "",
            options: .regularExpression
        )
        let direct = #"^exportfunctionmediaThumbnailChanged\(([A-Za-z_$][A-Za-z0-9_$]*)\)\{thisObject\.visible=\1\.hasThumbnail;?\}$"#
        let timed = #"^varlastHideEvent;?exportfunctionmediaThumbnailChanged\(([A-Za-z_$][A-Za-z0-9_$]*)\)\{if\(lastHideEvent\)\{lastHideEvent\(\);lastHideEvent=undefined;?\}thisObject\.visible=\1\.hasThumbnail;if\(\1\.hasThumbnail\)\{lastHideEvent=engine\.setTimeout\(\(\)=>\{thisObject\.visible=false;?\},1000\);?\}\}$"#
        return body.range(of: direct, options: .regularExpression) != nil
            || body.range(of: timed, options: .regularExpression) != nil
    }
}
