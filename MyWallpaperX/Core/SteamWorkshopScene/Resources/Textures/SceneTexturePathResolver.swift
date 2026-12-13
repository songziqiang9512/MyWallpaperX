import Foundation

// Resolves an image layer's primary texture input by walking the render descriptor:
//   layer.imagePath (e.g. "models/foo.json")
//     -> modelMaterialLinks: model -> material
//     -> materialPasses: material -> first texture name (no extension/path prefix)
//     -> probes common Wallpaper Engine path/extension patterns
nonisolated struct SceneTexturePathResolver {
    nonisolated struct CapturedFormat: Sendable {
        let input: SceneResourceView.FileInput
        let identity: SceneResourceView.ContentIdentity
        let rawFormat: UInt32
    }

    let resourceView: SceneResourceView
    private let descriptor: SceneRenderDescriptor
    private var modelLinks = FirstIndex()
    private var materialPasses = FirstIndex()

    private struct FirstIndex {
        private var skipped = 0
        private var positions: [String: Int]?

        mutating func first<Row>(_ path: String, in rows: [Row], by key: (Row) -> String) -> Int? {
            if let positions { return positions[path] }
            // Hashing every path costs more than a scan. Count skipped rows so leading hits stay cheap.
            if rows.isEmpty || skipped < 16 * rows.count {
                let match = rows.firstIndex { key($0) == path }
                skipped += match ?? rows.count
                return match
            }
            var index = [String: Int](minimumCapacity: rows.count)
            // Keep the first row even when its material or texture is missing.
            for i in rows.indices.reversed() { index[key(rows[i])] = i }
            positions = index
            return index[path]
        }
    }

    private static let candidatePathTemplates: [String] = [
        "materials/%@.tex",
        "materials/%@.png",
        "materials/%@.jpg",
        "materials/%@.jpeg",
        "%@.tex",
        "%@.png",
        "%@.jpg",
        "%@.jpeg"
    ]
    private static let explicitTextureExtensions: Set<String> = [
        "tex", "png", "jpg", "jpeg",
    ]

    init(resourceView: SceneResourceView, descriptor: SceneRenderDescriptor) {
        self.resourceView = resourceView
        self.descriptor = descriptor
    }

    init(cacheDirectory: URL, descriptor: SceneRenderDescriptor) {
        self.init(
            resourceView: SceneResourceView(
                projectRootURL: cacheDirectory,
                packageRootURL: nil
            ),
            descriptor: descriptor
        )
    }

    mutating func resolvePrimaryTexture(for layer: SceneRenderDescriptor.Layer) -> SceneResourceView.FileInput? {
        guard let modelPath = layer.imagePath else { return nil }
        if let texturePath = layer.staticBaseTexturePath {
            return resolveTextureFile(named: texturePath)
        }
        return resolvePrimaryTexture(modelPath: modelPath)
    }

    mutating func resolvePrimaryTexture(modelPath: String) -> SceneResourceView.FileInput? {
        guard let link = modelLinks.first(modelPath, in: descriptor.modelMaterialLinks, by: \.modelPath),
              let materialPath = descriptor.modelMaterialLinks[link].materialPath,
              let pass = materialPasses.first(materialPath, in: descriptor.materialPasses, by: \.materialPath),
              let textureName = descriptor.materialPasses[pass].texturePaths.first else { return nil }
        return resolveTextureFile(named: textureName)
    }

    func resolveTextureFile(named textureName: String) -> SceneResourceView.FileInput? {
        let pathExtension = (textureName as NSString).pathExtension.lowercased()
        if Self.explicitTextureExtensions.contains(pathExtension) {
            return resourceView.resolvedResource(relativePath: textureName).map(SceneResourceView.FileInput.resource)
        }
        for template in Self.candidatePathTemplates {
            let relative = String(format: template, textureName)
            if let handle = resourceView.resolvedResource(relativePath: relative) {
                return .resource(handle)
            }
        }
        return nil
    }
}
