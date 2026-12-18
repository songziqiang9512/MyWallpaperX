import Foundation

extension SteamWorkshopService {
    nonisolated static let webStaticAnalysisMaximumFileBytes = 128 * 1024

    nonisolated static func webStaticAnalysisContent(from fileURL: URL) -> (content: String, isTruncated: Bool)? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }

        guard let fileSize = try? handle.seekToEnd(),
              (try? handle.seek(toOffset: 0)) != nil else {
            return nil
        }

        let maximumBytes = webStaticAnalysisMaximumFileBytes
        if fileSize <= UInt64(maximumBytes) {
            guard let data = try? handle.readToEnd(),
                  let content = String(data: data, encoding: .utf8) else {
                return nil
            }
            return (content, false)
        }

        let segmentBytes = maximumBytes / 2
        guard let prefix = try? handle.read(upToCount: segmentBytes),
              (try? handle.seek(toOffset: fileSize - UInt64(segmentBytes))) != nil,
              let suffix = try? handle.read(upToCount: segmentBytes) else {
            return nil
        }
        return (webTruncatedStaticAnalysisContent(prefix: prefix, suffix: suffix), true)
    }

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

    nonisolated static func webFileContainsServiceWorkerRegistration(_ fileURL: URL) -> Bool {
        WebStaticFileSignalScanner.containsServiceWorkerRegistration(in: fileURL)
    }

    nonisolated static func webContentUsesWebMResource(lowered: String) -> Bool {
        return lowered.contains(".webm")
            || lowered.contains("video/webm")
    }

    nonisolated static func webContentUsesHoverOnlyInteraction(lowered: String) -> Bool {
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

    nonisolated static func webContentReferencesSchemeColorUserProperty(lowered: String) -> Bool {
        anyWebPropertyMatch(in: lowered, patterns: schemeColorPropertyPatterns)
    }

    nonisolated static func webContentHasUncertainUserPropertyUsage(lowered: String) -> Bool {
        guard lowered.contains("applyuserproperties") else { return false }
        if lowered.contains("object.keys(properties)")
            || lowered.contains("object.values(properties)")
            || lowered.contains("object.entries(properties)") {
            return true
        }
        return anyWebPropertyMatch(in: lowered, patterns: uncertainPropertyPatterns)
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

    nonisolated static func webContentUsesPluginBridge(lowered: String) -> Bool {
        return lowered.contains("wallpaperpluginlistener")
            || lowered.contains("onpluginloaded")
            || lowered.contains("wpplugins")
    }

    nonisolated static func webContentUsesPersistentBrowserStorage(lowered: String) -> Bool {
        return lowered.contains("localstorage")
            || lowered.contains("indexeddb")
            || lowered.contains("sessionstorage")
    }

    nonisolated static func webContentUsesServiceWorkerRegistration(lowered: String) -> Bool {
        return lowered.contains("serviceworker.register")
            || lowered.contains("navigator.serviceworker")
    }

    nonisolated static func webContentUsesESModuleDependency(lowered: String) -> Bool {
        return lowered.contains("type=\"module\"")
            || lowered.contains("type='module'")
            || lowered.contains(".mjs")
    }

    nonisolated static func webContentUsesDynamicImport(lowered: String) -> Bool {
        return lowered.contains("import(")
    }

    nonisolated static func webContentUsesWASMResource(lowered: String) -> Bool {
        return lowered.contains(".wasm")
            || lowered.contains("application/wasm")
            || lowered.contains("webassembly.")
    }

    nonisolated static func webContentUsesWASMStreaming(lowered: String) -> Bool {
        return lowered.contains("webassembly.instantiatestreaming")
            || lowered.contains("webassembly.compilestreaming")
    }

    nonisolated static func webContentUsesCustomSchemeSensitiveWebGL(lowered: String) -> Bool {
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

    nonisolated static func webContentUsesIframeCrossFrameAccess(lowered: String) -> Bool {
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
