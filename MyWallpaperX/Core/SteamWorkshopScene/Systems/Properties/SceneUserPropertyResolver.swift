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
        let parser = SceneUserPropertyBindingParser()
        let report = parser.parse(root: root)
        let preservedVisibilityPaths = Set(report.bindings.filter {
            $0.preservesAuthoredVisibility(propertyKind: propertyKinds[$0.reference.key])
        }.map(\.path))
        var resolvedCount = 0
        var startupValuePaths: Set<SceneUserPropertyPath> = []
        var diagnostics = report.diagnostics
        var path: [SceneUserPropertyPathComponent] = []
        let resolved = resolveValue(
            root,
            path: &path,
            root: root,
            effectiveValues: effectiveValues,
            preservedVisibilityPaths: preservedVisibilityPaths,
            parser: parser,
            resolvedCount: &resolvedCount,
            startupValuePaths: &startupValuePaths,
            diagnostics: &diagnostics
        ) as? [String: Any] ?? root
        return SceneUserPropertyResolution(
            root: resolved,
            bindingReport: report,
            diagnostics: diagnostics,
            resolvedBindingCount: resolvedCount,
            startupValuePaths: startupValuePaths
        )
    }

    private nonisolated func resolveValue(
        _ value: Any,
        path: inout [SceneUserPropertyPathComponent],
        root: [String: Any],
        effectiveValues: [String: SceneUserPropertyValue],
        preservedVisibilityPaths: Set<SceneUserPropertyPath>,
        parser: SceneUserPropertyBindingParser,
        resolvedCount: inout Int,
        startupValuePaths: inout Set<SceneUserPropertyPath>,
        diagnostics: inout [SceneUserPropertyBindingDiagnostic]
    ) -> Any {
        if let dictionary = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, child) in dictionary {
                if SceneUserPropertyBindingParser.skipsInactiveParticleBrightness(key, under: path, root: root) {
                    result[key] = child
                    continue
                }
                path.append(.key(key))
                result[key] = resolveValue(
                    child,
                    path: &path,
                    root: root,
                    effectiveValues: effectiveValues,
                    preservedVisibilityPaths: preservedVisibilityPaths,
                    parser: parser,
                    resolvedCount: &resolvedCount,
                    startupValuePaths: &startupValuePaths,
                    diagnostics: &diagnostics
                )
                path.removeLast()
            }
            guard case let .success(reference?) = parser.reference(in: dictionary) else {
                return result
            }
            let propertyPath = SceneUserPropertyPath(components: path)
            if preservedVisibilityPaths.contains(propertyPath) { return result }
            let target = parser.target(for: path, root: root)
            // The typed user lane projects the slider into the script input.
            if case .scriptedLayerTransform = target { return result }
            guard let effectiveValue = effectiveValues[reference.key] else {
                if reference.condition == nil { startupValuePaths.insert(propertyPath) }
                diagnostics.append(.init(
                    kind: .missingEffectiveValue,
                    path: propertyPath,
                    propertyKey: reference.key,
                    message: String(localized: "The property has no definition or effective override; the wrapper default is kept.")
                ))
                return result
            }
            if let condition = reference.condition {
                guard target.acceptsConditionalBoolean else { return result }
                result["value"] = effectiveValue.matches(condition)
            } else {
                result["value"] = effectiveValue.foundationValue
            }
            startupValuePaths.insert(propertyPath)
            resolvedCount += 1
            return result
        }
        if let array = value as? [Any] {
            return array.enumerated().map { index, child in
                path.append(.index(index))
                defer { path.removeLast() }
                return resolveValue(
                    child,
                    path: &path,
                    root: root,
                    effectiveValues: effectiveValues,
                    preservedVisibilityPaths: preservedVisibilityPaths,
                    parser: parser,
                    resolvedCount: &resolvedCount,
                    startupValuePaths: &startupValuePaths,
                    diagnostics: &diagnostics
                )
            }
        }
        return value
    }
}
