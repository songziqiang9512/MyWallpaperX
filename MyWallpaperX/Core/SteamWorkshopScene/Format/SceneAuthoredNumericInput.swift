import CoreFoundation
import Foundation

/// Parses authored numeric strings in one walk, retaining the original
/// Character separators and each consumer's own numeric conversion policy.
nonisolated enum SceneAuthoredNumericInput {
    static func parse<Value>(
        _ source: String,
        skippingInvalid: Bool = false,
        limit: Int = .max,
        _ transform: (Substring) -> Value?
    ) -> [Value]? {
        var values: [Value] = []
        let end = source.endIndex
        var cursor = source.startIndex
        var start = cursor
        while true {
            let atEnd = cursor == end
            if atEnd || isSeparator(source[cursor]) {
                if start != cursor {
                    if let value = transform(source[start..<cursor]) {
                        guard values.count < limit else { return nil }
                        values.append(value)
                    } else if !skippingInvalid {
                        return nil
                    }
                }
                if atEnd { return values.isEmpty ? nil : values }
                source.formIndex(after: &cursor)
                start = cursor
            } else {
                source.formIndex(after: &cursor)
            }
        }
    }

    /// Lights take just the immediate authored fallback, not recursive wrappers.
    static func lightValue(_ value: Any?) -> Any? {
        (value as? [String: Any])?["value"] ?? value
    }

    static func lightNumber(_ value: Any?) -> Float? {
        guard let number = lightValue(value) as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let result = number.floatValue
        return result.isFinite ? result : nil
    }

    static func lightVector(_ value: Any?) -> [Float]? {
        guard let source = lightValue(value) as? String,
              let values = parse(source, limit: 3, finiteFloat),
              values.count == 3 else { return nil }
        return values
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character == " " || character == "," || character == "\t"
    }

    private static func finiteFloat(_ token: Substring) -> Float? {
        guard let value = Float(token), value.isFinite else { return nil }
        return value
    }
}
