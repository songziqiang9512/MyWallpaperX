//
//  WebWallpaperHostSupport.swift
//  MyWallpaperX
//

import Foundation

nonisolated enum WebWallpaperHostSupport {
    static let localScheme = "mwx-local"

    static func makeLocalSchemeEntryURL(entryURL: URL, rootURL: URL) -> URL {
        let normalizedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let normalizedEntry = entryURL.resolvingSymlinksInPath().standardizedFileURL
        let relativePath: String
        if normalizedEntry.path == normalizedRoot.path {
            relativePath = ""
        } else if normalizedEntry.path.hasPrefix(normalizedRoot.path + "/") {
            relativePath = String(normalizedEntry.path.dropFirst(normalizedRoot.path.count + 1))
        } else {
            relativePath = normalizedEntry.lastPathComponent
        }
        var components = URLComponents()
        components.scheme = localScheme
        components.host = "wallpaper"
        components.percentEncodedPath = "/" + relativePath.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")
        return components.url ?? normalizedEntry
    }

    static func javaScriptQuotedString(_ raw: String) -> String {
        "\"\(javaScriptEscaped(raw))\""
    }

    private static func javaScriptEscaped(_ raw: String) -> String {
        // Leave canonical matching to Foundation for Unicode and line breaks.
        // Compact JSON and ordinary ASCII paths only need quote/backslash escaping.
        var source = raw
        let fast = source.withUTF8 { bytes -> String? in
            var extra = 0
            for byte in bytes {
                guard byte < 0x80, byte != 0x0D, byte != 0x0A else { return nil }
                if byte == 0x22 || byte == 0x5C { extra += 1 }
            }
            guard extra > 0 else { return raw }
            return String(unsafeUninitializedCapacity: bytes.count + extra) { output in
                var end = 0
                for byte in bytes {
                    if byte == 0x22 || byte == 0x5C {
                        output[end] = 0x5C
                        end += 1
                    }
                    output[end] = byte
                    end += 1
                }
                return end
            }
        }
        if let fast { return fast }
        // Check the original bytes only: no replacement introduces a later search character.
        // E2 covers both Unicode line separators. Keep Foundation's ordered replacements.
        return source.withUTF8 { bytes in
            var escaped = raw
            if bytes.contains(0x5C) { escaped = escaped.replacingOccurrences(of: "\\", with: "\\\\") }
            if bytes.contains(0x22) { escaped = escaped.replacingOccurrences(of: "\"", with: "\\\"") }
            if bytes.contains(0x0A) { escaped = escaped.replacingOccurrences(of: "\n", with: "\\n") }
            if bytes.contains(0x0D) { escaped = escaped.replacingOccurrences(of: "\r", with: "\\r") }
            if bytes.contains(0xE2) {
                escaped = escaped
                    .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
                    .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
            }
            return escaped
        }
    }

    static func javaScriptArrayLiteral(from strings: [String]) -> String {
        guard let first = strings.first else { return "[]" }
        var result = "[\""
        result += javaScriptEscaped(first)
        for value in strings.dropFirst() {
            result += "\",\""
            result += javaScriptEscaped(value)
        }
        result += "\"]"
        return result
    }
}
