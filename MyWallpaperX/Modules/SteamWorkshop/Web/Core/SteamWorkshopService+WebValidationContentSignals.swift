import Foundation

extension SteamWorkshopService {
    nonisolated static let webStaticAnalysisMaximumFileBytes = 128 * 1024

    nonisolated static func webStaticAnalysisContent(data: Data) -> (content: String, isTruncated: Bool)? {
        let maximum = webStaticAnalysisMaximumFileBytes
        if data.count <= maximum { return String(data: data, encoding: .utf8).map { ($0, false) } }
        return (webTruncatedStaticAnalysisContent(prefix: data.prefix(maximum / 2),
            suffix: data.suffix(maximum / 2)), true)
    }

    nonisolated static func webTruncatedStaticAnalysisContent(prefix: Data, suffix: Data) -> String {
        String(decoding: prefix, as: UTF8.self)
            + "\n/* static analysis truncated */\n"
            + String(decoding: suffix, as: UTF8.self)
    }

    /// The fixed source tokens below are non-empty ASCII. A single printable
    /// ASCII proof avoids repeating Foundation's Unicode search on each token.
    /// Mixed Unicode, unusual controls and unavailable storage keep the old search.
    nonisolated struct WebSourceLiterals {
        let text: String
        private var isPlainASCII: Bool?

        init(_ lowered: String) {
            text = lowered
        }

        mutating func contains(_ marker: String) -> Bool {
            if isPlainASCII == nil {
                isPlainASCII = text.utf8.withContiguousStorageIfAvailable { bytes in
                    guard bytes.count >= 512 else { return false }
                    return bytes.allSatisfy { (32..<127).contains($0) || $0 == 9 || $0 == 10 || $0 == 13 }
                } == true
            }
            if isPlainASCII == true, let found = text.utf8.withContiguousStorageIfAvailable({ bytes in
                marker.utf8.withContiguousStorageIfAvailable { needle -> Bool? in
                    guard let base = bytes.baseAddress, let start = needle.baseAddress,
                          !needle.isEmpty, needle.allSatisfy({ (32..<127).contains($0) }) else { return nil }
                    return Self.containsASCII(base, count: bytes.count, needle: start, length: needle.count)
                } ?? nil
            }) ?? nil { return found }
            return text.contains(marker)
        }

        // A Unicode case-folded regex can match more than a byte literal.
        // Reuse only an already-established plain ASCII proof here.
        mutating func provesNoLiteral(_ marker: String) -> Bool {
            isPlainASCII == true && !contains(marker)
        }

        private static func containsASCII(_ base: UnsafePointer<UInt8>, count: Int,
            needle: UnsafePointer<UInt8>, length: Int) -> Bool {
            guard length > 0, length <= count else { return false }
            var cursor = base
            let end = base + (count - length + 1)
            while cursor < end, let match = memchr(cursor, Int32(needle.pointee), end - cursor) {
                if memcmp(match, needle, length) == 0 { return true }
                cursor = UnsafePointer(match.assumingMemoryBound(to: UInt8.self)) + 1
            }
            return false
        }
    }

    nonisolated static func webContentUsesWebMResource(lowered: inout WebSourceLiterals) -> Bool {
        return lowered.contains(".webm")
            || lowered.contains("video/webm")
    }

    nonisolated static func webContentUsesHoverOnlyInteraction(lowered: inout WebSourceLiterals) -> Bool {
        guard lowered.contains(":hover") else { return false }
        let pointerMarkers = [
            "mousemove", "mousedown", "mouseup",
            "pointermove", "pointerdown", "pointerup",
            "mouseenter", "mouseleave", "mouseover", "mouseout"
        ]
        return !pointerMarkers.contains { lowered.contains($0) }
    }

    private nonisolated static let schemeColorPropertyPatterns = [
        #"\.\s*schemecolor\b"#,
        #"\[\s*['"]schemecolor['"]\s*\]"#
    ].map { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private nonisolated static let uncertainPropertyPatterns = [
        #"\bproperties\s*\[\s*(?!['"])"#,
        #"\bfor\s*\([^)]*\bin\s*properties\b"#,
        #"\bfor\s*\([^)]*\bof\s*(?:object\.(?:keys|values|entries)\s*\(\s*)?properties\b"#
    ].map { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private nonisolated static func anyWebPropertyMatch(in text: String, patterns: [NSRegularExpression?]) -> Bool {
        let range = NSRange(location: 0, length: text.utf16.count)
        return patterns.contains { pattern in
            // A compile failure retains the original conservative result.
            guard let pattern else { return true }
            return pattern.firstMatch(in: text, range: range) != nil
        }
    }

    nonisolated static func webContentReferencesSchemeColorUserProperty(lowered: inout WebSourceLiterals) -> Bool {
        if lowered.provesNoLiteral("schemecolor"), !schemeColorPropertyPatterns.contains(where: { $0 == nil }) {
            return false
        }
        return anyWebPropertyMatch(in: lowered.text, patterns: schemeColorPropertyPatterns)
    }

    nonisolated static func webContentHasUncertainUserPropertyUsage(lowered: inout WebSourceLiterals) -> Bool {
        guard lowered.contains("applyuserproperties") else { return false }
        if lowered.contains("object.keys(properties)")
            || lowered.contains("object.values(properties)")
            || lowered.contains("object.entries(properties)") {
            return true
        }
        return anyWebPropertyMatch(in: lowered.text, patterns: uncertainPropertyPatterns)
    }

    nonisolated static func webDisplayConditionRequiresFallback(_ condition: String?) -> Bool {
        guard let condition,
              condition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return false
        }
        let trimmed = condition.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("?")
            || Self.webDisplayConditionUsesOnlySupportedOperators(trimmed) == false
            || Self.canTokenizeWebDisplayCondition(trimmed) == false
    }

    nonisolated static func webContentUsesPluginBridge(lowered: inout WebSourceLiterals) -> Bool {
        return lowered.contains("wallpaperpluginlistener")
            || lowered.contains("onpluginloaded")
            || lowered.contains("wpplugins")
    }

    nonisolated static func webContentUsesPersistentBrowserStorage(lowered: inout WebSourceLiterals) -> Bool {
        return lowered.contains("localstorage")
            || lowered.contains("indexeddb")
            || lowered.contains("sessionstorage")
    }

    nonisolated static func webContentUsesServiceWorkerRegistration(lowered: inout WebSourceLiterals) -> Bool {
        return lowered.contains("serviceworker.register")
            || lowered.contains("navigator.serviceworker")
    }

    nonisolated static func webContentUsesESModuleDependency(lowered: inout WebSourceLiterals) -> Bool {
        return lowered.contains("type=\"module\"")
            || lowered.contains("type='module'")
            || lowered.contains(".mjs")
    }

    nonisolated static func webContentUsesDynamicImport(lowered: inout WebSourceLiterals) -> Bool {
        return lowered.contains("import(")
    }

    nonisolated static func webContentUsesWASMResource(lowered: inout WebSourceLiterals) -> Bool {
        return lowered.contains(".wasm")
            || lowered.contains("application/wasm")
            || lowered.contains("webassembly.")
    }

    nonisolated static func webContentUsesWASMStreaming(lowered: inout WebSourceLiterals) -> Bool {
        return lowered.contains("webassembly.instantiatestreaming")
            || lowered.contains("webassembly.compilestreaming")
    }

    nonisolated static func webContentUsesCustomSchemeSensitiveWebGL(lowered: inout WebSourceLiterals) -> Bool {
        let usesWebGLContext = lowered.contains("getcontext(\"webgl")
            || lowered.contains("getcontext('webgl")
            || lowered.contains("webgl2renderingcontext")
        let uploadsExternalTexture = lowered.contains("teximage2d")
            || lowered.contains("createimagebitmap")
            || lowered.contains("texture.from(")
        return (usesWebGLContext && uploadsExternalTexture)
            || lowered.contains("pixi.")
            || lowered.contains("pixi.min.js")
            || lowered.contains("pixi-live2d")
            || lowered.contains("live2d")
            || lowered.contains("texture.from(")
            || lowered.contains("canvas.todataurl")
            || lowered.contains("readpixels(")
    }

    nonisolated static func webContentUsesIframeCrossFrameAccess(lowered: inout WebSourceLiterals) -> Bool {
        let hasIframe = lowered.contains("<iframe")
            || lowered.contains("createelement('iframe")
            || lowered.contains("createelement(\"iframe")
            || lowered.contains("createelement(`iframe")
        guard hasIframe else { return false }

        return lowered.contains("contentdocument")
            || lowered.contains("contentwindow.document")
            || lowered.contains("window.frames[")
            || lowered.contains("frames[")
    }
}
