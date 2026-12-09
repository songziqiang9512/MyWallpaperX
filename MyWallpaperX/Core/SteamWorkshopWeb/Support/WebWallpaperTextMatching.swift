import Foundation

/// Shared source-text prefix comparison used by the Web transformers.
nonisolated enum WebWallpaperTextMatching {
    static func hasPrefix(
        _ prefix: String,
        in source: NSString,
        at offset: Int,
        caseInsensitive: Bool
    ) -> Bool {
        let length = (prefix as NSString).length
        guard offset >= 0, offset + length <= source.length else { return false }
        let options: NSString.CompareOptions = caseInsensitive ? [.caseInsensitive] : []
        return source.compare(
            prefix,
            options: options,
            range: NSRange(location: offset, length: length)
        ) == .orderedSame
    }
}
