import Foundation

/// Steam returns workshop summaries/descriptions in BBCode. The inspector is a
/// native text surface, so reduce formatting to readable text while keeping
/// line breaks, bullet items and link destinations.
enum SteamWorkshopDetailText {
    private static let urlTag = try! NSRegularExpression(
        pattern: #"\[url=([^\]]+)\](.*?)\[/url\]"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let plainURLTag = try! NSRegularExpression(
        pattern: #"\[url\](.*?)\[/url\]"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let imageTag = try! NSRegularExpression(
        pattern: #"\[img\].*?\[/img\]"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let blockTag = try! NSRegularExpression(
        pattern: #"\[/?(?:h[1-6]|quote(?:=[^\]]*)?|list|olist|ulist|code|table|tr|td|hr)\]\s*"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let bulletTag = try! NSRegularExpression(
        pattern: #"\[\*\]\s*"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let formatTag = try! NSRegularExpression(
        pattern:
            #"\[/?(?:b|i|u|s|strike|spoiler|noparse|center|left|right|color(?:=[^\]]*)?|size(?:=[^\]]*)?|font(?:=[^\]]*)?)\]\s*"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let breakTag = try! NSRegularExpression(
        pattern: #"(?i)<br\s*/?>|</(?:p|div|h[1-6])\s*>"#,
        options: [.dotMatchesLineSeparators])
    private static let htmlTag = try! NSRegularExpression(
        pattern:
            #"</?(?:p|div|span|a|img|ul|ol|li|strong|em|blockquote|table|thead|tbody|tr|td|th|h[1-6])(?:\s[^>]*)?/?>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let repeatedNewlines = try! NSRegularExpression(pattern: #"\n{3,}"#)

    static func plainText(_ raw: String) -> String {
        var text = raw
        text = replace(urlTag, in: text) { groups in
            let url = groups[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let label = groups[2].trimmingCharacters(in: .whitespacesAndNewlines)
            if label.isEmpty || label == url { return url }
            return "\(label) (\(url))"
        }
        text = replace(plainURLTag, in: text) { groups in
            groups[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        text = replace(imageTag, in: text) { _ in "" }
        text = replace(blockTag, in: text) { _ in "\n" }
        text = replace(bulletTag, in: text) { _ in "• " }
        text = replace(formatTag, in: text) { _ in "" }
        text = replace(breakTag, in: text) { _ in "\n" }
        text = replace(htmlTag, in: text) { _ in "" }
        let entities = ["&nbsp;": " ", "&quot;": "\"", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&amp;": "&"]
        for key in entities.keys.sorted() where key != "&amp;" {
            text = text.replacingOccurrences(of: key, with: entities[key]!)
        }
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        text = replace(repeatedNewlines, in: text) { _ in "\n\n" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replace(
        _ regex: NSRegularExpression, in text: String,
        transform: ([String]) -> String
    ) -> String {
        let source = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return text }
        var result = text
        for match in matches.reversed() {
            let groups = (0..<match.numberOfRanges).map { index -> String in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : source.substring(with: range)
            }
            guard let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: transform(groups))
        }
        return result
    }
}
