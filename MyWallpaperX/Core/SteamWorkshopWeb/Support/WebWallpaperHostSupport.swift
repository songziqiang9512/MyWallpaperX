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
        let rootPath = normalizedRoot.path
        let entryPath = normalizedEntry.path
        let relativePath: String
        if entryPath == rootPath {
            relativePath = ""
        } else if entryPath.hasPrefix(rootPath + "/") {
            relativePath = String(entryPath.dropFirst(rootPath.count + 1))
        } else {
            relativePath = normalizedEntry.lastPathComponent
        }
        var components = URLComponents()
        components.scheme = localScheme
        components.host = "wallpaper"
        components.percentEncodedPath = "/" + percentEncodedLocalSchemePath(relativePath)
        return components.url ?? normalizedEntry
    }

    static func percentEncodedLocalSchemePath(_ path: String) -> String {
        path.split(separator: "/").map { segment in
            let raw = String(segment)
            let unreserved = raw.utf8.allSatisfy { byte in
                switch byte {
                case 65...90, 97...122, 48...57, 45, 46, 95, 126: true
                default: false
                }
            }
            // Keep Foundation's segment-level treatment of reserved characters and Unicode.
            return unreserved ? raw : raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
        }.joined(separator: "/")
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
