import Foundation

/// Stable identity and optional launch-time export for generic shader compiler
/// requests. The cache and compiler share this exact source-keyed contract.
nonisolated enum SceneResolvedMaterialGenericShaderRequest {
    nonisolated private struct Envelope: Encodable {
        nonisolated struct Stage: Encodable {
            let stage: String
            let entryPoint: String
            let source: String
        }

        let schemaVersion = 8
        let compilerIdentity = SceneShaderCacheIdentity.semantics
        let toolchainIdentity = SceneShaderCacheIdentity.toolchain
        let requestID: String
        let sourceDialect = "wallpaper-engine-glsl-like-v0"
        let outputSemantics: SceneGenericShaderOutputSemantics
        let expectedColorTransfer: SceneGenericShaderExpectedColorTransfer?
        let premultipliedColorInputSlots: [Int]
        let defaultBoundaryColorSlots: [Int]
        let colorBoundary: SceneShaderColorBoundary?
        let boundTextureSlots: [Int]
        let defines: [String: Int] = [:]
        let stages: [Stage]
        let usesSourceRasterProjection: Bool?
        let usesPuppetAtlas: Bool?
    }

    private static let exportEnvironment =
        "MWX_SCENE_GENERIC_SHADER_REQUESTS"

    static func key(
        vertexSource: String,
        fragmentSource: String,
        outputSemantics: SceneGenericShaderOutputSemantics,
        expectedColorTransfer: SceneGenericShaderExpectedColorTransfer?,
        premultipliedColorInputSlots: Set<Int>,
        defaultBoundaryColorSlots: Set<Int> = [],
        colorBoundary: SceneShaderColorBoundary? = nil,
        boundTextureSlots: Set<Int> = [],
        usesSourceRasterProjection: Bool = false, usesPuppetAtlas: Bool = false
    ) -> String {
        var data = Data()
        var values = [
            // v34 retires artifacts/failures with the old numeric output-use proof.
            "mwx-generic-shader-request-v34",
            SceneShaderCacheIdentity.semantics,
            SceneShaderCacheIdentity.toolchain,
            "wallpaper-engine-glsl-like-v0",
            outputSemantics.rawValue,
            vertexSource,
            fragmentSource,
            expectedColorTransfer?.cacheKey ?? "-",
            premultipliedColorInputSlots.sorted().map(String.init)
                .joined(separator: ","),
            defaultBoundaryColorSlots.sorted().map(String.init)
                .joined(separator: ","),
            colorBoundary?.cacheKey ?? "-",
            boundTextureSlots.sorted().map(String.init).joined(separator: ","),
            "{}",
        ]
        if usesPuppetAtlas { values.append("puppet-atlas") }
        if usesSourceRasterProjection { values.append("source-raster-projection") }
        // Build-generated compilerIdentity retires changed producer semantics.
        // Keep request framing identical to the Python worker; private
        // source-dependent salts make exported requests fail worker validation.
        for value in values {
            let encoded = Data(value.utf8)
            var length = UInt64(encoded.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(encoded)
        }
        return SceneGenericShaderProgramArtifact.sha256(data)
    }

    static func export(
        key: String,
        vertexSource: String,
        fragmentSource: String,
        outputSemantics: SceneGenericShaderOutputSemantics,
        expectedColorTransfer: SceneGenericShaderExpectedColorTransfer?,
        premultipliedColorInputSlots: Set<Int>,
        defaultBoundaryColorSlots: Set<Int> = [],
        colorBoundary: SceneShaderColorBoundary? = nil,
        boundTextureSlots: Set<Int> = [],
        usesSourceRasterProjection: Bool = false, usesPuppetAtlas: Bool = false
    ) {
#if DEBUG
        let environment = ProcessInfo.processInfo.environment
        guard let rawRoot = environment[exportEnvironment],
              let root = validatedDirectory(rawRoot) else { return }
        let request = Envelope(
            requestID: key,
            outputSemantics: outputSemantics,
            expectedColorTransfer: expectedColorTransfer,
            premultipliedColorInputSlots: premultipliedColorInputSlots.sorted(),
            defaultBoundaryColorSlots: defaultBoundaryColorSlots.sorted(),
            colorBoundary: colorBoundary,
            boundTextureSlots: boundTextureSlots.sorted(),
            stages: [
                .init(stage: "vertex", entryPoint: "main", source: vertexSource),
                .init(stage: "fragment", entryPoint: "main", source: fragmentSource),
            ],
            usesSourceRasterProjection: usesSourceRasterProjection ? true : nil, usesPuppetAtlas: usesPuppetAtlas ? true : nil
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(request) else { return }
        let url = root.appendingPathComponent("\(key).json", isDirectory: false)
        if let existing = try? Data(contentsOf: url) {
            if existing != data {
                NSLog("MWX generic shader request collision request=%@", key)
            }
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            NSLog("MWX generic shader request exported request=%@", key)
        } catch {
            NSLog("MWX generic shader request export failed request=%@", key)
        }
    #endif
    }

    private static func validatedDirectory(_ rawPath: String) -> URL? {
        guard !rawPath.isEmpty else { return nil }
        let url = URL(fileURLWithPath: rawPath, isDirectory: true).standardizedFileURL
        let values = try? url.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard values?.isDirectory == true, values?.isSymbolicLink != true else {
            return nil
        }
        return url
    }
}
