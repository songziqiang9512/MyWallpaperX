import Foundation
import UniformTypeIdentifiers

extension SteamWorkshopService {
    nonisolated static func normalizedWebDirectoryMode(from propertyObject: [String: Any]) -> String? {
        trimmedNonEmptyString(
            (propertyObject["mode"] as? String)
            ?? (propertyObject["directoryMode"] as? String)
        )?.lowercased()
    }

    nonisolated static func normalizedWebPropertyFileType(
        from propertyObject: [String: Any],
        key: String,
        rawTitle: String?
    ) -> String? {
        if let explicitType = trimmedNonEmptyString(
            (propertyObject["filetype"] as? String)
            ?? (propertyObject["fileType"] as? String)
        )?.lowercased() {
            return explicitType
        }

        let rawValue = trimmedNonEmptyString(propertyObject["value"] as? String) ?? ""
        let pathExtension = URL(fileURLWithPath: rawValue).pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "pnga", "bmp", "gif", "svg", "webp", "heic", "heif", "tif", "tiff"].contains(pathExtension) {
            return "image"
        }
        if ["webm", "ogv", "mp4", "mov", "m4v", "avi", "mkv"].contains(pathExtension) {
            return "video"
        }
        if ["mp3", "wav", "flac", "m4a", "aac", "ogg"].contains(pathExtension) {
            return "audio"
        }
        if ["ttf", "otf", "ttc", "woff", "woff2"].contains(pathExtension) {
            return "font"
        }

        let semanticText = "\(key) \(rawTitle ?? "")".lowercased()
        if semanticText.contains("video") || semanticText.contains("movie") {
            return "video"
        }
        if semanticText.contains("audio") || semanticText.contains("music") || semanticText.contains("sound") {
            return "audio"
        }
        if semanticText.contains("font") {
            return "font"
        }
        if semanticText.contains("image")
            || semanticText.contains("img")
            || semanticText.contains("picture")
            || semanticText.contains("photo")
            || semanticText.contains("wallpaper")
            || semanticText.contains("background")
            || semanticText.contains("foreground")
            || semanticText.contains("texture")
            || semanticText.contains("particle")
            || semanticText.contains("custom_bg") {
            return "image"
        }
        return nil
    }

    static func webFileURL(_ url: URL, matches fileType: String?) -> Bool {
        guard let expectedTypes = webAllowedContentTypes(for: fileType) else {
            return true
        }

        if let contentType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return expectedTypes.contains(where: { contentType.conforms(to: $0) })
        }
        guard let extensionType = UTType(filenameExtension: url.pathExtension) else {
            return false
        }
        return expectedTypes.contains(where: { extensionType.conforms(to: $0) })
    }

    static func webAllowedContentTypes(for fileType: String?) -> [UTType]? {
        guard let normalized = trimmedNonEmptyString(fileType)?.lowercased() else {
            return nil
        }
        switch normalized {
        case "image": return [.image]
        case "video": return [.movie, .video]
        case "audio", "music": return [.audio]
        case "font": return [.font]
        default: return nil
        }
    }

    nonisolated static func webProjectLocalization(from root: [String: Any], languageKeys: [String] = WorkshopPropertyDisplayResolver.languageVersion) -> [String: String] {
        WorkshopPropertyLocalization(projectRoot: root).strings(languageKeys: languageKeys)
    }

    static func resolvedWebWallpaperLanguage() -> String {
        let preferredLanguage = Locale.preferredLanguages.first ?? Locale.current.identifier
        return wallpaperEngineLanguageCode(for: preferredLanguage)
    }

    nonisolated static func wallpaperEngineLanguageCode(for localeIdentifier: String) -> String {
        WorkshopPropertyDisplayResolver.languageCode(for: localeIdentifier)
    }

    nonisolated static func normalizedWebPropertyTitleText(_ raw: String) -> String {
        let segments = normalizedWebDisplaySegments(from: raw)
        guard let first = segments.first else { return "" }
        guard segments.count > 1, !raw.lowercased().contains("<small") else { return first }
        return segments.prefix(2).joined(separator: " / ")
    }

    nonisolated static func normalizedWebDisplayText(_ raw: String) -> String {
        let segments = normalizedWebDisplaySegments(from: raw)
        guard segments.isEmpty == false else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return segments.joined(separator: " / ")
    }

    static func normalizedWebColorRuntimeString(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }

        if let rgb = WorkshopPropertyColor.components(from: trimmed) {
            return String(format: "%.6f %.6f %.6f", rgb.red, rgb.green, rgb.blue)
        }
        return nil
    }

    private nonisolated static func normalizedWebDisplaySegments(from raw: String) -> [String] {
        if !raw.unicodeScalars.contains(where: {
            $0.value == 0x3c || $0.value == 0x26 || CharacterSet.newlines.contains($0)
        }) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? [] : [text]
        }
        let normalizedRaw = raw
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        // The author caption rules differ from rendered panel markup.
        nonisolated enum Markup {
            static let breaks = pattern(#"(?i)<br(?:\s|/|&nbsp;)*?>"#)
            static let tags = pattern("<[^>]+>")

            static func pattern(_ literal: String) -> (String, NSRegularExpression?) {
                (literal, try? NSRegularExpression(pattern: literal))
            }
        }
        func replace(_ text: String, pattern: (String, NSRegularExpression?), with replacement: String) -> String {
            guard let regex = pattern.1 else {
                return text.replacingOccurrences(of: pattern.0, with: replacement, options: .regularExpression)
            }
            return regex.stringByReplacingMatches(in: text,
                range: NSRange(location: 0, length: text.utf16.count), withTemplate: replacement)
        }
        let withoutBreakTags = replace(normalizedRaw, pattern: Markup.breaks, with: "\n")
        let withoutHTMLTags = replace(withoutBreakTags, pattern: Markup.tags, with: " ")

        var lines = withoutHTMLTags
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.isEmpty == false }

        guard lines.isEmpty == false else {
            let fallback = normalizedRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            return fallback.isEmpty ? [] : [fallback]
        }

        lines = collapseRepeatedWebDisplaySegments(lines)

        // Small labels retain their linear scan. Wide author text uses the
        // same Swift equality without searching the already accepted prefix.
        var uniqueOrderedLines: [String] = []
        if lines.count < 48 {
            for line in lines where !uniqueOrderedLines.contains(line) {
                uniqueOrderedLines.append(line)
            }
        } else {
            var seen = Set<String>()
            for line in lines where seen.insert(line).inserted {
                uniqueOrderedLines.append(line)
            }
        }
        return uniqueOrderedLines
    }

    private nonisolated static func collapseRepeatedWebDisplaySegments(_ segments: [String]) -> [String] {
        guard segments.count >= 2 else { return segments }

        let halfCount = segments.count / 2
        if segments.count.isMultiple(of: 2),
           segments[..<halfCount].elementsEqual(segments[halfCount...]) {
            return Array(segments[..<halfCount])
        }

        var collapsed: [String] = []
        for segment in segments where collapsed.last != segment {
            collapsed.append(segment)
        }
        return collapsed
    }
}
