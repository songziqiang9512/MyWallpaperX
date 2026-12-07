import Foundation

/// Conserves the compiler shape for a source-proven RGB blend whose alpha is
/// attenuated by the same scalar. Only the sampled color crosses the straight
/// color boundary; auxiliary scalar textures remain data.
nonisolated enum SceneGenericShaderRGBBlendScalarAlphaLowering {
    private static let unpremultiply = "mwxGenericUnpremultiply"
    private static let premultiply = "mwxGenericPremultiply"

    static func lower(
        _ source: String,
        fact: SceneAuthoredShaderRGBBlendScalarAlphaAnalyzer.Fact
    ) -> String? {
        guard (0 ..< 8).contains(fact.sourceSlot),
              fact.auxiliarySlots.allSatisfy({ (0 ..< 8).contains($0) }),
              !fact.auxiliarySlots.contains(fact.sourceSlot),
              !SceneShaderSourceTextFacts.containsWord(unpremultiply, in: source),
              !SceneShaderSourceTextFacts.containsWord(premultiply, in: source),
              SceneShaderSourceTextFacts.matches(#"\busing\s+namespace\s+metal\s*;"#, in: source).count == 1,
              let body = fragmentBodyRange(in: source),
              compilerBodyIsLinear(body, source: source)
        else { return nil }

        let expectedSlots = fact.auxiliarySlots.union([fact.sourceSlot])
        guard let sampleCalls = SceneGenericShaderStraightAlphaPreservingLowering
            .compilerTextureSampleCalls(in: source),
              sampleCalls.count == expectedSlots.count,
              Set(sampleCalls.map(\.slot)) == expectedSlots,
              expectedSlots.allSatisfy({ slot in
                  sampleCalls.filter({ $0.slot == slot }).count == 1
              }),
              sampleCalls.allSatisfy({ contains(body, $0.range) })
        else { return nil }

        let carrierDeclarations = SceneShaderSourceTextFacts.matches(
            #"(?m)^([ \t]*float4\s+([A-Za-z_]\w*)\s*=\s*)g_Texture"#
                + String(fact.sourceSlot)
                + #"\.sample\(([^;]+)\)(\s*;[ \t]*)$"#,
            in: source
        )
        guard carrierDeclarations.count == 1,
              let carrierDeclaration = carrierDeclarations.first,
              contains(body, carrierDeclaration.range),
              let carrier = SceneShaderSourceTextFacts.capture(carrierDeclaration, 2, in: source),
              SceneShaderSourceTextFacts.countWord(carrier, in: source) == (fact.maskSlot == nil ? 2 : 3)
        else { return nil }

        let aliases = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*float4\s+([A-Za-z_]\w*)\s*=\s*"#
                + SceneShaderSourceTextFacts.escaped(carrier) + #"\s*;[ \t]*$"#,
            in: source
        )
        guard aliases.count == 1,
              let aliasDeclaration = aliases.first,
              contains(body, aliasDeclaration.range),
              let color = SceneShaderSourceTextFacts.capture(aliasDeclaration, 1, in: source),
              color != carrier,
              carrierDeclaration.range.location < aliasDeclaration.range.location
        else { return nil }

        let blendWrites = [
            directBlendWrite(source: source, carrier: color, fact: fact),
            scalarizedBlendWrite(source: source, carrier: color, fact: fact),
        ].compactMap { $0 }
        guard blendWrites.count == 1,
              let blendWrite = blendWrites.first,
              contains(body, blendWrite.anchorRange)
        else { return nil }

        let alphaWrites = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*"# + SceneShaderSourceTextFacts.escaped(color)
                + #"\.(?:w|a)\s*\*=\s*([A-Za-z_]\w*)\s*;[ \t]*$"#,
            in: source
        )
        let colorWrites = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*"# + SceneShaderSourceTextFacts.escaped(color)
                + #"(?:\.([xyzwrgba]{1,4}))?\s*(?:[+\-*/]=|=(?!=))"#,
            in: source
        )
        guard alphaWrites.count == 1,
              let alphaWrite = alphaWrites.first,
              SceneShaderSourceTextFacts.capture(alphaWrite, 1, in: source) == blendWrite.scalar,
              blendWrite.scalar == fact.factorName,
              compilerScalarDependencySlots(
                factor: blendWrite.scalar,
                before: blendWrite.anchorRange.location,
                source: source,
                auxiliarySlots: fact.scalarAuxiliarySlots
              ) == fact.scalarAuxiliarySlots,
              SceneShaderSourceTextFacts.matches(#"(?:\+\+|--)\s*\b"# + SceneShaderSourceTextFacts.escaped(color) + #"\b"#, in: source)
                .isEmpty,
              SceneShaderSourceTextFacts.matches(#"\b"# + SceneShaderSourceTextFacts.escaped(color) + #"\b\s*(?:\+\+|--)"#, in: source)
                .isEmpty
        else { return nil }

        let maskMix: MaskMix?
        if let slot = fact.maskSlot, let factor = fact.maskFactorName {
            guard let proven = compilerMaskMix(
                source: source,
                sourceCarrier: carrier,
                transformedCarrier: color,
                slot: slot,
                factor: factor
            ), contains(body, proven.declarationRange),
               contains(body, proven.assignmentRange),
               alphaWrite.range.location < proven.declarationRange.location,
               proven.declarationRange.location < proven.assignmentRange.location
            else { return nil }
            maskMix = proven
        } else {
            guard fact.maskSlot == nil, fact.maskFactorName == nil else {
                return nil
            }
            maskMix = nil
        }
        guard colorWrites.count == blendWrite.colorWriteRanges.count + 1
                + (maskMix == nil ? 0 : 1),
              colorWrites.allSatisfy({ colorWrite in
                  blendWrite.colorWriteRanges.contains(where: { allowedRange in
                      contains(allowedRange, colorWrite.range)
                  }) || contains(alphaWrite.range, colorWrite.range)
                    || maskMix.map {
                        contains($0.assignmentRange, colorWrite.range)
                    } == true
              }) else { return nil }

        let outputPatterns: [String]
        switch fact.terminalTransform {
        case .nonNegativeRGBPreservedAlpha:
            outputPatterns = [
                #"(?m)^([ \t]*)out\.mwxFragColor\s*=\s*(float4\(\s*fast::max\(\s*float3\(\s*0(?:\.0+)?\s*\)\s*,\s*([A-Za-z_]\w*)\.(?:xyz|rgb)\s*\)\s*,\s*([A-Za-z_]\w*)\.(?:w|a)\s*\))\s*;[ \t]*$"#,
                #"(?m)^([ \t]*)out\.mwxFragColor\s*=\s*(float4\(\s*fast::max\(\s*([A-Za-z_]\w*)\.(?:xyz|rgb)\s*,\s*float3\(\s*0(?:\.0+)?\s*\)\s*\)\s*,\s*([A-Za-z_]\w*)\.(?:w|a)\s*\))\s*;[ \t]*$"#,
            ]
        case .saturateRGBA:
            outputPatterns = [
                #"(?m)^([ \t]*)out\.mwxFragColor\s*=\s*((?:fast::)?clamp\(\s*([A-Za-z_]\w*)\s*,\s*float4\(\s*0(?:\.0+)?f?\s*\)\s*,\s*float4\(\s*1(?:\.0+)?f?\s*\)\s*\))\s*;[ \t]*$"#,
            ]
        }
        let outputs = outputPatterns.flatMap { SceneShaderSourceTextFacts.matches($0, in: source) }
        guard outputs.count == 1,
              let output = outputs.first,
              contains(body, output.range),
              let outputRange = Range(output.range, in: source),
              let indent = SceneShaderSourceTextFacts.capture(output, 1, in: source),
              let outputValue = SceneShaderSourceTextFacts.capture(output, 2, in: source),
              SceneShaderSourceTextFacts.capture(output, 3, in: source) == color,
              fact.terminalTransform == .saturateRGBA
                || SceneShaderSourceTextFacts.capture(output, 4, in: source) == color,
              SceneShaderSourceTextFacts.countWord(color, in: source) == blendWrite.carrierWordCount
                - (fact.terminalTransform == .saturateRGBA ? 1 : 0)
                + (maskMix == nil ? 0 : 2),
              SceneShaderSourceTextFacts.matches(#"\bout\.mwxFragColor\b"#, in: source).count == 1,
              carrierDeclaration.range.location < aliasDeclaration.range.location,
              aliasDeclaration.range.location < blendWrite.anchorRange.location,
              blendWrite.colorWriteRanges.allSatisfy({
                  $0.location < alphaWrite.range.location
              }),
              alphaWrite.range.location < output.range.location,
              maskMix.map({
                  $0.assignmentRange.location < output.range.location
              }) ?? true,
              sampleCalls.allSatisfy({ $0.range.location < output.range.location }),
              terminalTail(after: output.range, within: body, source: source)
        else { return nil }

        var transformed = source
        transformed.replaceSubrange(
            outputRange,
            with: "\(indent)out.mwxFragColor = \(premultiply)(\(outputValue));"
        )
        guard let prefix = SceneShaderSourceTextFacts.capture(carrierDeclaration, 1, in: source),
              let sampleArguments = SceneShaderSourceTextFacts.capture(carrierDeclaration, 3, in: source),
              let suffix = SceneShaderSourceTextFacts.capture(carrierDeclaration, 4, in: source),
              let carrierRange = Range(carrierDeclaration.range, in: transformed)
        else { return nil }
        transformed.replaceSubrange(
            carrierRange,
            with: "\(prefix)\(unpremultiply)(g_Texture\(fact.sourceSlot).sample(\(sampleArguments)))\(suffix)"
        )
        return SceneGenericShaderStraightAlphaPreservingLowering
            .insertingBoundaryHelpers(into: transformed)
    }

    nonisolated private struct BlendWrite {
        let anchorRange: NSRange
        let colorWriteRanges: [NSRange]
        let scalar: String
        let carrierWordCount: Int
    }

    nonisolated private struct ParameterDeclaration {
        let range: NSRange
        let expression: String
    }

    nonisolated private struct MaskMix {
        let declarationRange: NSRange
        let assignmentRange: NSRange
    }

    private static func compilerMaskMix(
        source: String,
        sourceCarrier: String,
        transformedCarrier: String,
        slot: Int,
        factor: String
    ) -> MaskMix? {
        let declarations = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*float\s+"# + SceneShaderSourceTextFacts.escaped(factor)
                + #"\s*=\s*g_Texture"# + String(slot)
                + #"\.sample\([^;]+\)\.(?:x|r)\s*;[ \t]*$"#,
            in: source
        )
        let assignments = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*"# + SceneShaderSourceTextFacts.escaped(transformedCarrier)
                + #"\s*=\s*(?:fast::)?(?:mix|lerp)\(\s*"#
                + SceneShaderSourceTextFacts.escaped(sourceCarrier) + #"\s*,\s*"#
                + SceneShaderSourceTextFacts.escaped(transformedCarrier)
                + #"\s*,\s*(?:(?:float4|half4)\(\s*"#
                + SceneShaderSourceTextFacts.escaped(factor) + #"\s*\)|"#
                + SceneShaderSourceTextFacts.escaped(factor) + #")\s*\)\s*;[ \t]*$"#,
            in: source
        )
        guard declarations.count == 1,
              assignments.count == 1,
              let declaration = declarations.first,
              let assignment = assignments.first,
              SceneShaderSourceTextFacts.countWord(factor, in: source) == 2 else { return nil }
        return .init(
            declarationRange: declaration.range,
            assignmentRange: assignment.range
        )
    }

    private static func directBlendWrite(
        source: String,
        carrier: String,
        fact: SceneAuthoredShaderRGBBlendScalarAlphaAnalyzer.Fact
    ) -> BlendWrite? {
        let writes = SceneShaderSourceTextFacts.matches(
            #"(?ms)^([ \t]*)"# + SceneShaderSourceTextFacts.escaped(carrier)
                + #"\.(?:xyz|rgb)\s*=\s*ApplyBlending\s*\((.*?)\)\s*;[ \t]*$"#,
            in: source
        )
        guard writes.count == 1,
              let write = writes.first,
              let argumentsText = SceneShaderSourceTextFacts.capture(write, 2, in: source),
              let arguments = splitArguments(argumentsText),
              arguments.count == 4,
              blendMode(arguments[0], expected: fact.blendMode),
              rgbBlendArgument(
                arguments[1], carrier: carrier,
                multiplier: fact.baseMultiplier
              ),
              rgbBlendArgument(
                arguments[2], carrier: carrier,
                multiplier: fact.blendMultiplier
              ),
              let scalar = scalarIdentifier(arguments[3]) else { return nil }
        return .init(
            anchorRange: write.range,
            colorWriteRanges: [write.range],
            scalar: scalar,
            carrierWordCount: 7
        )
    }

    /// SPIRV-Cross scalarizes an assigned vec3 return into one temporary and
    /// three component writes. The parameter declarations remain part of the
    /// same source-proven blend and are revalidated before accepting the form.
    private static func scalarizedBlendWrite(
        source: String,
        carrier: String,
        fact: SceneAuthoredShaderRGBBlendScalarAlphaAnalyzer.Fact
    ) -> BlendWrite? {
        let calls = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*float3\s+([A-Za-z_]\w*)\s*=\s*ApplyBlending\s*\((.*?)\)\s*;[ \t]*$"#,
            in: source
        )
        guard calls.count == 1,
              let call = calls.first,
              let result = SceneShaderSourceTextFacts.capture(call, 1, in: source),
              let argumentsText = SceneShaderSourceTextFacts.capture(call, 2, in: source),
              let arguments = splitArguments(argumentsText),
              arguments.count == 4,
              blendMode(arguments[0], expected: fact.blendMode),
              let leftName = scalarIdentifier(arguments[1]),
              let rightName = scalarIdentifier(arguments[2]),
              let scalarName = scalarIdentifier(arguments[3]),
              Set([result, leftName, rightName, scalarName]).count == 4,
              let left = parameterDeclaration(
                type: "float3", name: leftName, source: source
              ), let right = parameterDeclaration(
                type: "float3", name: rightName, source: source
              ), let scalar = parameterDeclaration(
                type: "float", name: scalarName, source: source
              ), let factor = scalarIdentifier(scalar.expression),
              rgbBlendArgument(
                left.expression, carrier: carrier,
                multiplier: fact.baseMultiplier
              ),
              rgbBlendArgument(
                right.expression, carrier: carrier,
                multiplier: fact.blendMultiplier
              ),
              left.range.location < right.range.location,
              right.range.location < scalar.range.location,
              scalar.range.location < call.range.location,
              SceneShaderSourceTextFacts.countWord(leftName, in: source) == 2,
              SceneShaderSourceTextFacts.countWord(rightName, in: source) == 2,
              SceneShaderSourceTextFacts.countWord(scalarName, in: source) == 2,
              SceneShaderSourceTextFacts.countWord(result, in: source) == 4 else { return nil }

        var componentWrites: [NSRange] = []
        for component in ["x", "y", "z"] {
            let writes = SceneShaderSourceTextFacts.matches(
                #"(?m)^[ \t]*"# + SceneShaderSourceTextFacts.escaped(carrier) + #"\."# + component
                    + #"\s*=\s*"# + SceneShaderSourceTextFacts.escaped(result) + #"\."# + component
                    + #"\s*;[ \t]*$"#,
                in: source
            )
            guard writes.count == 1, let write = writes.first,
                  (componentWrites.last?.location ?? call.range.location)
                    < write.range.location else { return nil }
            componentWrites.append(write.range)
        }
        return .init(
            anchorRange: call.range,
            colorWriteRanges: componentWrites,
            scalar: factor,
            carrierWordCount: 9
        )
    }

    private static func parameterDeclaration(
        type: String,
        name: String,
        source: String
    ) -> ParameterDeclaration? {
        let declarations = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*"# + SceneShaderSourceTextFacts.escaped(type) + #"\s+"# + SceneShaderSourceTextFacts.escaped(name)
                + #"\s*=\s*(.+?)\s*;[ \t]*$"#,
            in: source
        )
        guard declarations.count == 1,
              let declaration = declarations.first,
              let expression = SceneShaderSourceTextFacts.capture(declaration, 1, in: source) else { return nil }
        return .init(range: declaration.range, expression: expression)
    }

    private static func blendMode(_ source: String, expected: Int) -> Bool {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mode = Int(value) else { return false }
        return mode == expected
    }

    private static func compilerScalarDependencySlots(
        factor: String,
        before end: Int,
        source: String,
        auxiliarySlots: Set<Int>
    ) -> Set<Int>? {
        guard end >= 0, end <= (source as NSString).length else { return nil }
        let prefix = (source as NSString).substring(
            with: NSRange(location: 0, length: end)
        )
        let statements = SceneShaderSourceTextFacts.matches(
            #"(?m)^[ \t]*(?:(float)\s+)?([A-Za-z_]\w*)\s*(=|\+=)\s*(.+?)\s*;[ \t]*$"#,
            in: prefix
        )
        var dependencies: [String: Set<Int>] = [:]
        for statement in statements {
            let declaration = SceneShaderSourceTextFacts.capture(statement, 1, in: prefix) != nil
            guard let name = SceneShaderSourceTextFacts.capture(statement, 2, in: prefix),
                  let operation = SceneShaderSourceTextFacts.capture(statement, 3, in: prefix),
                  let expression = SceneShaderSourceTextFacts.capture(statement, 4, in: prefix)
            else { return nil }
            if declaration {
                guard dependencies[name] == nil else { return nil }
                dependencies[name] = []
            } else if dependencies[name] == nil {
                continue
            }

            var expressionDependencies = Set<Int>()
            for (local, slots) in dependencies
            where SceneShaderSourceTextFacts.containsWord(local, in: expression) {
                expressionDependencies.formUnion(slots)
            }
            let samples = SceneShaderSourceTextFacts.matches(#"\bg_Texture([0-7])\.sample\s*\("#, in: expression)
            for sample in samples {
                guard let rawSlot = SceneShaderSourceTextFacts.capture(sample, 1, in: expression),
                      let slot = Int(rawSlot),
                      auxiliarySlots.contains(slot) else { return nil }
                expressionDependencies.insert(slot)
            }
            if operation == "+=" {
                expressionDependencies.formUnion(dependencies[name] ?? [])
            }
            dependencies[name] = expressionDependencies
        }
        return dependencies[factor]
    }

    private static func fragmentBodyRange(in source: String) -> NSRange? {
        let signatures = SceneShaderSourceTextFacts.matches(
            #"\bfragment\b[^\{]*\{"#,
            in: source
        )
        guard signatures.count == 1,
              let signature = signatures.first,
              let signatureRange = Range(signature.range, in: source),
              let open = source[..<signatureRange.upperBound].lastIndex(of: "{")
        else { return nil }
        var depth = 0
        var cursor = open
        while cursor < source.endIndex {
            if source[cursor] == "{" { depth += 1 }
            if source[cursor] == "}" {
                depth -= 1
                if depth == 0 {
                    let content = source.index(after: open)..<cursor
                    return NSRange(content, in: source)
                }
                if depth < 0 { return nil }
            }
            cursor = source.index(after: cursor)
        }
        return nil
    }

    private static func compilerBodyIsLinear(
        _ body: NSRange,
        source: String
    ) -> Bool {
        let text = (source as NSString).substring(with: body)
        return SceneShaderSourceTextFacts.matches(#"\b(?:if|else|for|while|do|switch|discard)\b"#, in: text)
            .isEmpty
            && SceneShaderSourceTextFacts.matches(#"\breturn\b"#, in: text).count == 1
    }

    private static func terminalTail(
        after output: NSRange,
        within body: NSRange,
        source: String
    ) -> Bool {
        guard NSMaxRange(output) <= NSMaxRange(body) else { return false }
        let tail = (source as NSString).substring(with: NSRange(
            location: NSMaxRange(output),
            length: NSMaxRange(body) - NSMaxRange(output)
        ))
        return SceneShaderSourceTextFacts.matches(#"^\s*return\s+out\s*;\s*$"#, in: tail).count == 1
    }

    private static func splitArguments(_ source: String) -> [String]? {
        var arguments: [String] = []
        var start = source.startIndex
        var cursor = start
        var depth = 0
        while cursor < source.endIndex {
            switch source[cursor] {
            case "(": depth += 1
            case ")":
                depth -= 1
                if depth < 0 { return nil }
            case "," where depth == 0:
                let argument = String(source[start..<cursor])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !argument.isEmpty else { return nil }
                arguments.append(argument)
                start = source.index(after: cursor)
            default: break
            }
            cursor = source.index(after: cursor)
        }
        guard depth == 0 else { return nil }
        let last = String(source[start...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !last.isEmpty else { return nil }
        arguments.append(last)
        return arguments
    }

    private static func scalarIdentifier(_ source: String) -> String? {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        return SceneShaderSourceTextFacts.matches(#"^[A-Za-z_]\w*$"#, in: value).count == 1 ? value : nil
    }

    private static func rgbBlendArgument(
        _ source: String,
        carrier: String,
        multiplier: String
    ) -> Bool {
        let member = SceneShaderSourceTextFacts.escaped(carrier) + #"\.(?:xyz|rgb)"#
        let uniform = #"(?:[A-Za-z_]\w*\.)*"# + SceneShaderSourceTextFacts.escaped(multiplier)
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        return SceneShaderSourceTextFacts.matches(
            #"^\s*(?:"# + member + #"\s*\*\s*"# + uniform
                + #"|"# + uniform + #"\s*\*\s*"# + member + #")\s*$"#,
            in: trimmed
        ).count == 1
    }

    private static func contains(_ outer: NSRange, _ inner: NSRange) -> Bool {
        inner.location >= outer.location && NSMaxRange(inner) <= NSMaxRange(outer)
    }

}
