import Foundation

extension SteamWorkshopService {
    nonisolated enum WebDisplayConditionToken: Equatable {
        case identifier(String)
        case number(Double)
        case string(String)
        case boolean(Bool)
        case leftParen
        case rightParen
        case and
        case or
        case not
        case equal
        case notEqual
        case strictEqual
        case strictNotEqual
        case greaterThan
        case greaterThanOrEqual
        case lessThan
        case lessThanOrEqual
    }

    nonisolated enum WebDisplayConditionValue {
        case bool(Bool)
        case number(Double)
        case string(String)
        case undefined

        var boolValue: Bool {
            switch self {
            case let .bool(value):
                return value
            case let .number(value):
                return value != 0
            case let .string(value):
                return value.isEmpty == false
            case .undefined:
                return false
            }
        }

        var numberValue: Double? {
            switch self {
            case let .number(value):
                return value
            case let .bool(value):
                return value ? 1 : 0
            case let .string(value):
                return Double(value.trimmingCharacters(in: .whitespacesAndNewlines))
            case .undefined:
                return nil
            }
        }

        var stringValue: String {
            switch self {
            case let .bool(value):
                return value ? "true" : "false"
            case let .number(value):
                return SteamWorkshopWebPropertyValue.number(value).displayConditionTextValue
            case let .string(value):
                return value
            case .undefined:
                return ""
            }
        }
    }

    nonisolated struct WebDisplayConditionParser {
        private let tokens: [WebDisplayConditionToken]
        private let values: [String: SteamWorkshopWebPropertyValue]
        private let comboTextValues: [String: String]
        private let evaluatesComparisons: Bool
        private var index = 0

        init(
            tokens: [WebDisplayConditionToken],
            values: [String: SteamWorkshopWebPropertyValue],
            comboTextValues: [String: String],
            evaluatesComparisons: Bool = true
        ) {
            self.tokens = tokens
            self.values = values
            self.comboTextValues = comboTextValues
            self.evaluatesComparisons = evaluatesComparisons
        }

        var isAtEnd: Bool {
            index >= tokens.count
        }

        mutating func parse() -> WebDisplayConditionValue? {
            parseOrExpression()
        }

        private mutating func parseOrExpression() -> WebDisplayConditionValue? {
            guard var lhs = parseAndExpression() else { return nil }
            while match(.or) {
                guard let rhs = parseAndExpression() else { return nil }
                lhs = .bool(lhs.boolValue || rhs.boolValue)
            }
            return lhs
        }

        private mutating func parseAndExpression() -> WebDisplayConditionValue? {
            guard var lhs = parseComparisonExpression() else { return nil }
            while match(.and) {
                guard let rhs = parseComparisonExpression() else { return nil }
                lhs = .bool(lhs.boolValue && rhs.boolValue)
            }
            return lhs
        }

        private mutating func parseComparisonExpression() -> WebDisplayConditionValue? {
            guard var lhs = parseUnaryExpression() else { return nil }

            while let comparator = matchComparisonOperator() {
                guard let rhs = parseUnaryExpression() else { return nil }
                lhs = evaluatesComparisons
                    ? .bool(compare(lhs, rhs, using: comparator)) : .undefined
            }

            return lhs
        }

        private mutating func parseUnaryExpression() -> WebDisplayConditionValue? {
            if match(.not) {
                guard let value = parseUnaryExpression() else { return nil }
                return .bool(value.boolValue == false)
            }
            return parsePrimaryExpression()
        }

        private mutating func parsePrimaryExpression() -> WebDisplayConditionValue? {
            guard isAtEnd == false else { return nil }
            let token = tokens[index]
            index += 1

            switch token {
            case let .identifier(identifier):
                return resolveIdentifier(identifier)
            case let .number(number):
                return .number(number)
            case let .string(string):
                return .string(string)
            case let .boolean(boolean):
                return .bool(boolean)
            case .leftParen:
                guard let nested = parseOrExpression(), match(.rightParen) else { return nil }
                return nested
            case .rightParen, .and, .or, .not, .equal, .notEqual, .strictEqual, .strictNotEqual, .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual:
                return nil
            }
        }

        private mutating func match(_ token: WebDisplayConditionToken) -> Bool {
            guard index < tokens.count, tokens[index] == token else { return false }
            index += 1
            return true
        }

        private mutating func matchComparisonOperator() -> WebDisplayConditionToken? {
            guard index < tokens.count else { return nil }
            let token = tokens[index]
            switch token {
            case .equal, .notEqual, .strictEqual, .strictNotEqual, .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual:
                index += 1
                return token
            default:
                return nil
            }
        }

        private func resolveIdentifier(_ identifier: String) -> WebDisplayConditionValue {
            let trimmed = Self.trimmedIdentifier(identifier)
            if trimmed == "true" { return .bool(true) }
            if trimmed == "false" { return .bool(false) }

            let reference = Self.reference(fromTrimmedIdentifier: trimmed)
            guard let value = values[reference.key] else {
                return .undefined
            }

            if reference.isText {
                return .string(comboTextValues[reference.key] ?? value.displayConditionTextValue)
            }

            switch value {
            case let .bool(boolean):
                return .bool(boolean)
            case let .number(number):
                return .number(number)
            case let .string(string):
                return .string(string)
            }
        }

        static func propertyReference(_ identifier: String) -> (key: String, isText: Bool) {
            reference(fromTrimmedIdentifier: trimmedIdentifier(identifier))
        }

        private static func trimmedIdentifier(_ identifier: String) -> String {
            // The common ASCII token has no surrounding whitespace. A
            // Unicode letter plus a space can be one Character; its ICU
            // trimming must still use the original path.
            let plain = identifier.utf8.withContiguousStorageIfAvailable { bytes in
                bytes.allSatisfy { $0 > 32 && $0 < 127 }
            } == true
            return plain ? identifier : identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private static func reference(fromTrimmedIdentifier trimmed: String) -> (key: String, isText: Bool) {
            if trimmed.hasSuffix(".value") {
                return (String(trimmed.dropLast(".value".count)), false)
            } else if trimmed.hasSuffix(".text") {
                return (String(trimmed.dropLast(".text".count)), true)
            }
            return (trimmed, false)
        }

        // The three-character operators compare authored values without
        // numeric coercion or Unicode normalization. Loose checks stay as before.
        private func strictlyEqual(_ lhs: WebDisplayConditionValue, _ rhs: WebDisplayConditionValue) -> Bool {
            switch (lhs, rhs) {
            case let (.bool(a), .bool(b)): return a == b
            case let (.number(a), .number(b)): return a == b
            case let (.string(a), .string(b)): return a.utf8.elementsEqual(b.utf8)
            case (.undefined, .undefined): return true
            default: return false
            }
        }

        private func compare(_ lhs: WebDisplayConditionValue, _ rhs: WebDisplayConditionValue, using comparator: WebDisplayConditionToken) -> Bool {
            switch comparator {
            case .equal:
                if let left = lhs.numberValue, let right = rhs.numberValue {
                    return left == right
                }
                return lhs.stringValue == rhs.stringValue
            case .notEqual:
                if let left = lhs.numberValue, let right = rhs.numberValue {
                    return left != right
                }
                return lhs.stringValue != rhs.stringValue
            case .strictEqual, .strictNotEqual:
                let same = strictlyEqual(lhs, rhs)
                return comparator == .strictEqual ? same : !same
            case .greaterThan:
                guard let left = lhs.numberValue, let right = rhs.numberValue else { return false }
                return left > right
            case .greaterThanOrEqual:
                guard let left = lhs.numberValue, let right = rhs.numberValue else { return false }
                return left >= right
            case .lessThan:
                guard let left = lhs.numberValue, let right = rhs.numberValue else { return false }
                return left < right
            case .lessThanOrEqual:
                guard let left = lhs.numberValue, let right = rhs.numberValue else { return false }
                return left <= right
            default:
                return false
            }
        }
    }

    nonisolated static func tokenizeWebDisplayCondition(_ input: String) -> [WebDisplayConditionToken]? {
        var tokens: [WebDisplayConditionToken] = []
        var index = input.startIndex

        func advance(_ offset: Int = 1) {
            index = input.index(index, offsetBy: offset)
        }

        while index < input.endIndex {
            let character = input[index]

            if character.isWhitespace {
                advance()
                continue
            }

            switch character {
            case "&", "|":
                advance()
                guard index < input.endIndex, input[index] == character else { return nil }
                tokens.append(character == "&" ? .and : .or)
                advance()
            case "=", "!":
                advance()
                if index < input.endIndex, input[index] == "=" {
                    advance()
                    if index < input.endIndex, input[index] == "=" {
                        tokens.append(character == "=" ? .strictEqual : .strictNotEqual)
                        advance()
                    } else {
                        tokens.append(character == "=" ? .equal : .notEqual)
                    }
                } else if character == "!" {
                    tokens.append(.not)
                } else {
                    return nil
                }
            case ">", "<":
                advance()
                let inclusive = index < input.endIndex && input[index] == "="
                if character == ">" { tokens.append(inclusive ? .greaterThanOrEqual : .greaterThan) }
                else { tokens.append(inclusive ? .lessThanOrEqual : .lessThan) }
                if inclusive { advance() }
            case "(":
                tokens.append(.leftParen)
                advance()
            case ")":
                tokens.append(.rightParen)
                advance()
            case "'", "\"":
                let quote = character
                advance()
                let start = index
                while index < input.endIndex, input[index] != quote {
                    advance()
                }
                guard index <= input.endIndex else { return nil }
                tokens.append(.string(String(input[start..<index])))
                guard index < input.endIndex else { return nil }
                advance()
            default:
                if character.isNumber || character == "-" {
                    let hasMinus = character == "-"
                    if hasMinus {
                        advance()
                        // 跳过负号后可能存在的空白（如 "value > - 0.5"）
                        while index < input.endIndex, input[index].isWhitespace {
                            advance()
                        }
                    }
                    let numberStart = index
                    while index < input.endIndex, input[index].isNumber || input[index] == "." {
                        advance()
                    }
                    guard index > numberStart else { return nil }
                    let signPart = hasMinus ? "-" : ""
                    let digitsPart = String(input[numberStart..<index])
                    guard let value = Double(signPart + digitsPart) else { return nil }
                    tokens.append(.number(value))
                    continue
                }

                if character.isLetter || character == "_" {
                    let start = index
                    advance()
                    while index < input.endIndex {
                        let current = input[index]
                        if current.isLetter || current.isNumber || current == "_" || current == "." {
                            advance()
                        } else {
                            break
                        }
                    }
                    let identifier = String(input[start..<index])
                    if identifier == "true" {
                        tokens.append(.boolean(true))
                    } else if identifier == "false" {
                        tokens.append(.boolean(false))
                    } else {
                        tokens.append(.identifier(identifier))
                    }
                    continue
                }

                return nil
            }
        }

        return tokens
    }

    nonisolated static func containsOnlySupportedConditionOperators(_ condition: String) -> Bool {
        let bytes = condition.utf8
        guard bytes.contains(61) else { return true }
        if bytes.withContiguousStorageIfAvailable({ asciiEqualityRunsAreSupported($0) }) == true { return true }

        // Keep whole-string replacement order, including quoted text, when
        // the byte scan cannot prove every equality will disappear.
        var sanitized = condition
        for op in ["!==", "===", "!=", "==", ">=", "<=", "&&", "||"] {
            sanitized = sanitized.replacingOccurrences(of: op, with: "")
            if !sanitized.utf8.contains(61) { return true }
        }
        return !sanitized.contains("=")
    }

    // Non-operator ASCII separates runs and is never deleted. An equality
    // run that is exactly one recognized operator must therefore disappear
    // without interacting with a replacement elsewhere in the string.
    private nonisolated static func asciiEqualityRunsAreSupported(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var runStart = 0
        var containsEquality = false
        for i in bytes.indices {
            switch bytes[i] {
            case 61:
                containsEquality = true
            case 33, 38, 60, 62, 124:
                break
            default:
                guard bytes[i] < 128 else { return false }
                if containsEquality && !isStandaloneEqualityRun(bytes[runStart..<i]) { return false }
                containsEquality = false
                runStart = i + 1
            }
        }
        return !containsEquality || isStandaloneEqualityRun(bytes[runStart...])
    }

    private nonisolated static func isStandaloneEqualityRun(_ run: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
        let i = run.startIndex
        switch run.count {
        case 2: return run[i + 1] == 61 && (run[i] == 61 || run[i] == 33 || run[i] == 60 || run[i] == 62)
        case 3: return run[i + 1] == 61 && run[i + 2] == 61 && (run[i] == 61 || run[i] == 33)
        default: return false
        }
    }
}
