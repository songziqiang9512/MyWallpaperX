import Foundation

nonisolated struct SceneUserPropertyDocumentResolver {
    nonisolated func resolve(
        root: [String: Any],
        catalog: SceneUserPropertyCatalog,
        overrides: [String: SceneUserPropertyValue]
    ) -> SceneUserPropertyResolution {
        let inputs = catalog.resolutionInputs(overrides: overrides)
        return resolve(root: root, effectiveValues: inputs.values, propertyKinds: inputs.kinds)
    }

    nonisolated func resolve(
        root: [String: Any],
        effectiveValues: [String: SceneUserPropertyValue],
        propertyKinds: [String: SceneUserPropertyKind] = [:]
    ) -> SceneUserPropertyResolution {
        SceneUserPropertyBindingParser().scan(root: root, effectiveValues: effectiveValues,
            propertyKinds: propertyKinds)
    }
}
