import Foundation

/// Proves one bounded straight-color replacement flow. A single sampled
/// source participates in a normal blend whose weight is also the output
/// alpha; the emitted boundary can therefore unpremultiply the source and
/// premultiply the authored `vec4(rgb, alpha)` result.
nonisolated enum SceneAuthoredShaderStraightBlendOutputAnalyzer {
    typealias Token = SceneAuthoredShaderToken
    typealias Unit = SceneAuthoredShaderSyntaxUnit

    nonisolated struct AlphaPreservingGeneratedRGBFact: Equatable, Sendable {
        let sourceSlot: Int
        let scalarSampleCallCounts: [Int: Int]
    }

    nonisolated private enum BlendHelper {
        case normal
        case additive
        case pureRGB
    }

    static func analyze(
        outputUses: [Int],
        fragment: Unit,
        main: Unit.Function
    ) -> Int? {
        if let slots = SceneAuthoredShaderOverlayAlphaBlendAnalyzer.analyze(
            outputUses: outputUses, fragment: fragment, main: main
        ) {
            return slots.source
        }
        let tokens = fragment.tokens
        guard outputUses.count == 1,
              let output = outputUses.first,
              rootAssignment(output, tokens: tokens, body: main.bodyRange),
              let outputExpression = SceneAuthoredShaderColorTransferAnalyzer
                .assignmentExpression(after: output, in: tokens, body: main.bodyRange),
              let outputArguments = callArguments(
                outputExpression, function: ["vec4", "float4"], count: 2
              ), let color = SceneAuthoredShaderTokenScanner.identifier(outputArguments[0]),
              let alpha = SceneAuthoredShaderTokenScanner.identifier(outputArguments[1]) else {
            return nil
        }
        guard let colorDefinition = uniqueDefinition(
                color, types: ["vec3", "float3"], before: output,
                tokens: tokens, body: main.bodyRange
              ), let alphaDefinition = uniqueDefinition(
                alpha, types: ["float"], before: output,
                tokens: tokens, body: main.bodyRange
              ), let colorWrite = uniqueAssignment(
                color, after: colorDefinition, before: output,
                tokens: tokens, body: main.bodyRange
              ) else {
            return nil
        }
        guard let blendExpression = SceneAuthoredShaderColorTransferAnalyzer
                .assignmentExpression(after: colorWrite, in: tokens, body: main.bodyRange),
              let blendArguments = callArguments(
                blendExpression, function: ["ApplyBlending"], count: 4
              ), member(blendArguments[2], name: color, component: "rgb"),
              let baseArguments = callArguments(
                blendArguments[1], function: ["mix", "lerp"], count: 3
              ), member(baseArguments[0], name: color, component: "rgb"),
              let sample = memberName(baseArguments[1], component: "rgb"),
              member(baseArguments[2], name: sample, component: "a") else {
            return nil
        }
        guard let helper = blendHelper(fragment),
              let alphaExpression = SceneAuthoredShaderColorTransferAnalyzer
                .assignmentExpression(
                    after: alphaDefinition, in: tokens, body: main.bodyRange
                ),
              let slot = uniqueSampleSlot(
                sample, before: output, tokens: tokens, body: main.bodyRange
              ) else {
            return nil
        }
        let alphaSampleUse: Int?
        switch helper {
        case .normal, .pureRGB:
            guard texts(alphaExpression) == texts(blendArguments[3]),
                  !alphaExpression.contains(where: { $0.text == sample }) else {
                return nil
            }
            alphaSampleUse = nil
        case .additive:
            guard let use = intersectAlphaSampleUse(
                alphaExpression,
                sample: sample,
                weight: blendArguments[3]
            ) else { return nil }
            alphaSampleUse = use
        }
        guard exactUses(
                sample,
                expected: [
                    baseArguments[1].startIndex,
                    baseArguments[2].startIndex,
                ] + [alphaSampleUse].compactMap { $0 },
                afterDefinitionBefore: output,
                tokens: tokens,
                body: main.bodyRange
              ) else {
            return nil
        }
        guard exactUses(
                alpha,
                expected: [outputArguments[1].startIndex],
                afterDefinitionBefore: outputExpression.endIndex,
                tokens: tokens,
                body: main.bodyRange
        ) else {
            return nil
        }
        return slot
    }

    static func analyzeWithIndependentAlpha(
        outputUses: [Int], fragment: Unit, main: Unit.Function
    ) -> Int? {
        analyze(outputUses: outputUses, fragment: fragment, main: main)
            ?? analyzeIndependentAlphaUniform(
                outputUses: outputUses, fragment: fragment, main: main
            )
    }

    /// Proves a straight RGB blend whose output alpha is an independent
    /// authored scalar uniform.  The sampled source still participates in the
    /// RGB path through its straight RGB/alpha pair, but the final alpha is
    /// deliberately not required to equal the blend weight.  This is the
    /// narrow contract used by materials that replace coverage with an
    /// authored opacity value.
    static func analyzeIndependentAlphaUniform(
        outputUses: [Int],
        fragment: Unit,
        main: Unit.Function
    ) -> Int? {
        let tokens = fragment.tokens
        guard outputUses.count == 1,
              let output = outputUses.first,
              rootAssignment(output, tokens: tokens, body: main.bodyRange),
              let outputExpression = SceneAuthoredShaderColorTransferAnalyzer
                .assignmentExpression(
                    after: output, in: tokens, body: main.bodyRange
                ),
              let outputArguments = callArguments(
                  outputExpression, function: ["vec4", "float4"], count: 2
              ),
              let color = SceneAuthoredShaderTokenScanner.identifier(outputArguments[0]),
              let alpha = SceneAuthoredShaderTokenScanner.identifier(outputArguments[1]),
              let colorDefinition = uniqueDefinition(
                  color, types: ["vec3", "float3"], before: output,
                  tokens: tokens, body: main.bodyRange
              ),
              let alphaDefinition = uniqueDefinition(
                  alpha, types: ["float"], before: output,
                  tokens: tokens, body: main.bodyRange
              ),
              let colorWrite = uniqueAssignment(
                  color, after: colorDefinition, before: output,
                  tokens: tokens, body: main.bodyRange
              ),
              let blendExpression = SceneAuthoredShaderColorTransferAnalyzer
                  .assignmentExpression(
                      after: colorWrite, in: tokens, body: main.bodyRange
                  ),
              let blendArguments = callArguments(
                  blendExpression, function: ["ApplyBlending"], count: 4
              ),
              member(blendArguments[2], name: color, component: "rgb"),
              let baseArguments = callArguments(
                  blendArguments[1], function: ["mix", "lerp"], count: 3
              ),
              member(baseArguments[0], name: color, component: "rgb"),
              let sample = memberName(baseArguments[1], component: "rgb"),
              member(baseArguments[2], name: sample, component: "a"),
              blendHelper(fragment) != nil,
              let sampleDefinition = uniqueDefinition(
                  sample, types: ["vec4", "float4"], before: output,
                  tokens: tokens, body: main.bodyRange
              ),
              let sampleInitializer = SceneAuthoredShaderColorTransferAnalyzer
                  .assignmentExpression(
                      after: sampleDefinition,
                      in: tokens,
                      body: main.bodyRange
                  ),
              let slot = SceneAuthoredShaderColorTransferAnalyzer
                  .directTextureSampleSlot(sampleInitializer),
              let alphaExpression = SceneAuthoredShaderColorTransferAnalyzer
                  .assignmentExpression(
                      after: alphaDefinition,
                      in: tokens,
                      body: main.bodyRange
                  ),
              let alphaUniform = SceneAuthoredShaderTokenScanner.identifier(alphaExpression),
              fragment.declarations.contains(where: {
                  $0.storage == .uniform
                      && $0.typeName == "float"
                      && $0.arraySize == nil
                      && $0.name == alphaUniform
              }),
              main.bodyRange.filter({
                  ["texSample2D", "texture2D"].contains(tokens[$0].text)
              }).count == 1,
              helperFunctionsDoNotSampleTextures(fragment, excluding: main),
              exactUses(
                  sample,
                  expected: [
                      baseArguments[1].startIndex,
                      baseArguments[2].startIndex,
                  ],
                  afterDefinitionBefore: output,
                  tokens: tokens,
                  body: main.bodyRange
              ),
              exactUses(
                  alpha,
                  expected: [outputArguments[1].startIndex],
                  afterDefinitionBefore: outputExpression.endIndex,
                  tokens: tokens,
                  body: main.bodyRange
              ) else {
            return nil
        }
        return slot
    }

    /// Proves a generated straight-RGB flow that uses one sampled color as
    /// the blend base and copies that sample's alpha to the output unchanged.
    /// Auxiliary texture reads are limited to scalar channels, so only the
    /// sampled color slot needs an unpremultiply boundary.
    static func analyzeAlphaPreservingGeneratedRGB(
        fragmentSource source: String
    ) -> AlphaPreservingGeneratedRGBFact? {
        let syntax = SceneAuthoredShaderSyntaxAnalyzer.analyze(
            lexerOutput: SceneAuthoredShaderLexer.lex(
                source: source,
                stage: .fragment
            ),
            stage: .fragment
        )
        guard syntax.diagnostics.isEmpty,
              let fragment = syntax.unit,
              let main = fragment.functions.first(where: { $0.name == "main" })
        else { return nil }
        let outputUses = fragment.tokens.indices.filter {
            fragment.tokens[$0].text == "gl_FragColor"
        }
        return analyzeAlphaPreservingGeneratedRGB(
            outputUses: outputUses,
            fragment: fragment,
            main: main
        )
    }

    static func analyzeAlphaPreservingGeneratedRGB(
        outputUses: [Int],
        fragment: Unit,
        main: Unit.Function
    ) -> AlphaPreservingGeneratedRGBFact? {
        let tokens = fragment.tokens
        guard outputUses.count == 1,
              let output = outputUses.first,
              rootAssignment(output, tokens: tokens, body: main.bodyRange),
              let outputExpression = SceneAuthoredShaderColorTransferAnalyzer
                .assignmentExpression(after: output, in: tokens, body: main.bodyRange),
              let outputArguments = callArguments(
                outputExpression, function: ["vec4", "float4"], count: 2
              ), let color = SceneAuthoredShaderTokenScanner.identifier(outputArguments[0]),
              let alpha = SceneAuthoredShaderTokenScanner.identifier(outputArguments[1])
        else { return nil }
        // Color declaration: the initialized form (`vec3 color = init;`) puts the
        // initial value inline; the declaration-only form (`vec3 color;` + a
        // separate unconditional whole write) reaches the same dataflow — the
        // blend write reads `color.rgb` either way. Both converge on the blend
        // write used by the shared checks below.
        let colorWrite: Int
        if let initialized = uniqueDefinition(
            color, types: ["vec3", "float3"], before: output,
            tokens: tokens, body: main.bodyRange
        ) {
            guard let write = uniqueAssignment(
                color, after: initialized, before: output,
                tokens: tokens, body: main.bodyRange
            ) else { return nil }
            colorWrite = write
        } else if let declaration = uniqueUninitializedDeclaration(
            color, types: ["vec3", "float3"], before: output,
            tokens: tokens, body: main.bodyRange
        ) {
            guard let write = lastWholeAssignment(
                color, after: declaration, before: output,
                tokens: tokens, body: main.bodyRange
            ) else { return nil }
            colorWrite = write
        } else {
            return nil
        }
        guard let blendExpression = SceneAuthoredShaderColorTransferAnalyzer
                .assignmentExpression(after: colorWrite, in: tokens, body: main.bodyRange),
              let blendArguments = callArguments(
                blendExpression, function: ["ApplyBlending"], count: 4
              ), member(blendArguments[2], name: color, component: "rgb"),
              let baseArguments = callArguments(
                blendArguments[1], function: ["mix", "lerp"], count: 3
              ), member(baseArguments[0], name: color, component: "rgb"),
              let sample = memberName(baseArguments[1], component: "rgb"),
              member(baseArguments[2], name: sample, component: "a"),
              let alphaDefinition = uniqueDefinition(
                alpha, types: ["float"], before: output,
                tokens: tokens, body: main.bodyRange
              ),
              let alphaExpression = SceneAuthoredShaderColorTransferAnalyzer
                .assignmentExpression(
                    after: alphaDefinition, in: tokens, body: main.bodyRange
                ), member(alphaExpression, name: sample, component: "a"),
              [.normal, .additive, .pureRGB].contains(blendHelper(fragment)),
              helperFunctionsDoNotSampleTextures(fragment, excluding: main),
              let sampling = uniqueSampleSlotAllowingScalarAuxiliaries(
                sample, before: output, tokens: tokens, body: main.bodyRange
              ) else {
            return nil
        }
        guard exactUses(
                sample,
                expected: [
                    baseArguments[1].startIndex,
                    baseArguments[2].startIndex,
                    alphaExpression.startIndex,
                ],
                afterDefinitionBefore: output,
                tokens: tokens,
                body: main.bodyRange
              ), exactUses(
                alpha,
                expected: [outputArguments[1].startIndex],
                afterDefinitionBefore: outputExpression.endIndex,
                tokens: tokens,
                body: main.bodyRange
              ) else {
            return nil
        }
        return sampling
    }

    /// Source proof for a sampled-base scalar-opacity overlay blend: the one
    /// sampled color carrier supplies both the blend base (`.rgb`) and the
    /// terminal alpha (`.a`); the blend mode, overlay color, and opacity
    /// weight are authored without texture samples. Publishing the carrier's
    /// alpha keeps the output on the straight-color boundary. Only the
    /// initialized local form is accepted; a declaration-then-assignment
    /// color is deliberately left to fail-closed (the sibling proof
    /// `analyzeAlphaPreservingGeneratedRGB` owns that form).
    static func analyzeScalarOpacitySampledBaseBlend(
        outputUses: [Int],
        fragment: Unit,
        main: Unit.Function
    ) -> Int? {
        let tokens = fragment.tokens
        guard outputUses.count == 1,
              let output = outputUses.first,
              rootAssignment(output, tokens: tokens, body: main.bodyRange),
              let outputExpression = SceneAuthoredShaderColorTransferAnalyzer
                  .assignmentExpression(
                      after: output, in: tokens, body: main.bodyRange
                  ),
              let outputArguments = callArguments(
                  outputExpression, function: ["vec4", "float4"], count: 2
              ),
              let color = SceneAuthoredShaderTokenScanner.identifier(
                  outputArguments[0]
              ),
              let carrier = memberName(outputArguments[1], component: "a"),
              color != carrier,
              let colorDefinition = uniqueDefinition(
                  color, types: ["vec3", "float3"], before: output,
                  tokens: tokens, body: main.bodyRange
              ),
              let carrierDefinition = uniqueDefinition(
                  carrier, types: ["vec4", "float4"], before: colorDefinition,
                  tokens: tokens, body: main.bodyRange
              ),
              let colorExpression = SceneAuthoredShaderColorTransferAnalyzer
                  .assignmentExpression(
                      after: colorDefinition, in: tokens, body: main.bodyRange
                  ),
              let blendArguments = callArguments(
                  colorExpression, function: ["ApplyBlending"], count: 4
              ),
              member(blendArguments[1], name: carrier, component: "rgb"),
              let carrierInitializer = SceneAuthoredShaderColorTransferAnalyzer
                  .assignmentExpression(
                      after: carrierDefinition, in: tokens, body: main.bodyRange
                  ),
              let slot = SceneAuthoredShaderColorTransferAnalyzer
                  .directTextureSampleSlot(carrierInitializer),
              [.normal, .additive, .pureRGB].contains(blendHelper(fragment)),
              helperFunctionsDoNotSampleTextures(fragment, excluding: main),
              helpersDoNotSampleTexturesWide(fragment, excluding: main)
        else { return nil }
        // A second whole-color local could smuggle a sampled alpha around
        // the proven boundary, so the carrier must be the only one.
        let wholeColorLocals = main.bodyRange.filter { index in
            index > main.bodyRange.lowerBound && index < output
                && ["vec4", "float4"].contains(tokens[index - 1].text)
        }
        let sampleCalls = main.bodyRange.filter {
            SceneAuthoredShaderGeneratedStraightRGBAAnalyzer
                .textureSampleNames.contains(tokens[$0].text)
        }
        guard wholeColorLocals.count == 1,
              sampleCalls.count == 1,
              carrierInitializer.indices.contains(sampleCalls[0]) else {
            return nil
        }
        // The mode, overlay, and opacity arguments are authored without
        // samples (any builtin spelling) and without the carrier.
        for argument in [blendArguments[0], blendArguments[2], blendArguments[3]] {
            guard !argument.contains(where: {
                $0.text == carrier
                    || SceneAuthoredShaderGeneratedStraightRGBAAnalyzer
                        .textureSampleNames.contains($0.text)
            }) else { return nil }
        }
        // Every carrier and color use in main is one of the proven sites.
        let carrierUses = ((carrierDefinition + 1)..<outputExpression.endIndex)
            .filter { tokens[$0].text == carrier }
        let colorUses = ((colorDefinition + 1)..<outputExpression.endIndex)
            .filter { tokens[$0].text == color }
        guard carrierUses == [
                  blendArguments[1].startIndex,
                  outputArguments[1].startIndex,
              ].sorted(),
              colorUses == [outputArguments[0].startIndex] else {
            return nil
        }
        return slot
    }

    static func hasNormalBlendHelper(_ fragment: Unit, named name: String = "ApplyBlending") -> Bool {
        blendHelper(fragment, named: name) == .normal
    }

    private static func blendHelper(_ fragment: Unit, named name: String = "ApplyBlending") -> BlendHelper? {
        let matches = fragment.functions.filter { $0.name == name }
        guard matches.count == 1, let function = matches.first else { return nil }
        let tokens = fragment.tokens
        guard let names = SceneAuthoredShaderConditionalStraightUnionAnalyzer
                .blendParameterNames(function, fragment: fragment),
              function.bodyRange.count >= 5,
              tokens[function.bodyRange.lowerBound].text == "{",
              tokens[function.bodyRange.upperBound - 1].text == "}" else {
            return nil
        }
        if tokens[function.bodyRange.lowerBound + 1].text == "return" {
            let start = function.bodyRange.lowerBound + 2
            guard let semicolon = (start..<function.bodyRange.upperBound).first(
                where: { tokens[$0].text == ";" }
            ) else { return nil }
            let firstExpression = tokens[start..<semicolon]
            if semicolon == function.bodyRange.upperBound - 2,
               let arguments = callArguments(
                    firstExpression, function: ["mix", "lerp"], count: 3
               ), SceneAuthoredShaderTokenScanner.identifier(arguments[0]) == names[1],
               SceneAuthoredShaderTokenScanner.identifier(strippingParentheses(arguments[1])) == names[2],
               SceneAuthoredShaderTokenScanner.identifier(arguments[2]) == names[3] {
                return .normal
            }
            if texts(firstExpression) == [
                names[1], "+", names[2], "*", names[3],
            ] {
                return .additive
            }
        }
        guard let closure = SceneAuthoredShaderPreservedAlphaRGBHelperFilterAnalyzer
                .safeReadOnlyHelperClosure(
                    rootName: function.name,
                    fragment: fragment
                ),
              closure.allSatisfy({ helper in
                  !helper.bodyRange.contains(where: { index in
                      ["texSample2D", "texture2D"].contains(tokens[index].text)
                  })
              }) else { return nil }
        return .pureRGB
    }

    private static func intersectAlphaSampleUse(
        _ expression: ArraySlice<Token>,
        sample: String,
        weight: ArraySlice<Token>
    ) -> Int? {
        guard expression.count == weight.count + 4,
              texts(expression.prefix(4)) == [sample, ".", "a", "*"],
              texts(expression.dropFirst(4)) == texts(weight) else {
            return nil
        }
        return expression.startIndex
    }

    private static func uniqueSampleSlot(
        _ name: String,
        before boundary: Int,
        tokens: [Token],
        body: Range<Int>
    ) -> Int? {
        guard let definition = uniqueDefinition(
            name, types: ["vec4", "float4"], before: boundary,
            tokens: tokens, body: body
        ), let expression = SceneAuthoredShaderColorTransferAnalyzer
            .assignmentExpression(after: definition, in: tokens, body: body),
              let slot = SceneAuthoredShaderColorTransferAnalyzer
                .directTextureSampleSlot(expression) else {
            return nil
        }
        let samples = body.filter {
            ["texSample2D", "texture2D"].contains(tokens[$0].text)
        }
        return samples.count == 1 ? slot : nil
    }

    private static func uniqueSampleSlotAllowingScalarAuxiliaries(
        _ name: String,
        before boundary: Int,
        tokens: [Token],
        body: Range<Int>
    ) -> AlphaPreservingGeneratedRGBFact? {
        guard let definition = uniqueDefinition(
            name, types: ["vec4", "float4"], before: boundary,
            tokens: tokens, body: body
        ), let expression = SceneAuthoredShaderColorTransferAnalyzer
            .assignmentExpression(after: definition, in: tokens, body: body),
              let slot = SceneAuthoredShaderColorTransferAnalyzer
                .directTextureSampleSlot(expression) else {
            return nil
        }
        let sampleIndices = body.filter {
            ["texSample2D", "texture2D"].contains(tokens[$0].text)
        }
        guard !sampleIndices.isEmpty,
              sampleIndices.allSatisfy({ $0 < boundary }) else { return nil }
        var colorSamples: [Int] = []
        var scalarSampleCallCounts: [Int: Int] = [:]
        for index in sampleIndices {
            guard index + 1 < boundary, tokens[index + 1].text == "(",
                  let closing = matchingClose(
                    opening: index + 1, before: boundary, tokens: tokens
                  ), let sampledSlot = SceneAuthoredShaderColorTransferAnalyzer
                    .directTextureSampleSlot(tokens[index...closing]) else {
                return nil
            }
            let scalarRead = closing + 2 < boundary
                && tokens[closing + 1].text == "."
                && ["r", "g", "b", "a", "x", "y", "z", "w"]
                    .contains(tokens[closing + 2].text)
            if scalarRead {
                scalarSampleCallCounts[sampledSlot, default: 0] += 1
            } else {
                colorSamples.append(sampledSlot)
            }
        }
        guard colorSamples == [slot],
              scalarSampleCallCounts[slot] == nil,
              sampleIndices.count <= 16 else { return nil }
        return .init(
            sourceSlot: slot,
            scalarSampleCallCounts: scalarSampleCallCounts
        )
    }

    private static func helperFunctionsDoNotSampleTextures(
        _ fragment: Unit,
        excluding main: Unit.Function
    ) -> Bool {
        let tokens = fragment.tokens
        return fragment.functions.allSatisfy { function in
            function.name == main.name || !function.bodyRange.contains(where: {
                ["texSample2D", "texture2D"].contains(tokens[$0].text)
            })
        }
    }

    /// Same check as `helperFunctionsDoNotSampleTextures` against the full
    /// builtin sample-name family, so a Lod/texelFetch spelling inside a
    /// helper cannot smuggle a second color source past this proof.
    private static func helpersDoNotSampleTexturesWide(
        _ fragment: Unit,
        excluding main: Unit.Function
    ) -> Bool {
        let tokens = fragment.tokens
        return fragment.functions.allSatisfy { function in
            function.name == main.name || !function.bodyRange.contains(where: {
                SceneAuthoredShaderGeneratedStraightRGBAAnalyzer
                    .textureSampleNames.contains(tokens[$0].text)
            })
        }
    }

    private static func matchingClose(
        opening: Int,
        before boundary: Int,
        tokens: [Token]
    ) -> Int? {
        var depth = 0
        for index in opening..<boundary {
            switch tokens[index].text {
            case "(": depth += 1
            case ")":
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
            guard depth >= 0 else { return nil }
        }
        return nil
    }

    private static func uniqueDefinition(
        _ name: String,
        types: Set<String>,
        before boundary: Int,
        tokens: [Token],
        body: Range<Int>
    ) -> Int? {
        let matches = body.filter { index in
            index > body.lowerBound && index + 1 < boundary
                && tokens[index].text == name
                && types.contains(tokens[index - 1].text)
                && tokens[index + 1].text == "="
        }
        guard matches.count == 1, let match = matches.first,
              SceneAuthoredShaderColorTransferAnalyzer.isUnconditionalWrite(
                match, tokens: tokens, body: body
              ) else { return nil }
        return match
    }

    /// Finds a `type name;` declaration without initializer. Some authored
    /// shaders declare the color local first and assign it in a later
    /// statement; this is the same dataflow as the initialized form.
    private static func uniqueUninitializedDeclaration(
        _ name: String,
        types: Set<String>,
        before boundary: Int,
        tokens: [Token],
        body: Range<Int>
    ) -> Int? {
        let matches = body.filter { index in
            index > body.lowerBound && index + 1 < boundary
                && tokens[index].text == name
                && types.contains(tokens[index - 1].text)
                && tokens[index + 1].text == ";"
        }
        guard matches.count == 1 else { return nil }
        return matches.first
    }

    /// Finds the last whole assignment to `name` before `boundary`. Used with
    /// `uniqueUninitializedDeclaration` to locate the blend write (the last
    /// statement that assigns the color local before the output).
    private static func lastWholeAssignment(
        _ name: String,
        after declaration: Int,
        before boundary: Int,
        tokens: [Token],
        body: Range<Int>
    ) -> Int? {
        let matches = ((declaration + 1)..<boundary).filter {
            tokens[$0].text == name && tokens[$0 + 1].text == "="
        }
        guard matches.count >= 1, let match = matches.last,
              SceneAuthoredShaderColorTransferAnalyzer.isUnconditionalWrite(
                match, tokens: tokens, body: body
              ) else { return nil }
        return match
    }

    private static func uniqueAssignment(
        _ name: String,
        after definition: Int,
        before boundary: Int,
        tokens: [Token],
        body: Range<Int>
    ) -> Int? {
        let matches = ((definition + 1)..<boundary).filter {
            tokens[$0].text == name && tokens[$0 + 1].text == "="
        }
        guard matches.count == 1, let match = matches.first,
              SceneAuthoredShaderColorTransferAnalyzer.isUnconditionalWrite(
                match, tokens: tokens, body: body
              ) else { return nil }
        return match
    }

    private static func callArguments(
        _ expression: ArraySlice<Token>,
        function: Set<String>,
        count: Int
    ) -> [ArraySlice<Token>]? {
        guard expression.count >= 3,
              function.contains(expression.first?.text ?? ""),
              expression[expression.index(after: expression.startIndex)].text == "(",
              expression.last?.text == ")" else { return nil }
        let content = expression.dropFirst(2).dropLast()
        let result = split(content)
        return result.count == count ? result : nil
    }

    private static func split(
        _ tokens: ArraySlice<Token>
    ) -> [ArraySlice<Token>] {
        guard !tokens.isEmpty else { return [] }
        var result: [ArraySlice<Token>] = []
        var depth = 0
        var start = tokens.startIndex
        for index in tokens.indices {
            switch tokens[index].text {
            case "(", "[": depth += 1
            case ")", "]": depth -= 1
            case "," where depth == 0:
                guard start < index else { return [] }
                result.append(tokens[start..<index])
                start = tokens.index(after: index)
            default: break
            }
            guard depth >= 0 else { return [] }
        }
        guard depth == 0, start < tokens.endIndex else { return [] }
        result.append(tokens[start..<tokens.endIndex])
        return result
    }

    private static func strippingParentheses(
        _ tokens: ArraySlice<Token>
    ) -> ArraySlice<Token> {
        guard tokens.count == 3,
              tokens.first?.text == "(", tokens.last?.text == ")" else {
            return tokens
        }
        return tokens.dropFirst().dropLast()
    }

    private static func member(
        _ tokens: ArraySlice<Token>,
        name: String,
        component: String
    ) -> Bool {
        memberName(tokens, component: component) == name
    }

    private static func memberName(
        _ tokens: ArraySlice<Token>,
        component: String
    ) -> String? {
        guard tokens.count == 3,
              tokens[tokens.startIndex].kind == .identifier,
              tokens[tokens.index(after: tokens.startIndex)].text == ".",
              tokens[tokens.index(tokens.startIndex, offsetBy: 2)].text
                == component else { return nil }
        return tokens[tokens.startIndex].text
    }

    private static func exactUses(
        _ name: String,
        expected: [Int],
        afterDefinitionBefore boundary: Int,
        tokens: [Token],
        body: Range<Int>
    ) -> Bool {
        guard let definition = body.first(where: {
            $0 < boundary && tokens[$0].text == name
                && $0 + 1 < boundary && tokens[$0 + 1].text == "="
        }) else { return false }
        return ((definition + 1)..<boundary).filter {
            tokens[$0].text == name
        } == expected.sorted()
    }

    private static func rootAssignment(
        _ index: Int,
        tokens: [Token],
        body: Range<Int>
    ) -> Bool {
        index + 1 < tokens.count && tokens[index + 1].text == "="
            && body.contains(index)
            && SceneAuthoredShaderColorTransferAnalyzer.isUnconditionalWrite(
                index, tokens: tokens, body: body
            )
    }

    private static func texts(_ tokens: ArraySlice<Token>) -> [String] {
        tokens.map(\.text)
    }
}
