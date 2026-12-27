import Foundation

extension SteamWorkshopService {
    /// Immutable authored syntax. Current values remain owned by the existing
    /// input snapshot and are evaluated by the same parser on every update.
    struct WebDisplayConditionProgram {
        private let tokens: [WebDisplayConditionToken]?
        let referencedPropertyKeys: Set<String>

        nonisolated init(_ condition: String) {
            guard let tokens = SteamWorkshopService.webDisplayConditionTokens(condition) else {
                self.tokens = nil
                referencedPropertyKeys = []
                return
            }
            // Validate the same grammar without evaluating literal comparisons
            // against fabricated current values (or performing numeric casts).
            var syntax = WebDisplayConditionParser(
                tokens: tokens, values: [:], comboTextValues: [:],
                evaluatesComparisons: false
            )
            guard syntax.parse() != nil, syntax.isAtEnd else {
                self.tokens = nil
                referencedPropertyKeys = []
                return
            }
            self.tokens = tokens
            referencedPropertyKeys = Set(tokens.compactMap { token in
                guard case let .identifier(identifier) = token else { return nil }
                return WebDisplayConditionParser.propertyReference(identifier).key
            })
        }

        nonisolated func evaluate(inputs: WebDisplayConditionInputs) -> Bool {
            guard let tokens else { return true }
            return SteamWorkshopService.evaluateWebDisplayCondition(tokens: tokens, inputs: inputs)
        }
    }

    struct WebDisplayConditionInputs {
        let values: [String: SteamWorkshopWebPropertyValue]
        let comboTextValues: [String: String]

        nonisolated init(values: [String: SteamWorkshopWebPropertyValue], comboTextValues: [String: String]) {
            self.values = values
            self.comboTextValues = comboTextValues
        }

        nonisolated init(
            values: [String: SteamWorkshopWebPropertyValue],
            definitions: [SteamWorkshopWebPropertyDefinition]
        ) {
            self.values = values
            comboTextValues = definitions.reduce(into: [:]) { result, definition in
                guard definition.kind == .combo else { return }
                let value = values[definition.key] ?? definition.defaultValue
                if let option = definition.options.first(where: { $0.value == value }) {
                    result[definition.key] = option.label
                }
            }
        }
    }

    nonisolated static func evaluateWebDisplayCondition(
        _ condition: String,
        values: [String: SteamWorkshopWebPropertyValue],
        definitions: [SteamWorkshopWebPropertyDefinition]
    ) -> Bool {
        guard let tokens = webDisplayConditionTokens(condition) else { return true }
        return evaluateWebDisplayCondition(
            tokens: tokens,
            inputs: WebDisplayConditionInputs(values: values, definitions: definitions)
        )
    }

    nonisolated static func evaluateWebDisplayCondition(
        _ condition: String,
        inputs: @autoclosure () -> WebDisplayConditionInputs
    ) -> Bool {
        guard let tokens = webDisplayConditionTokens(condition) else { return true }
        return evaluateWebDisplayCondition(tokens: tokens, inputs: inputs())
    }

    nonisolated static func evaluateWebPanelDisplayCondition(
        _ condition: String,
        inputs: @autoclosure () -> WebDisplayConditionInputs
    ) -> Bool {
        guard let tokens = webDisplayConditionTokens(condition) else { return true }
        if tokens.last == .rightParen,
           let predicate = WebDisplayTextPredicate(tokens: tokens) { return predicate.evaluate(inputs()) }
        if tokens.count == 3, case let .identifier(reference) = tokens[0],
           case let .number(threshold) = tokens[2], threshold.isFinite,
           reference.utf8.last == UInt8(ascii: "h"), reference.hasSuffix(".value.length") {
            switch tokens[1] {
            case .equal, .notEqual, .strictEqual, .strictNotEqual,
                 .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual:
                let current = inputs()
                let key = String(reference.dropLast(".value.length".count))
                // An existing literal key keeps the shared parser's old meaning.
                if current.values[reference] == nil, case let .string(text)? = current.values[key] {
                    var comparison = tokens
                    comparison[0] = .number(Double(text.utf16.count))
                    return evaluateWebDisplayCondition(tokens: comparison, inputs: current)
                }
                return evaluateWebDisplayCondition(tokens: tokens, inputs: current)
            default: break
            }
        }
        return evaluateWebDisplayCondition(tokens: tokens, inputs: inputs())
    }

    /// One standalone Web author text predicate. Keep the shared Scene
    /// grammar and normal comparison path unchanged.
    private nonisolated struct WebDisplayTextPredicate {
        private enum Method: String { case startsWith, endsWith, includes }
        let propertyKey: String
        private let method: Method
        private let argument: String
        private let negated: Bool

        init?(tokens: [WebDisplayConditionToken]) {
            let start = tokens.first == .not ? 1 : 0
            guard tokens.count == start + 4, case let .identifier(reference) = tokens[start],
                  tokens[start + 1] == .leftParen, case let .string(argument) = tokens[start + 2],
                  tokens[start + 3] == .rightParen, let dot = reference.lastIndex(of: "."),
                  let method = Method(rawValue: String(reference[reference.index(after: dot)...])),
                  !argument.contains("\\"), !argument.contains(where: { $0.isNewline }) else { return nil }
            let receiver = reference[..<dot]
            guard receiver.hasSuffix(".value"), receiver.utf8.count > ".value".utf8.count else { return nil }
            self.propertyKey = String(receiver.dropLast(".value".count))
            self.method = method
            self.argument = argument
            self.negated = start != 0
        }

        func evaluate(_ values: WebDisplayConditionInputs) -> Bool {
            guard case let .string(text)? = values.values[propertyKey] else { return true }
            let matches: Bool
            switch method {
            case .startsWith: matches = text.utf16.starts(with: argument.utf16)
            case .endsWith: matches = text.utf16.suffix(argument.utf16.count).elementsEqual(argument.utf16)
            case .includes: matches = argument.isEmpty || (text as NSString).range(of: argument, options: .literal).location != NSNotFound
            }
            return matches != negated
        }
    }

    private nonisolated static func webDisplayConditionTokens(
        _ condition: String
    ) -> [WebDisplayConditionToken]? {
        let trimmed = condition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.contains("?") == false,
              containsOnlySupportedConditionOperators(trimmed) else {
            return nil
        }
        return tokenizeWebDisplayCondition(trimmed)
    }

    private nonisolated static func evaluateWebDisplayCondition(
        tokens: [WebDisplayConditionToken],
        inputs: WebDisplayConditionInputs
    ) -> Bool {
        var parser = WebDisplayConditionParser(
            tokens: tokens,
            values: inputs.values,
            comboTextValues: inputs.comboTextValues
        )
        guard let result = parser.parse(),
              parser.isAtEnd else {
            return true
        }
        return result.boolValue
    }

    nonisolated static func webDisplayConditionUsesOnlySupportedOperators(_ condition: String) -> Bool {
        containsOnlySupportedConditionOperators(condition)
    }

    struct WebDisplayConditionRefreshKey {
        private let value: String
        private let valueMember: String
        private let textMember: String

        init?(_ key: String) {
            let value = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !value.isEmpty else { return nil }
            self.value = value
            valueMember = "\(value).value"
            textMember = "\(value).text"
        }

        // For two ASCII strings, absence of the folded key's bytes
        // proves no identifier can equal key, key.value, or key.text.
        // Unicode and potential matches still take the complete lexer.
        private func cannotMentionKey(_ condition: String) -> Bool {
            value.utf8.withContiguousStorageIfAvailable { key in
                guard let first = key.first, key.count <= 64,
                      key.allSatisfy({ $0 < 128 }) else { return false }
                return condition.utf8.withContiguousStorageIfAvailable { text in
                    let lastStart = text.count - key.count
                    // Avoid nested scanning work on repetitive near-matches.
                    var remainingComparisons = text.count
                    for i in text.indices {
                        let byte = text[i]
                        guard byte < 128 else { return false }
                        guard i <= lastStart, Self.asciiLowercased(byte) == first else { continue }
                        var offset = 1
                        while offset < key.count {
                            guard remainingComparisons > 0 else { return false }
                            remainingComparisons -= 1
                            guard Self.asciiLowercased(text[i + offset]) == key[offset] else { break }
                            offset += 1
                        }
                        if offset == key.count { return false }
                    }
                    return true
                } ?? false
            } ?? false
        }

        private static func asciiLowercased(_ byte: UInt8) -> UInt8 {
            (65...90).contains(byte) ? byte + 32 : byte
        }

        func occurs(in condition: String) -> Bool {
            guard !cannotMentionKey(condition) else { return false }
            guard let tokens = SteamWorkshopService.tokenizeWebDisplayCondition(condition) else { return false }
            for token in tokens {
                // Identifier tokens contain no surrounding whitespace. Do not
                // validate the expression here: this is the legacy refresh signal.
                guard case let .identifier(identifier) = token else { continue }
                let normalized = identifier.lowercased()
                if normalized == value || normalized == valueMember || normalized == textMember { return true }
            }
            return false
        }
    }
}
