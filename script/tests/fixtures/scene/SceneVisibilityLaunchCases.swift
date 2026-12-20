
extension Harness {
    static func launchPreparation(
        _ descriptor: SceneRenderDescriptor, candidates: Set<SceneDynamicTarget>, scripts: Bool = false
    ) -> [String: [Int]] {
#if COMBINED_PREPARATION_API
        let result: SceneDynamicLayerVisibilityRouteAdmission.Preparation? = if scripts || !candidates.isEmpty {
            SceneDynamicLayerVisibilityRouteAdmission.preparation(
                in: descriptor, candidates: candidates, hasScriptLayerAccess: scripts
            )
        } else { nil }
        var output = Dictionary(uniqueKeysWithValues: (result?.particleRequirements ?? [:]).map {
            (String($0.key), $0.value.sorted())
        })
        output["prepared"] = result?.layerIDs.sorted() ?? []
        return output
#else
        let owners = SceneDynamicLayerVisibilityRouteAdmission.targets(
            in: descriptor, candidates: candidates, hasScriptLayerAccess: scripts
        )
        var output = particleRequirements(descriptor, candidates: owners)
        output["prepared"] = SceneDynamicLayerVisibilityRouteAdmission.preparationLayerIDs(
            in: descriptor, candidates: owners
        ).sorted()
        return output
#endif
    }
}
