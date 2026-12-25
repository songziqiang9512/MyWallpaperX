import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One metadata writer for both providers. Remote identities come from their
/// index; discovered ordinary images receive local-only identities.
actor OnlineImageLibraryStore {
    nonisolated enum StoreError: Error, LocalizedError {
        case unsupportedSchema(Int)
        case invalidManifest
        case invalidPath
        case changedRecord

        var errorDescription: String? {
            switch self {
            case .unsupportedSchema(let version): return String(localized: "Online image record version \(version) isn’t supported yet; the original file was kept.")
            case .invalidManifest: return String(localized: "The online image record couldn’t be read; the original file was kept.")
            case .invalidPath: return String(localized: "The online image record contains an invalid file location.")
            case .changedRecord: return String(localized: "The online image record changed; refresh and try again.")
            }
        }
    }

    nonisolated private struct Manifest: Codable {
        var schemaVersion = 1
        var records: [OnlineImageLocalRecord] = []
        var retiredPaths: [String] = []

        private enum CodingKeys: String, CodingKey { case schemaVersion, records, retiredPaths }

        init() {}

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
            guard schemaVersion == 1 else { throw StoreError.unsupportedSchema(schemaVersion) }
            records = try values.decode([OnlineImageLocalRecord].self, forKey: .records)
            retiredPaths = try values.decode([String].self, forKey: .retiredPaths)
        }
    }

    nonisolated private let root: URL
    private var manifests: [OnlineImageSource: Manifest] = [:]
    private var snapshot = OnlineImageLocalSnapshot()

    init(root: URL) {
        self.root = Self.resolvingExistingAncestor(of: root).url
    }

    /// Decode first so existing rows do not wait for directory/stat work.
    /// Missing and corrupt indexes remain distinct; failed reads never replace
    /// a previously admitted in-memory partition.
    func load(_ sources: Set<OnlineImageSource> = Set(OnlineImageSource.allCases)) throws -> OnlineImageLocalSnapshot {
        for source in OnlineImageSource.allCases where sources.contains(source) {
            let url = try indexURL(source)
            let manifest = try readManifest(url, source: source) ?? Manifest()
            manifests[source] = manifest
            snapshot.replaceRecords(manifest.records, in: source)
            snapshot.sourceStatuses[source] = .init(phase: .loading,
                hasSuccessfulScan: snapshot.sourceStatuses[source]?.hasSuccessfulScan == true)
        }
        snapshot.revision &+= 1
        return snapshot
    }

    func scan(_ source: OnlineImageSource) throws -> OnlineImageLocalSnapshot {
        try ensureLoaded(source)
        var next = manifests[source]!
        var missing = snapshot.unavailable.filter { $0.source != source }
        for record in next.records {
            if try containedURL(relativePath: record.relativePath).leafAttributes?[.type] as? FileAttributeType != .typeRegular {
                missing.insert(record.id)
            }
        }
        let excluded = Set(next.records.map(\.relativePath) + next.retiredPaths)
        let relativeDirectory = source.displayName
        let sourceDirectory = try containedURL(relativePath: relativeDirectory)
        let directory = sourceDirectory.url
        let entries: [URL]
        do { entries = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { entries = [] }
        var candidates: [(url: URL, name: String)] = []
        for url in entries {
            let name = url.lastPathComponent
            guard !excluded.contains(relativeDirectory + "/" + name),
                  !["pending", "staging", "part", "tmp"].contains(url.pathExtension.lowercased()) else { continue }
            candidates.append((url, name))
        }
        candidates.sort { $0.name < $1.name }
        for (url, name) in candidates {
            let path = relativeDirectory + "/" + name
            guard let resolved = try? containedURL(relativePath: path),
                  let original = resolved.leafAttributes,
                  original[.type] as? FileAttributeType == .typeRegular,
                  let info = try? Self.imageInfo(url) else { continue }
            let attributes: [FileAttributeKey: Any]
            do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                // A loose file can disappear after decoding. Do not treat a
                // disconnected or replaced source directory as a missing row.
                guard let original = sourceDirectory.leafAttributes,
                      original[.type] as? FileAttributeType == .typeDirectory,
                      let current = try? FileManager.default.attributesOfItem(atPath: directory.path),
                      current[.type] as? FileAttributeType == .typeDirectory,
                      Self.sameFileIdentity(original, current) == true else { throw error }
                continue
            }
            // The inspected path must still describe the file that supplied
            // the dimensions, size and original file attributes.
            if let type = attributes[.type] as? FileAttributeType, type != .typeRegular { continue }
            if Self.sameFileIdentity(original, attributes) == false { continue }
            if let before = original[.size] as? NSNumber,
               let after = attributes[.size] as? NSNumber, before != after { continue }
            if let before = original[.modificationDate] as? Date,
               let after = attributes[.modificationDate] as? Date, before != after { continue }
            next.records.append(.init(assetID: .init(source: source, artworkID: "local:" + path),
                title: url.deletingPathExtension().lastPathComponent, sourceURL: url, author: nil, authorID: nil,
                tags: [], relativePath: path, pixelWidth: info.width, pixelHeight: info.height,
                fileSizeBytes: info.bytes, firstDownloadedAt: attributes[.creationDate] as? Date ?? Date(),
                revision: UUID()))
        }
        if next.records != manifests[source]!.records { return try commit(next, source: source, unavailable: missing) }
        snapshot.unavailable = missing
        snapshot.sourceStatuses[source] = .init(phase: .ready(warnings: []), hasSuccessfulScan: true)
        snapshot.revision &+= 1
        return snapshot
    }

    func failed(_ source: OnlineImageSource, message: String) -> OnlineImageLocalSnapshot {
        snapshot.sourceStatuses[source] = .init(phase: .failed(message: message),
            hasSuccessfulScan: snapshot.sourceStatuses[source]?.hasSuccessfulScan == true)
        snapshot.failedPublicationOrder &+= 1
        return snapshot
    }

    /// Image decoding and format admission finish before this method. A new
    /// revision never overwrites the bytes referenced by a current desktop.
    func publish(stagingURL: URL, asset: OnlineImageAsset, width: Int, height: Int,
                 fileSizeBytes: Int64, fileExtension: String) throws -> OnlineImageLocalSnapshot {
        try ensureLoaded(asset.id.source)
        try Task.checkCancellation()
        guard !asset.id.artworkID.isEmpty, asset.id.pageIndex >= 0,
              asset.id.source != .wallhaven || asset.id.pageIndex == 0,
              width > 0, height > 0, fileSizeBytes > 0,
              !fileExtension.isEmpty,
              fileExtension.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else {
            throw StoreError.invalidManifest
        }
        var next = manifests[asset.id.source]!
        let oldIndex = next.records.firstIndex { $0.assetID == asset.id }
        let old = oldIndex.map { next.records[$0] }
        let revision = UUID()
        let relativePath = asset.id.source.displayName + "/" + revision.uuidString + "." + fileExtension.lowercased()
        let record = OnlineImageLocalRecord(assetID: asset.id, title: asset.title, sourceURL: asset.sourceURL,
            author: asset.author, authorID: asset.authorID, tags: asset.tags, relativePath: relativePath,
            pixelWidth: width, pixelHeight: height, fileSizeBytes: fileSizeBytes,
            firstDownloadedAt: old?.firstDownloadedAt ?? Date(), revision: revision, rating: asset.rating)
        let destination = try containedURL(relativePath: record.relativePath).url
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try FileManager.default.moveItem(at: stagingURL, to: destination)
            let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw StoreError.invalidManifest }
            if let oldIndex {
                next.records[oldIndex] = record
                if let old { next.retiredPaths.append(old.relativePath) }
            } else { next.records.append(record) }
            return try commit(next, source: asset.id.source, unavailable: snapshot.unavailable.subtracting([asset.id]))
        } catch {
            // This UUID belongs only to this uncommitted attempt. Old records,
            // old revisions and service-owned staging are never cleaned here.
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// The service has already confirmed source unlink. This operation only
    /// removes its exact captured record, never a newer replacement or a file.
    func removeRecord(id: OnlineImageAssetID, expectedRevision: UUID) throws -> OnlineImageLocalSnapshot {
        try ensureLoaded(id.source)
        var next = manifests[id.source]!
        guard let index = next.records.firstIndex(where: { $0.assetID == id }),
              next.records[index].revision == expectedRevision else { throw StoreError.changedRecord }
        next.records.remove(at: index)
        return try commit(next, source: id.source, unavailable: snapshot.unavailable.subtracting([id]))
    }

    /// Locator projection does no filesystem work. Disk consumption performs
    /// the symbolic-link and ordinary-file checks in load/publish instead.
    nonisolated func fileURL(for record: OnlineImageLocalRecord) throws -> URL {
        try relativeURL(relativePath: record.relativePath)
    }

    /// Card metadata uses the decoded path text, not the URL's directory flag.
    /// Real URL consumers and containment checks still infer the directory.
    nonisolated func catalogPath(for record: OnlineImageLocalRecord) throws -> String {
        try relativeURL(relativePath: record.relativePath, omitsDirectoryProbe: true).path
    }

    private func ensureLoaded(_ source: OnlineImageSource) throws {
        if manifests[source] == nil { _ = try load([source]) }
    }

    private func commit(_ next: Manifest, source: OnlineImageSource,
                        unavailable nextUnavailable: Set<OnlineImageAssetID>) throws -> OnlineImageLocalSnapshot {
        let manifestURL = try indexURL(source)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(next)
        // This is the final cancellation boundary. After atomic publication,
        // cancellation cannot turn a committed asset into failure or unlink it.
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: manifestURL, options: .atomic)
        manifests[source] = next
        snapshot.replaceRecords(next.records, in: source)
        snapshot.unavailable = nextUnavailable
        snapshot.sourceStatuses[source] = .init(phase: .ready(warnings: []), hasSuccessfulScan: true)
        snapshot.revision &+= 1
        return snapshot
    }

    private func indexURL(_ source: OnlineImageSource) throws -> URL {
        try containedURL(relativePath: source.displayName + "/." + source.rawValue + ".json").url
    }

    private func readManifest(_ url: URL, source: OnlineImageSource) throws -> Manifest? {
        let bytes: Data
        do { bytes = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        let value: Manifest
        do { value = try JSONDecoder().decode(Manifest.self, from: bytes) }
        catch let error as StoreError { throw error }
        catch { throw StoreError.invalidManifest }
        try validate(value)
        guard value.records.allSatisfy({ $0.id.source == source }) else { throw StoreError.invalidManifest }
        return value
    }

    /// Manifest admission uses the same path syntax as consumers, without
    /// materializing locators that would immediately be discarded.
    private func validate(_ value: Manifest) throws {
        var assets = Set<OnlineImageAssetID>(), paths = Set<String>()
        for record in value.records {
            guard !record.assetID.artworkID.isEmpty, record.assetID.pageIndex >= 0,
                  record.assetID.source != .wallhaven || record.assetID.pageIndex == 0,
                  record.pixelWidth > 0, record.pixelHeight > 0, record.fileSizeBytes > 0,
                  assets.insert(record.assetID).inserted, paths.insert(record.relativePath).inserted else {
                throw StoreError.invalidManifest
            }
            try validateRelativePath(record.relativePath)
        }
        for path in value.retiredPaths {
            guard paths.insert(path).inserted else { throw StoreError.invalidManifest }
            try validateRelativePath(path)
        }
    }

    private static func sameFileIdentity(_ before: [FileAttributeKey: Any], _ after: [FileAttributeKey: Any]) -> Bool? {
        let device = before[.systemNumber] as? NSNumber, currentDevice = after[.systemNumber] as? NSNumber
        if let device, let currentDevice, device != currentDevice { return false }
        guard let inode = before[.systemFileNumber] as? NSNumber,
              let current = after[.systemFileNumber] as? NSNumber, inode.uint64Value != 0, current.uint64Value != 0 else { return nil }
        if inode != current { return false }
        return device != nil && currentDevice != nil ? true : nil
    }

    nonisolated static func imageInfo(_ url: URL) throws -> (width: Int, height: Int, bytes: Int64, extensionName: String) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, let type = CGImageSourceGetType(source),
              let utType = UTType(type as String), utType.conforms(to: .image), let ext = utType.preferredFilenameExtension,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0,
              CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 32, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil else {
            throw OnlineImageError.message(String(localized: "The downloaded content isn’t a readable static original image, so it wasn’t added to the library."))
        }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return (width, height, Int64(size), ext)
    }

    nonisolated private func validateRelativePath(_ relativePath: String) throws {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard root.isFileURL, !components.isEmpty, !relativePath.utf8.contains(0),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw StoreError.invalidPath }
    }

    nonisolated private func relativeURL(relativePath: String, omitsDirectoryProbe: Bool = false) throws -> URL {
        try validateRelativePath(relativePath)
        let url = omitsDirectoryProbe ? root.appendingPathComponent(relativePath, isDirectory: false)
            : root.appendingPathComponent(relativePath)
        return url.standardizedFileURL
    }

    nonisolated private func containedURL(relativePath: String) throws -> (url: URL, leafAttributes: [FileAttributeKey: Any]?) {
        let url = try relativeURL(relativePath: relativePath)
        let resolved = Self.resolvingExistingAncestor(of: url)
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard !resolved.unresolvedSymbolicLink, resolved.url.path.hasPrefix(prefix), resolved.url.path != root.path else {
            throw StoreError.invalidPath
        }
        return (url, resolved.leafAttributes)
    }

    /// Foundation can spell /private/tmp differently before and after a leaf
    /// exists. Resolve the existing ancestor once, then append absent leaves;
    /// symbolic-link entries count as existing even if their targets vanished.
    nonisolated private static func resolvingExistingAncestor(of input: URL) -> (url: URL, unresolvedSymbolicLink: Bool, leafAttributes: [FileAttributeKey: Any]?) {
        guard input.isFileURL else { return (input, false, nil) }
        var ancestor = input.standardizedFileURL
        var missing: [String] = []
        var attributes = try? FileManager.default.attributesOfItem(atPath: ancestor.path)
        let leafAttributes = attributes
        while attributes == nil {
            let parent = ancestor.deletingLastPathComponent()
            if parent.path == ancestor.path { break }
            missing.append(ancestor.lastPathComponent)
            ancestor = parent
            attributes = try? FileManager.default.attributesOfItem(atPath: ancestor.path)
        }
        let resolved = ancestor.resolvingSymlinksInPath()
        let unresolvedSymbolicLink = attributes?[.type] as? FileAttributeType == .typeSymbolicLink
            && (try? FileManager.default.attributesOfItem(atPath: resolved.path))?[.type] as? FileAttributeType == .typeSymbolicLink
        return (missing.reversed().reduce(resolved) { $0.appendingPathComponent($1) }, unresolvedSymbolicLink, leafAttributes)
    }
}
