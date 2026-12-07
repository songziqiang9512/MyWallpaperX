nonisolated enum SceneAuthoredShaderVectorConversion {
    private static let componentWiseBuiltIns: Set<String> = [
        "abs", "ceil", "clamp", "floor", "frac", "fract", "max", "min", "pow",
        "round", "saturate", "sign", "smoothstep", "step", "trunc",
    ]

    nonisolated private struct Conversion: Hashable {
        let range: Range<Int>
        let suffix: String
    }

    nonisolated private struct Operand: Hashable {
        let range: Range<Int>
        let type: SceneAuthoredShaderValueType
    }

    private static func conversions(
        in tokens: [SceneAuthoredShaderToken],
        unit: SceneAuthoredShaderSyntaxUnit
    ) -> [Conversion] {
        tokens.indices.flatMap { index -> [Conversion] in
            guard ["=", "+=", "-=", "*=", "/="].contains(tokens[index].text),
                  index > 0,
                  tokens[index - 1].kind == .identifier,
                  let targetWidth = assignmentWidth(
                    at: index - 1, tokens: tokens, in: unit
                ),
                  let end = statementEnd(after: index, in: tokens) else {
                return []
            }
            if targetWidth == 2,
               let expression = SceneAuthoredShaderBuiltInVectorConversion.componentExpression(
                   (index + 1)..<end, tokens: tokens, unit: unit,
                   permitsVectorTruncation: true
               ), expression.type == .float2,
               expression.conversions.allSatisfy({ $0.narrowingSuffix != nil }) {
                // A complete typed proof owns this assignment, including a
                // proof that needs no conversion. Do not flatten its children
                // to the assignment width through the legacy fallback.
                return expression.conversions.compactMap { value in
                    value.narrowingSuffix.map { Conversion(range: value.range, suffix: $0) }
                }
            }
            if targetWidth > 1,
               let conversion = directConstructorConversion(
                expression: (index + 1)..<end,
                targetWidth: targetWidth,
                tokens: tokens
            ) {
                return [conversion]
            }
            if targetWidth > 1,
               let conversion = componentWiseBuiltInConversion(
                   expression: (index + 1)..<end,
                   targetWidth: targetWidth,
                   before: index,
                   tokens: tokens,
                   unit: unit
               ) {
                return [conversion]
            }
            if targetWidth == 1,
               let conversion = scalarComponentWiseExpressionConversion(
                   expression: (index + 1)..<end,
                   before: index,
                   tokens: tokens,
                   unit: unit
               ) {
                return [conversion]
            }
            guard let operands = multiplicativeOperands(
                tokens[(index + 1)..<end],
                before: index,
                allTokens: tokens,
                unit: unit
            ) else {
                return targetWidth > 1
                    ? contextualComponentConversions(
                        expression: (index + 1)..<end,
                        targetWidth: targetWidth,
                        before: index,
                        tokens: tokens,
                        unit: unit
                    ) ?? []
                    : []
            }
            let vectorOperands = operands.filter { floatVectorWidth($0.type) != nil }
            guard let operationWidth = vectorOperands.compactMap({
                floatVectorWidth($0.type)
            }).min(), operationWidth >= targetWidth else { return [] }
            var result = vectorOperands.compactMap { operand -> Conversion? in
                guard let width = floatVectorWidth(operand.type),
                      width > operationWidth,
                      let suffix = narrowingSuffix(from: width, to: operationWidth)
                else { return nil }
                return Conversion(range: operand.range, suffix: suffix)
            }
            if operationWidth > targetWidth,
               let suffix = narrowingSuffix(from: operationWidth, to: targetWidth) {
                result.append(.init(range: (index + 1)..<end, suffix: suffix))
            }
            return result
        }
    }

    private static func directConstructorConversion(
        expression: Range<Int>,
        targetWidth: Int,
        tokens: [SceneAuthoredShaderToken]
    ) -> Conversion? {
        guard expression.count >= 3,
              tokens[expression.lowerBound].kind == .identifier,
              let source = SceneAuthoredShaderValueType(
                authoredName: tokens[expression.lowerBound].text
              ), let sourceWidth = floatVectorWidth(source),
              sourceWidth > targetWidth,
              tokens[expression.lowerBound + 1].text == "(",
              SceneAuthoredShaderTokenScanner.matchingParenthesis(
                tokens: tokens,
                opening: expression.lowerBound + 1
              ) == expression.upperBound - 1,
              let suffix = narrowingSuffix(
                from: sourceWidth,
                to: targetWidth
              ) else { return nil }
        return .init(range: expression, suffix: suffix)
    }

    /// Wallpaper Engine's HLSL-facing authored dialect permits a float target
    /// to take the first lane of one component-wise vector expression. Keep
    /// that conversion explicit for Metal/GLSL only when every vector operand
    /// has the same statically known width and every call is a component-wise
    /// built-in or a matching vector constructor. Unknown/user functions,
    /// mixed widths, indexing and control expressions remain unchanged so the
    /// downstream compiler can reject them.
    private static func scalarComponentWiseExpressionConversion(
        expression: Range<Int>,
        before limit: Int,
        tokens: [SceneAuthoredShaderToken],
        unit: SceneAuthoredShaderSyntaxUnit
    ) -> Conversion? {
        let punctuation: Set<String> = [
            "+", "-", "*", "/", "(", ")", ",",
        ]
        var vectorWidths = Set<Int>()
        var index = expression.lowerBound
        while index < expression.upperBound {
            let token = tokens[index]
            if token.kind == .number || punctuation.contains(token.text) {
                index += 1
                continue
            }
            guard token.kind == .identifier else { return nil }
            if index > expression.lowerBound, tokens[index - 1].text == "." {
                return nil
            }
            if index + 1 < expression.upperBound,
               tokens[index + 1].text == "(" {
                if let constructor = SceneAuthoredShaderValueType(
                    authoredName: token.text
                ) {
                    guard let width = floatVectorWidth(constructor), width > 1
                    else { return nil }
                    vectorWidths.insert(width)
                } else {
                    guard componentWiseBuiltIns.contains(token.text),
                          !unit.functions.contains(where: {
                              $0.name == token.text
                          }) else { return nil }
                }
                index += 1
                continue
            }
            guard let source = SceneAuthoredShaderGlobalReferenceAnalyzer.valueType(
                    at: index, tokens: tokens, in: unit
                ) else { return nil }
            if index + 2 < expression.upperBound,
               tokens[index + 1].text == ".",
               tokens[index + 2].kind == .identifier {
                guard let swizzled = swizzleType(tokens[index + 2].text)
                else { return nil }
                if let width = floatVectorWidth(swizzled) {
                    vectorWidths.insert(width)
                } else if swizzled != .float {
                    return nil
                }
                index += 3
                continue
            }
            if let width = floatVectorWidth(source) {
                vectorWidths.insert(width)
            } else if ![.float, .int, .uint].contains(source) {
                return nil
            }
            index += 1
        }
        guard vectorWidths.count == 1,
              let width = vectorWidths.first,
              let suffix = narrowingSuffix(from: width, to: 1) else {
            return nil
        }
        return .init(range: expression, suffix: suffix)
    }

    /// Component-wise GLSL built-ins preserve the single active vector width
    /// when every other argument is scalar. If that proven result is assigned
    /// to a narrower vector, apply the same explicit shrink used elsewhere.
    /// User-defined overloads, mixed vector widths, swizzles wider than the
    /// target, and compound expressions remain closed.
    private static func componentWiseBuiltInConversion(
        expression: Range<Int>,
        targetWidth: Int,
        before limit: Int,
        tokens: [SceneAuthoredShaderToken],
        unit: SceneAuthoredShaderSyntaxUnit
    ) -> Conversion? {
        guard expression.count >= 3,
              tokens[expression.lowerBound].kind == .identifier,
              tokens[expression.lowerBound + 1].text == "(",
              SceneAuthoredShaderTokenScanner.matchingParenthesis(
                  tokens: tokens,
                  opening: expression.lowerBound + 1
              ) == expression.upperBound - 1 else { return nil }
        let function = tokens[expression.lowerBound].text
        guard componentWiseBuiltIns.contains(function),
              !unit.functions.contains(where: { $0.name == function }) else { return nil }
        var widths = Set<Int>()
        var index = expression.lowerBound + 2
        while index < expression.upperBound - 1 {
            let token = tokens[index]
            guard token.kind == .identifier else {
                index += 1
                continue
            }
            if index + 1 < expression.upperBound,
               tokens[index + 1].text == "(" {
                guard componentWiseBuiltIns.contains(token.text)
                        || SceneAuthoredShaderValueType(authoredName: token.text) != nil
                else { return nil }
                index += 1
                continue
            }
            if index > expression.lowerBound,
               tokens[index - 1].text == "." {
                index += 1
                continue
            }
            guard let source = SceneAuthoredShaderGlobalReferenceAnalyzer.valueType(
                    at: index, tokens: tokens, in: unit
                ) else { return nil }
            var width = floatVectorWidth(source)
            if index + 2 < expression.upperBound,
               tokens[index + 1].text == ".",
               tokens[index + 2].kind == .identifier {
                guard let swizzle = swizzleType(tokens[index + 2].text) else {
                    return nil
                }
                width = floatVectorWidth(swizzle)
                index += 2
            }
            if let width { widths.insert(width) }
            else if ![.float, .int, .uint].contains(source) { return nil }
            index += 1
        }
        guard widths.count == 1, let sourceWidth = widths.first,
              sourceWidth > targetWidth,
              let suffix = narrowingSuffix(from: sourceWidth, to: targetWidth)
        else { return nil }
        return .init(range: expression, suffix: suffix)
    }

    static func assignmentBoundaries(
        in tokens: [SceneAuthoredShaderToken],
        unit: SceneAuthoredShaderSyntaxUnit,
        textureCoordinate: Bool = false
    ) -> (starts: [Int: Int], ends: [Int: [String]]) {
        let intrinsicConversions = SceneAuthoredShaderBuiltInVectorConversion
            .intrinsicExpressions(in: tokens, unit: unit)
            .filter { $0.conversions.allSatisfy { $0.narrowingSuffix != nil } }
            .flatMap(\.conversions).compactMap { value in
                value.narrowingSuffix.map { Conversion(range: value.range, suffix: $0) }
            }
        let values = Set(conversions(in: tokens, unit: unit)
            + returnConversions(in: tokens, unit: unit)
            + componentConversions(in: tokens, unit: unit, textureCoordinate: textureCoordinate)
            + intrinsicConversions)
        let starts = Dictionary(grouping: values, by: { $0.range.lowerBound })
            .mapValues(\.count)
        let ends = Dictionary(grouping: values, by: { $0.range.upperBound })
            .mapValues { $0.sorted { $0.range.count < $1.range.count }.map(\.suffix) }
        return (starts, ends)
    }

    /// Every conversion is attached to its original operation span, so a
    /// compound operand is evaluated once and precedence is unchanged.
    private static func componentConversions(
        in tokens: [SceneAuthoredShaderToken], unit: SceneAuthoredShaderSyntaxUnit,
        textureCoordinate: Bool
    ) -> [Conversion] {
        var result: [Conversion] = []
        func arithmetic(_ range: Range<Int>) {
            guard let expression = SceneAuthoredShaderBuiltInVectorConversion.componentExpression(
                range, tokens: tokens, unit: unit, permitsVectorTruncation: true
            ), expression.type == .float2,
               expression.conversions.allSatisfy({ $0.narrowingSuffix != nil }) else { return }
            result += expression.conversions.compactMap { value in
                value.narrowingSuffix.map { Conversion(range: value.range, suffix: $0) }
            }
        }
        func coordinate(_ range: Range<Int>) {
            arithmetic(range)
            // Preserve the old direct sampler-value rule. A wider compound
            // with no float2 common-type boundary remains compiler-owned.
            if let suffix = suffixForTextureCoordinate(tokens: tokens, range: range, unit: unit) {
                result.append(Conversion(range: range, suffix: suffix))
            }
        }
        if textureCoordinate { coordinate(tokens.startIndex..<tokens.endIndex) }
        else { arithmetic(tokens.startIndex..<tokens.endIndex) }
        for index in tokens.indices {
            if ["=", "+=", "-=", "*=", "/=", "return"].contains(tokens[index].text),
               let end = statementEnd(after: index, in: tokens) {
                arithmetic((index + 1)..<end)
            }
            guard tokens[index].kind == .identifier,
                  index + 1 < tokens.count, tokens[index + 1].text == "(",
                  let closing = SceneAuthoredShaderTokenScanner.matchingParenthesis(tokens: tokens, opening: index + 1),
                  let arguments = SceneAuthoredShaderBuiltInVectorConversion.argumentRanges(
                    opening: index + 1, closing: closing, tokens: tokens
                  ) else { continue }
            // Prove arithmetic inside each argument independently, without
            // inferring the enclosing call's result or moving a conversion
            // across that call.
            for argument in arguments { arithmetic(argument) }
            guard ["texSample2D", "texture2D"].contains(tokens[index].text),
                  !unit.functions.contains(where: { $0.name == tokens[index].text }),
                  arguments.count == 2, arguments[0].count == 1 else { continue }
            let sampler = tokens[arguments[0].lowerBound]
            guard unit.declarations.contains(where: { $0.name == sampler.text && $0.typeName == "sampler2D" }),
                  let uses = SceneAuthoredShaderGlobalReferenceAnalyzer.exactReferenceIndices(sampler.text, in: unit),
                  uses.contains(where: { unit.tokens[$0] == sampler }) else { continue }
            coordinate(arguments[1])
        }
        return result
    }

    /// A float-vector function may return the leading lanes of one wider value.
    /// Original token identity locates its function even when the Metal
    /// emitter supplies a body slice. Calls remain one evaluation, and an
    /// unknown, array or shadowed value leaves the compiler rejection intact.
    private static func returnConversions(
        in tokens: [SceneAuthoredShaderToken],
        unit: SceneAuthoredShaderSyntaxUnit
    ) -> [Conversion] {
        return tokens.indices.compactMap { index in
            guard tokens[index].text == "return",
                  let originalIndex = unit.tokens.firstIndex(of: tokens[index]),
                  let function = unit.functions.first(where: {
                      $0.bodyRange.contains(originalIndex)
                  }),
                  let targetType = SceneAuthoredShaderValueType(authoredName: function.returnType),
                  targetType == .float2 || targetType == .float3,
                  let end = statementEnd(after: index, in: tokens),
                  index + 1 < end else { return nil }
            let expression = (index + 1)..<end
            let first = tokens[expression.lowerBound]
            let sourceType: SceneAuthoredShaderValueType?
            if expression.count == 1 {
                sourceType = first.kind == .identifier
                    && !unit.tokens.contains(where: { $0.text == "struct" })
                    ? SceneAuthoredShaderGlobalReferenceAnalyzer.valueType(
                        at: expression.lowerBound, tokens: tokens, in: unit
                    ) : nil
            } else if expression.count >= 3,
                      tokens[expression.lowerBound + 1].text == "(",
                      SceneAuthoredShaderTokenScanner.matchingParenthesis(
                          tokens: tokens, opening: expression.lowerBound + 1
                      ) == expression.upperBound - 1 {
                let candidates = unit.functions.filter { $0.name == first.text }
                let unshadowedCall = unit.tokens.indices.allSatisfy { reference in
                    guard unit.tokens[reference].text == first.text else { return true }
                    return reference + 1 < unit.tokens.count
                        && unit.tokens[reference + 1].text == "("
                        && (reference == 0 || unit.tokens[reference - 1].text != ".")
                }
                if candidates.isEmpty {
                    sourceType = SceneAuthoredShaderValueType(authoredName: first.text)
                } else if candidates.count == 1 && unshadowedCall {
                    sourceType = SceneAuthoredShaderValueType(authoredName: candidates[0].returnType)
                } else {
                    sourceType = nil
                }
            } else {
                sourceType = nil
            }
            guard let sourceType,
                  let suffix = narrowingSuffix(from: sourceType, to: targetType) else { return nil }
            return .init(range: expression, suffix: suffix)
        }
    }

    static func suffix(
        forIdentifierAt index: Int,
        in tokens: [SceneAuthoredShaderToken],
        unit: SceneAuthoredShaderSyntaxUnit
    ) -> String? {
        guard tokens.indices.contains(index),
              tokens[index].kind == .identifier,
              let opening = enclosingCallOpening(for: index, in: tokens),
              opening > 0,
              let closing = SceneAuthoredShaderTokenScanner.matchingParenthesis(tokens: tokens, opening: opening),
              tokens[opening - 1].kind == .identifier,
              let argumentIndex = standaloneArgumentIndex(
                  containing: index,
                  opening: opening,
                  closing: closing,
                  tokens: tokens
              ) else { return nil }
        let candidates = unit.functions.filter { $0.name == tokens[opening - 1].text }
        let profiles = candidates.compactMap { parameterTypes(for: $0, unit: unit) }
        let targetTypes = Set(profiles.compactMap { profile in
            profile.indices.contains(argumentIndex) ? profile[argumentIndex] : nil
        })
        let sourceTypes = Set(unit.declarations.compactMap { declaration in
            declaration.name == tokens[index].text
                ? SceneAuthoredShaderValueType(authoredName: declaration.typeName)
                : nil
        })
        guard !candidates.isEmpty,
              profiles.count == candidates.count,
              targetTypes.count == 1,
              sourceTypes.count == 1,
              let target = targetTypes.first,
              let source = sourceTypes.first else { return nil }
        return narrowingSuffix(from: source, to: target)
    }

    static func suffixForTextureSample(
        tokens: [SceneAuthoredShaderToken],
        start: Int,
        closing: Int
    ) -> String? {
        guard start >= 2,
              closing + 1 < tokens.count,
              tokens[start - 1].text == "=",
              tokens[closing + 1].text == ";",
              tokens[start - 2].kind == .identifier else { return nil }
        var targets: Set<SceneAuthoredShaderValueType> = []
        for index in 0..<(start - 1) where index + 1 < tokens.count {
            guard tokens[index + 1].text == tokens[start - 2].text,
                  let type = SceneAuthoredShaderValueType(
                      authoredName: tokens[index].text
                  ) else { continue }
            targets.insert(type)
        }
        guard targets.count == 1, let target = targets.first else { return nil }
        if target == .float { return "x" }
        return narrowingSuffix(from: .float4, to: target)
    }

    private static func suffixForTextureCoordinate(
        tokens: [SceneAuthoredShaderToken],
        range: Range<Int>,
        unit: SceneAuthoredShaderSyntaxUnit
    ) -> String? {
        guard range.count == 1,
              tokens[range.lowerBound].kind == .identifier,
              let source = SceneAuthoredShaderGlobalReferenceAnalyzer.valueType(
                    at: range.lowerBound, tokens: tokens, in: unit
                ) else { return nil }
        return narrowingSuffix(from: source, to: .float2)
    }

    private static func multiplicativeOperands(
        _ expression: ArraySlice<SceneAuthoredShaderToken>,
        before limit: Int,
        allTokens: [SceneAuthoredShaderToken],
        unit: SceneAuthoredShaderSyntaxUnit
    ) -> [Operand]? {
        var operands: [Operand] = []
        var index = expression.startIndex
        var expectsOperand = true
        while index < expression.endIndex {
            let token = expression[index]
            if token.kind == .number {
                guard expectsOperand else { return nil }
                operands.append(.init(range: index..<(index + 1), type: .float))
                expectsOperand = false
            } else if token.kind == .identifier {
                guard expectsOperand else { return nil }
                if index + 1 < expression.endIndex,
                   expression[index + 1].text == "(" {
                    guard let operand = componentWiseUnaryOperand(
                        at: index,
                        expression: expression,
                        before: limit,
                        allTokens: allTokens,
                        unit: unit
                    ) else { return nil }
                    operands.append(operand)
                    index = operand.range.upperBound - 1
                    expectsOperand = false
                    index += 1
                    continue
                }
                guard let declared = SceneAuthoredShaderGlobalReferenceAnalyzer.valueType(
                    at: index, tokens: allTokens, in: unit
                ) else { return nil }
                var valueType = declared
                let start = index
                if index + 2 < expression.endIndex,
                   expression[index + 1].text == ".",
                   expression[index + 2].kind == .identifier {
                    guard let swizzled = swizzleType(expression[index + 2].text)
                    else { return nil }
                    valueType = swizzled
                    index += 2
                }
                guard valueType == .float || floatVectorWidth(valueType) != nil else {
                    return nil
                }
                operands.append(.init(range: start..<(index + 1), type: valueType))
                expectsOperand = false
            } else if ["+", "-"].contains(token.text), expectsOperand {
                // Unary signs preserve the following operand type.
            } else if ["*", "/"].contains(token.text), !expectsOperand {
                expectsOperand = true
            } else {
                return nil
            }
            index += 1
        }
        guard !expectsOperand, operands.contains(where: {
            floatVectorWidth($0.type) != nil
        }) else { return nil }
        return operands
    }

    /// Treats a proven unary component-wise built-in as one multiplicative
    /// operand. Wallpaper Engine's authored dialect applies the same implicit
    /// vector-width conversion to `round(value) * widerVector` as it does to
    /// bare vector operands. User-defined overloads and compound arguments
    /// remain outside this rule.
    private static func componentWiseUnaryOperand(
        at index: Int,
        expression: ArraySlice<SceneAuthoredShaderToken>,
        before limit: Int,
        allTokens: [SceneAuthoredShaderToken],
        unit: SceneAuthoredShaderSyntaxUnit
    ) -> Operand? {
        guard componentWiseBuiltIns.contains(expression[index].text),
              !unit.functions.contains(where: {
                  $0.name == expression[index].text
              }), index + 1 < expression.endIndex,
              expression[index + 1].text == "(",
              let close = SceneAuthoredShaderTokenScanner.matchingParenthesis(
                  tokens: allTokens,
                  opening: index + 1
              ), close < expression.endIndex else { return nil }
        var argument = (index + 2)..<close
        while argument.count >= 2,
              allTokens[argument.lowerBound].text == "(",
              SceneAuthoredShaderTokenScanner.matchingParenthesis(
                  tokens: allTokens,
                  opening: argument.lowerBound
              ) == argument.upperBound - 1 {
            argument = (argument.lowerBound + 1)..<(argument.upperBound - 1)
        }
        guard !argument.isEmpty,
              allTokens[argument.lowerBound].kind == .identifier,
              let declared = SceneAuthoredShaderGlobalReferenceAnalyzer.valueType(
                    at: argument.lowerBound, tokens: allTokens, in: unit
                ) else { return nil }
        let type: SceneAuthoredShaderValueType
        if argument.count == 1 {
            type = declared
        } else if argument.count == 3,
                  allTokens[argument.lowerBound + 1].text == ".",
                  allTokens[argument.lowerBound + 2].kind == .identifier,
                  let swizzled = swizzleType(
                      allTokens[argument.lowerBound + 2].text
                  ) {
            type = swizzled
        } else {
            return nil
        }
        guard type == .float || floatVectorWidth(type) != nil else {
            return nil
        }
        return .init(range: index..<(close + 1), type: type)
    }

    private static func contextualComponentConversions(
        expression: Range<Int>,
        targetWidth: Int,
        before limit: Int,
        tokens: [SceneAuthoredShaderToken],
        unit: SceneAuthoredShaderSyntaxUnit
    ) -> [Conversion]? {
        var result: [Conversion] = []
        var depth = 0
        var index = expression.lowerBound
        while index < expression.upperBound {
            let token = tokens[index]
            if token.kind == .number {
                index += 1
                continue
            }
            if ["+", "-", "*", "/"].contains(token.text) {
                index += 1
                continue
            }
            if token.text == "(" {
                depth += 1
                index += 1
                continue
            }
            if token.text == ")" {
                depth -= 1
                guard depth >= 0 else { return nil }
                index += 1
                continue
            }
            if token.text == "," {
                guard depth > 0 else { return nil }
                index += 1
                continue
            }
            guard token.kind == .identifier else { return nil }
            if index > expression.lowerBound, tokens[index - 1].text == "." {
                index += 1
                continue
            }
            if index + 1 < expression.upperBound, tokens[index + 1].text == "(" {
                if let constructor = SceneAuthoredShaderValueType(
                    authoredName: token.text
                ) {
                    guard constructor == .float
                            || floatVectorWidth(constructor).map({
                                $0 <= targetWidth
                            }) == true else { return nil }
                } else {
                    guard componentWiseBuiltIns.contains(token.text),
                          !unit.functions.contains(where: {
                              $0.name == token.text
                          }) else { return nil }
                }
                index += 1
                continue
            }
            guard let source = SceneAuthoredShaderGlobalReferenceAnalyzer.valueType(
                    at: index, tokens: tokens, in: unit
                ) else { return nil }
            if index + 2 < expression.upperBound,
               tokens[index + 1].text == ".",
               tokens[index + 2].kind == .identifier {
                guard let explicit = swizzleType(tokens[index + 2].text),
                      explicit == .float
                        || floatVectorWidth(explicit).map({ $0 <= targetWidth }) == true
                else { return nil }
                index += 3
                continue
            }
            if [.float, .int, .uint].contains(source) {
                index += 1
                continue
            }
            guard let sourceWidth = floatVectorWidth(source) else { return nil }
            if sourceWidth > targetWidth {
                guard let suffix = narrowingSuffix(from: sourceWidth, to: targetWidth)
                else { return nil }
                result.append(.init(range: index..<(index + 1), suffix: suffix))
            }
            index += 1
        }
        guard depth == 0, !result.isEmpty else { return nil }
        return result
    }

    private static func swizzleType(_ text: String) -> SceneAuthoredShaderValueType? {
        guard (1...4).contains(text.count),
              text.allSatisfy({ "xyzwrgba".contains($0) }) else { return nil }
        switch text.count {
        case 1: return .float
        case 2: return .float2
        case 3: return .float3
        case 4: return .float4
        default: return nil
        }
    }

    private static func narrowingSuffix(
        from source: SceneAuthoredShaderValueType,
        to target: SceneAuthoredShaderValueType
    ) -> String? {
        guard let sourceWidth = floatVectorWidth(source),
              let targetWidth = floatVectorWidth(target) else { return nil }
        return narrowingSuffix(from: sourceWidth, to: targetWidth)
    }

    private static func narrowingSuffix(from source: Int, to target: Int) -> String? {
        switch (source, target) {
        case (2, 1), (3, 1), (4, 1): "x"
        case (4, 3): "xyz"
        case (4, 2), (3, 2): "xy"
        default: nil
        }
    }

    private static func assignmentWidth(
        at index: Int,
        tokens: [SceneAuthoredShaderToken],
        in unit: SceneAuthoredShaderSyntaxUnit
    ) -> Int? {
        if index >= 2, tokens[index - 1].text == "." {
            guard swizzleType(tokens[index].text) == .float,
                  let base = SceneAuthoredShaderGlobalReferenceAnalyzer.valueType(
                      at: index - 2, tokens: tokens, in: unit
                  ),
                  floatVectorWidth(base) != nil else { return nil }
            return 1
        }
        guard let type = SceneAuthoredShaderGlobalReferenceAnalyzer.valueType(
            at: index, tokens: tokens, in: unit
        ) else { return nil }
        return type == .float ? 1 : floatVectorWidth(type)
    }

    private static func floatVectorWidth(_ type: SceneAuthoredShaderValueType) -> Int? {
        switch type {
        case .float2: 2
        case .float3: 3
        case .float4: 4
        default: nil
        }
    }

    private static func statementEnd(
        after index: Int,
        in tokens: [SceneAuthoredShaderToken]
    ) -> Int? {
        var depth = 0
        for cursor in (index + 1)..<tokens.count {
            if ["(", "["].contains(tokens[cursor].text) { depth += 1 }
            if [")", "]"].contains(tokens[cursor].text) { depth -= 1 }
            if depth == 0, tokens[cursor].text == ";" { return cursor }
            if depth < 0 || (depth == 0 && tokens[cursor].text == ",") { return nil }
        }
        return nil
    }

    private static func parameterTypes(
        for function: SceneAuthoredShaderSyntaxUnit.Function,
        unit: SceneAuthoredShaderSyntaxUnit
    ) -> [SceneAuthoredShaderValueType]? {
        let tokens = unit.tokens
        guard !function.parameterRange.isEmpty else { return [] }
        var result: [SceneAuthoredShaderValueType] = []
        var start = function.parameterRange.lowerBound
        var depth = 0
        for index in function.parameterRange.lowerBound...function.parameterRange.upperBound {
            let isEnd = index == function.parameterRange.upperBound
            if !isEnd {
                if ["(", "["].contains(tokens[index].text) { depth += 1 }
                if [")", "]"].contains(tokens[index].text) { depth -= 1 }
            }
            guard isEnd || (depth == 0 && tokens[index].text == ",") else { continue }
            let types = Set(tokens[start..<index].compactMap {
                SceneAuthoredShaderValueType(authoredName: $0.text)
            })
            guard types.count == 1, let type = types.first else { return nil }
            result.append(type)
            start = index + 1
        }
        return result
    }

    private static func enclosingCallOpening(
        for index: Int,
        in tokens: [SceneAuthoredShaderToken]
    ) -> Int? {
        var depth = 0
        for cursor in stride(from: index - 1, through: 0, by: -1) {
            if tokens[cursor].text == ")" { depth += 1 }
            if tokens[cursor].text == "(" {
                if depth == 0 { return cursor }
                depth -= 1
            }
            if depth == 0, [";", "{", "}"].contains(tokens[cursor].text) {
                return nil
            }
        }
        return nil
    }

    private static func standaloneArgumentIndex(
        containing index: Int,
        opening: Int,
        closing: Int,
        tokens: [SceneAuthoredShaderToken]
    ) -> Int? {
        var ranges: [Range<Int>] = []
        var start = opening + 1
        var depth = 0
        for cursor in (opening + 1)...closing {
            let isEnd = cursor == closing
            if !isEnd {
                if ["(", "["].contains(tokens[cursor].text) { depth += 1 }
                if [")", "]"].contains(tokens[cursor].text) { depth -= 1 }
            }
            guard isEnd || (depth == 0 && tokens[cursor].text == ",") else { continue }
            ranges.append(start..<cursor)
            start = cursor + 1
        }
        return ranges.firstIndex(of: index..<(index + 1))
    }
}
