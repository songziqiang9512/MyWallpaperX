//
//  SILService.swift
//  MyWallpaperX — Modules/StaticImageLibrary/Core
//
//  图片壁纸库核心服务。
//  依赖：Models、Shared（无）。不依赖 VideoLibrary 任何类型。
//

import AppKit
import Combine
import Foundation
import Synchronization
import UniformTypeIdentifiers

enum SILThumbnailStore {
    static let sharedCache = ThumbnailCache(
        label: "com.mywallpaper.sil.thumbnail",
        countLimit: 4096,
        // 本地图片回访的有界已解码预算（预算总表见 ThumbnailCache.init 注释）
        totalCostLimit: 192 * 1024 * 1024,
        namespace: "staticimagelibrary",
        usesFailureCache: true
    )
}

// MARK: - 数据模型

struct SILWallpaper: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var path: String
    var title: String
    var fileSize: Int64?
    var pixelWidth: Int?
    var pixelHeight: Int?
    var tags: [String]
    var lastUsed: Date
    var addedAt: Date

    init(path: String, reusingMetadata: SILWallpaper? = nil) {
        self.id = UUID().uuidString
        self.path = path
        self.title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        if let reusingMetadata {
            self.fileSize = reusingMetadata.fileSize
            self.pixelWidth = reusingMetadata.pixelWidth
            self.pixelHeight = reusingMetadata.pixelHeight
        } else {
            self.fileSize = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64)
            // Read dimensions without decoding pixels.
            if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                self.pixelWidth  = props[kCGImagePropertyPixelWidth]  as? Int
                self.pixelHeight = props[kCGImagePropertyPixelHeight] as? Int
            } else {
                self.pixelWidth  = nil
                self.pixelHeight = nil
            }
        }
        self.tags = []
        self.lastUsed = Date.distantPast
        self.addedAt = Date()
    }
}

// MARK: - SILService

final class SILService: ObservableObject {

    static let shared = SILService()

    @Published var wallpapers: [SILWallpaper] = []
    private let persistenceURL: URL
    private var metadataLoadGeneration: UInt64 = 0
    private weak var metadataLoadCancellation: MetadataLoadCancellation?
    nonisolated private final class MetadataLoadCancellation: Sendable {
        let revoked = Atomic<Bool>(false)
    }
    nonisolated private struct MissingImageDimensions: Sendable {
        let id: String
        let path: String
        let pixelWidth: Int?
        let pixelHeight: Int?
    }

    /// 供外部（如重置功能）访问持久化文件路径
    var silPersistenceURL: URL { persistenceURL }

    private init() {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "MyWallpaperX")
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        self.persistenceURL = appSupport.appendingPathComponent("sil_wallpapers.json")
        load()
    }

    // MARK: - 持久化

    func load() {
        invalidatePendingMetadataLoad()
        guard let data = try? Data(contentsOf: persistenceURL),
              let decoded = try? JSONDecoder().decode([SILWallpaper].self, from: data) else { return }
        let generation = metadataLoadGeneration
        wallpapers = decoded
        // The publication can synchronously revoke this load. Do not install
        // its cancellation handle over the observer's newer operation.
        guard generation == metadataLoadGeneration else { return }
        // 旧索引立即可见，缺失尺寸只在 utility 读 header，不阻塞网格展示。
        var missing: [MissingImageDimensions] = []
        for index in decoded.indices where decoded[index].pixelWidth == nil || decoded[index].pixelHeight == nil {
            let item = decoded[index]
            missing.append(.init(id: item.id, path: item.path, pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight))
        }
        guard !missing.isEmpty else { return }
        let cancellation = MetadataLoadCancellation()
        metadataLoadCancellation = cancellation
        DispatchQueue.global(qos: .utility).async { [weak self, missing] in
            var updates: [(request: MissingImageDimensions, width: Int?, height: Int?)] = []
            for request in missing {
                // An ImageIO read already in progress is allowed to finish.
                guard !cancellation.revoked.load(ordering: .relaxed) else { return }
                if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: request.path) as CFURL, nil),
                   let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                    let width = request.pixelWidth == nil ? props[kCGImagePropertyPixelWidth] as? Int : nil
                    let height = request.pixelHeight == nil ? props[kCGImagePropertyPixelHeight] as? Int : nil
                    if width != nil || height != nil { updates.append((request, width, height)) }
                }
            }
            guard !updates.isEmpty, !cancellation.revoked.load(ordering: .relaxed) else { return }
            DispatchQueue.main.async { [weak self, updates] in
                self?.applyLoadedImageDimensions(updates, generation: generation)
            }
        }
    }

    func invalidatePendingMetadataLoad() {
        metadataLoadGeneration &+= 1
        metadataLoadCancellation?.revoked.store(true, ordering: .relaxed)
        metadataLoadCancellation = nil
    }

    private func applyLoadedImageDimensions(
        _ updates: [(request: MissingImageDimensions, width: Int?, height: Int?)], generation: UInt64
    ) {
        guard generation == metadataLoadGeneration else { return }
        if updates.count == 1 {
            let (request, width, height) = updates[0]
            var enriched = wallpapers
            var changed = false
            // A single successful header can still fill several copies of the
            // same image. Unrelated incomplete rows need no temporary index.
            for index in wallpapers.indices where wallpapers[index].pixelWidth == nil || wallpapers[index].pixelHeight == nil {
                guard wallpapers[index].id == request.id, wallpapers[index].path == request.path else { continue }
                if request.pixelWidth == nil, enriched[index].pixelWidth == nil, let width {
                    enriched[index].pixelWidth = width
                    changed = true
                }
                if request.pixelHeight == nil, enriched[index].pixelHeight == nil, let height {
                    enriched[index].pixelHeight = height
                    changed = true
                }
            }
            if changed {
                wallpapers = enriched
                save()
            }
            return
        }
        // Unique IDs store only the current row. Only duplicates need links.
        var currentByID: [String: Int] = [:]
        var previousByIndex: [Int: Int] = [:]
        for index in wallpapers.indices where wallpapers[index].pixelWidth == nil || wallpapers[index].pixelHeight == nil {
            if let previous = currentByID.updateValue(index, forKey: wallpapers[index].id) {
                previousByIndex[index] = previous
            }
        }
        var enriched = wallpapers
        var changed = false
        for (request, width, height) in updates {
            var current = currentByID[request.id]
            while let index = current {
                current = previousByIndex[index]
                guard enriched[index].path == request.path else { continue }
                if request.pixelWidth == nil, enriched[index].pixelWidth == nil, let width {
                    enriched[index].pixelWidth = width
                    changed = true
                }
                if request.pixelHeight == nil, enriched[index].pixelHeight == nil, let height {
                    enriched[index].pixelHeight = height
                    changed = true
                }
            }
        }
        if changed {
            wallpapers = enriched
            save()
        }
    }

    func save() {
        try? persistWallpaperMetadata(wallpapers)
    }

    /// Same JSON owner for normal saves and an acknowledged settings import.
    func persistWallpaperMetadata(_ values: [SILWallpaper], synchronize: Bool = false) throws {
        let data = try JSONEncoder().encode(values)
        try data.write(to: persistenceURL, options: .atomic)
        guard synchronize else { return }
        let handle = try FileHandle(forWritingTo: persistenceURL)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    var currentActiveWallpaperPath: String? {
        guard let screen = NSScreen.main else { return nil }
        return NSWorkspace.shared.desktopImageURL(for: screen)?.path
    }

    // MARK: - 导入

    static var allowedUTTypes: [UTType] {
        [.jpeg, .png, .heic, .heif, .tiff, .bmp, .gif, 
         UTType("public.avif") ?? .image,
         UTType(filenameExtension: "webp") ?? .image]
    }

    static func isSupportedImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return allowedUTTypes.contains { type.conforms(to: $0) }
    }

    func importImages(from urls: [URL], presentingIn window: NSWindow? = nil,
                      presentsSummary: Bool = true, completion: ((WallpaperSourceImportResult) -> Void)? = nil) {
        let importEpoch = metadataLoadGeneration
        // 枚举目录、逐文件读元数据都在后台执行，主线程只做落库与 UI 刷新
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var fileURLs: [URL] = []
            var rejected: [WallpaperSourceImportResult.Item] = []
            let fm = FileManager.default
            for url in urls {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    let previousCount = fileURLs.count
                    if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: nil) {
                        for case let fileURL as URL in enumerator where Self.isSupportedImage(fileURL) {
                            fileURLs.append(fileURL)
                        }
                    }
                    if previousCount == fileURLs.count {
                        rejected.append(.init(sourceURL: url, disposition: .failed, organizationItem: nil,
                                              failureMessage: String(localized: "The folder can't be read or contains no supported images")))
                    }
                } else if Self.isSupportedImage(url) {
                    fileURLs.append(url)
                } else {
                    rejected.append(.init(sourceURL: url, disposition: .failed, organizationItem: nil, failureMessage: String(localized: "Unsupported Image Format")))
                }
            }
            let requestedCount = fileURLs.count
            var candidates: [(url: URL, wallpaper: SILWallpaper, available: Bool)] = []
            candidates.reserveCapacity(requestedCount)
            // Repeated raw paths share only this worker's first metadata;
            // each occurrence keeps its own identity and availability.
            var metadataByRawPath: [Data: SILWallpaper] = [:]
            for url in fileURLs {
                let path = url.path
                var isDirectory: ObjCBool = false
                if fm.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue {
                    let key = Data(path.utf8)
                    let metadata = metadataByRawPath[key]
                    let wallpaper = SILWallpaper(path: path, reusingMetadata: metadata)
                    if case .none = metadata { metadataByRawPath[key] = wallpaper }
                    candidates.append((url, wallpaper, fm.isReadableFile(atPath: path)))
                } else {
                    rejected.append(.init(sourceURL: url, disposition: .failed, organizationItem: nil,
                                          failureMessage: isDirectory.boolValue ? String(localized: "That path is a folder, not an image file") : String(localized: "File not found")))
                }
            }
            let missingCount = requestedCount - candidates.count
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.finishImport(candidates: candidates, importEpoch: importEpoch,
                                   requestedCount: requestedCount,
                                   missingCount: missingCount,
                                   presentingIn: window,
                                   presentsSummary: presentsSummary, rejected: rejected, completion: completion)
            }
        }
    }

    /// Commit source metadata on the main thread; membership is a separate Store transaction.
    private func finishImport(
        candidates: [(url: URL, wallpaper: SILWallpaper, available: Bool)], importEpoch: UInt64,
        requestedCount: Int,
        missingCount: Int,
        presentingIn window: NSWindow?,
        presentsSummary: Bool, rejected: [WallpaperSourceImportResult.Item], completion: ((WallpaperSourceImportResult) -> Void)?
    ) {
        guard metadataLoadGeneration == importEpoch else { return }
        var staged = wallpapers
        var indexByNormalizedPath: [String: Int] = [:]
        // Nothing to deduplicate for a rejected batch. Keep the summary and receipt below.
        if !candidates.isEmpty {
            for (index, wallpaper) in wallpapers.enumerated() {
                let key = Self.normalizedPath(wallpaper.path)
                if indexByNormalizedPath[key] == nil { indexByNormalizedPath[key] = index }
            }
        }
        var added = 0
        var addedPaths = Set<String>()
        var duplicateCount = 0
        for candidate in candidates {
            let key = Self.normalizedPath(candidate.url.path)
            if indexByNormalizedPath[key] != nil {
                duplicateCount += 1
                continue
            }
            indexByNormalizedPath[key] = staged.count
            staged.append(candidate.wallpaper)
            addedPaths.insert(key)
            added += 1
        }

        var persistenceFailure: String?
        if completion != nil, !candidates.isEmpty {
            // An explicit organization/relocation command must not receive a
            // successful source receipt before this same JSON owner saves it.
            do {
                try persistWallpaperMetadata(staged, synchronize: true)
                if added > 0 { wallpapers = staged }
            } catch {
                // Atomic write may have succeeded before its durability ACK
                // failed. Keep this source owner's memory aligned with the
                // readable disk fact, but never grant organization success.
                if let data = try? Data(contentsOf: persistenceURL),
                   let saved = try? JSONDecoder().decode([SILWallpaper].self, from: data) {
                    wallpapers = saved
                }
                persistenceFailure = String(localized: "Image library didn’t confirm the save:") + error.localizedDescription
                added = 0
            }
        } else {
            if added > 0 {
                wallpapers = staged
                save()
            }
        }
        guard metadataLoadGeneration == importEpoch else { return }
        if presentsSummary {
            var lines: [String] = [
                String(localized: "Total selected: \(requestedCount)"),
                String(localized: "Newly imported: \(added)")
            ]
            let skipped = requestedCount - added - duplicateCount - missingCount
            if duplicateCount > 0 { lines.append(String(localized: "\(duplicateCount) files are already in the list")) }
            if missingCount > 0  { lines.append(String(localized: "\(missingCount) files are missing")) }
            if skipped > 0       { lines.append(String(localized: "Skipped: \(skipped)")) }
            if let persistenceFailure { lines.append(persistenceFailure) }
            let alert = makeAppAlert(title: String(localized: "Import Results"), message: lines.joined(separator: "\n"))
            presentAppAlert(alert, in: window ?? appModalHostWindow())
            guard metadataLoadGeneration == importEpoch else { return }
        }
        if let completion {
            var reportedNew = Set<String>()
            let accepted = candidates.map { candidate -> WallpaperSourceImportResult.Item in
                if let persistenceFailure {
                    return .init(sourceURL: candidate.url, disposition: .failed, organizationItem: nil,
                                 failureMessage: persistenceFailure)
                }
                let key = Self.normalizedPath(candidate.url.path)
                guard let index = indexByNormalizedPath[key], wallpapers.indices.contains(index) else {
                    return .init(sourceURL: candidate.url, disposition: .failed, organizationItem: nil,
                                 failureMessage: String(localized: "Library contents changed; the import didn’t complete"))
                }
                let item = wallpapers[index]
                let disposition: WallpaperSourceImportResult.Disposition = addedPaths.contains(key) && reportedNew.insert(key).inserted ? .added : .existing
                return .init(sourceURL: candidate.url, disposition: disposition,
                    organizationItem: .init(reference: .init(provider: .staticImageLibrary, sourceID: item.id),
                        locator: .init(path: item.path, titleHint: item.title, mediaKind: .image),
                        isPublishedLocally: true, isAvailable: candidate.available),
                    failureMessage: candidate.available ? nil : String(localized: "The image was added to the library but couldn’t be read, so it wasn’t added to the list."))
            }
            completion(.init(items: accepted + rejected))
        }
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: - 删除

    /// Delete only explicitly confirmed regular source files. Keeping source
    /// facts lets retained relationships become unavailable instead of vanish.
    func deleteSourceFiles(ids: [String], isInUse: @escaping (URL) -> Bool,
                           completion: @escaping (WallpaperSourceDeletionResult) -> Void) {
        let generation = metadataLoadGeneration
        var results: [WallpaperSourceDeletionResult.Item] = []
        var requests: [(WallpaperReference, WallpaperSourceFileDeletion.Prepared)] = []
        let requested = Set(ids.map { Data($0.utf8) })
        var items: [Data: (id: String, path: String)] = [:]
        if !requested.isEmpty {
            for item in wallpapers {
                let id = item.id, key = Data(id.utf8)
                guard requested.contains(key), items[key] == nil else { continue }
                items[key] = (id, item.path)
                if items.count == requested.count { break }
            }
        }
        for id in requested {
            guard let item = items[id] else { continue }
            let reference = WallpaperReference(provider: .staticImageLibrary, sourceID: item.id)
            let url = URL(fileURLWithPath: item.path).standardizedFileURL
            do {
                guard !isInUse(url) else {
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: String(localized: "The source image is playing or being prepared. Stop playback first, then try again.")])
                }
                requests.append((reference, try WallpaperSourceFileDeletion.prepare(url)))
            } catch {
                results.append(.init(reference: reference, sourceURL: url, succeeded: false, sourceFileDeleted: false,
                    failureMessage: error.localizedDescription))
            }
        }
        guard !requests.isEmpty else { completion(.init(items: results)); return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let report = WallpaperSourceFileDeletion.removeBatch(requests, initialResults: results) { reference, url in
                self.metadataLoadGeneration == generation
                    && self.wallpapers.contains { $0.id.utf8.elementsEqual(reference.sourceID.utf8) && Self.normalizedPath($0.path) == Self.normalizedPath(url.path) }
                    && !isInUse(url)
            }
            DispatchQueue.main.async { completion(report) }
        }
    }

}
