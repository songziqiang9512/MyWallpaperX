import Foundation

nonisolated enum WorkshopPropertyColor {
    static func components(from raw: String) -> (red: Double, green: Double, blue: Double)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }

        if let hex = parseHex(trimmed) {
            return hex
        }

        let lowercase = trimmed.lowercased()
        if lowercase.hasPrefix("rgb(") || lowercase.hasPrefix("rgba(") {
            guard let open = trimmed.firstIndex(of: "("),
                  let close = trimmed.lastIndex(of: ")"),
                  open < close else { return nil }
            let payload = trimmed[trimmed.index(after: open)..<close]
            return firstTriplet(in: payload, usesCSSCommas: true)
        }
        return firstTriplet(in: trimmed[...], usesCSSCommas: false)
    }

    private static func firstTriplet(
        in text: Substring, usesCSSCommas: Bool
    ) -> (red: Double, green: Double, blue: Double)? {
        // Retain the original compactMap contract: skip nonnumeric fields
        // and use the first three numbers, not necessarily the first tokens.
        var red: Double?
        var green: Double?
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let boundary: Range<String.Index>?
            if usesCSSCommas {
                boundary = text[cursor...].firstIndex(of: ",").map { $0..<text.index(after: $0) }
            } else {
                boundary = text.rangeOfCharacter(from: plainSeparators, range: cursor..<text.endIndex)
            }
            let field = text[cursor..<(boundary?.lowerBound ?? text.endIndex)]
            let number = usesCSSCommas ? Double(field.trimmingCharacters(in: .whitespacesAndNewlines)) : Double(field)
            if let number {
                if let red, let green {
                    let scale = red > 1 || green > 1 || number > 1 ? 255.0 : 1.0
                    return (min(max(red / scale, 0), 1), min(max(green / scale, 0), 1), min(max(number / scale, 0), 1))
                }
                if red == nil { red = number } else { green = number }
            }
            guard let boundary else { return nil }
            cursor = boundary.upperBound
        }
        return nil
    }

    private static let plainSeparators = CharacterSet(charactersIn: ", ")

    private static func parseHex(_ raw: String) -> (red: Double, green: Double, blue: Double)? {
        guard raw.hasPrefix("#") else { return nil }
        let hex = String(raw.dropFirst())
        let expanded: String
        switch hex.count {
        case 3:
            expanded = hex.map { "\($0)\($0)" }.joined()
        case 6:
            expanded = hex
        case 8:
            expanded = String(hex.prefix(6))
        default:
            return nil
        }
        guard let value = Int(expanded, radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        return (red, green, blue)
    }
}
