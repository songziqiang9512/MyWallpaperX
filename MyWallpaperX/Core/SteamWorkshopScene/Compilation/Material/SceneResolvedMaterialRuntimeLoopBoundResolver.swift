import Foundation

/// Projects only immutable material producers into stage-qualified loop-bound
/// facts. Annotation `range` and `int` fields are intentionally not inputs.
nonisolated enum SceneResolvedMaterialRuntimeLoopBoundResolver {
    typealias Template = SceneResolvedMaterialTemplate

    private struct SourceLine: Hashable {
        let path: String
        let line: Int
    }

    static func resolve(
        template: Template,
        prepared: SceneShaderPreparedProgram
    ) -> SceneAuthoredShaderRuntimeLoopBounds {
        // Match the previous first declaration, even when a later conflicting
        // producer would otherwise qualify as an immutable scalar.
        let producers = Dictionary(template.uniformDeclarations.lazy.map { ($0.name, $0) },
                                   uniquingKeysWith: { first, _ in first })
        return .init(
            vertexFacts: facts(source: prepared.vertex, producers: producers),
            fragmentFacts: facts(source: prepared.fragment, producers: producers)
        )
    }

    private static func facts(
        source: SceneShaderPreparedSource,
        producers: [String: Template.UniformDeclaration]
    ) -> [String: SceneAuthoredShaderExactScalarFact] {
        guard !producers.isEmpty else { return [:] }
        let candidates = Dictionary(grouping: source.activeDeclarations.lazy.filter {
            let declaration = $0.declaration
            return declaration.kind == .uniform && declaration.arraySize == nil
                && declaration.type.split(whereSeparator: \.isWhitespace).last?
                    .caseInsensitiveCompare("float") == .orderedSame
        }, by: { $0.declaration.name })
        guard !candidates.isEmpty else { return [:] }

        // One join per stage, not one scan of every source annotation per
        // declaration. Only valid material annotations participate.
        var aliases: [SourceLine: String] = [:]
        var conflicts: Set<SourceLine> = []
        for item in source.activeAnnotations {
            guard !isCompileTime(item.annotation),
                  case let .object(object) = item.annotation.variantValue,
                  let name = object["material"]?.stringValue else { continue }
            let key = SourceLine(path: item.sourcePath, line: item.annotation.line)
            guard !conflicts.contains(key) else { continue }
            if let alias = normalized(name) {
                if let first = aliases[key] {
                    if first != alias { conflicts.insert(key) }
                } else {
                    aliases[key] = alias
                }
            } else {
                conflicts.insert(key)
            }
        }
        var result: [String: SceneAuthoredShaderExactScalarFact] = [:]
        for (name, declarations) in candidates {
            // Repeated declarations never prove a unique scalar.
            guard declarations.count == 1, let active = declarations.first else { continue }
            let key = SourceLine(path: active.sourcePath, line: active.declaration.line)
            let materialKey = aliases[key] ?? name
            guard !conflicts.contains(key),
                  let producer = producers[materialKey],
                  case let .staticExact(value) = producer.value,
                  value.componentBitPatterns.count == 1,
                  let exact = fact(stage: source.stage, declaration: active, producer: producer.name,
                                   shaderKey: materialKey, value: value) else { continue }
            result[name] = exact
        }
        return result
    }

    private static func fact(
        stage: SceneShaderContract.StageKind,
        declaration: SceneShaderActiveDeclaration,
        producer: String,
        shaderKey: String,
        value: Template.StaticUniformValue
    ) -> SceneAuthoredShaderExactScalarFact? {
        let encoded = Float(Double(bitPattern: value.componentBitPatterns[0]))
        let integral = encoded.rounded(.towardZero)
        guard encoded.isFinite, encoded >= 0, encoded == integral,
              let exact = Int32(exactly: Double(encoded)) else { return nil }
        return .init(
            stage: stage,
            uniformName: declaration.declaration.name,
            producerName: producer,
            value: Int(exact),
            float32BitPattern: encoded.bitPattern,
            producerValueKind: value.valueKind,
            producerBindingKeys: value.authoredBindingKeys,
            shaderBindingKeys: [shaderKey],
            sourcePath: declaration.sourcePath,
            declarationLine: declaration.declaration.line
        )
    }

    private static func normalized(_ value: String) -> String? {
        guard !value.isEmpty,
              value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.unicodeScalars.contains(where: {
                  $0.value < 32 || $0.value == 127
              }) else { return nil }
        return value
    }

    private static func isCompileTime(
        _ annotation: SceneShaderContract.Annotation
    ) -> Bool {
        if annotation.marker?.uppercased().contains("COMBO") == true { return true }
        guard case let .object(object) = annotation.variantValue else { return false }
        return object["combo"] != nil
    }
}
