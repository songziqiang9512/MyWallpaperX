import Combine
import Foundation

/// The catalog observes these rows directly. Playback can reconcile an existing
/// selection after the SQLite read but cannot publish a second list.
@MainActor final class VideoLibraryIndex {
    @Published private(set) var wallpapers: [VideoWallpaper] = [] {
        didSet {
            guard !initialIndexInternalPublication else { return }
            recordInitialIndexChanges(from: oldValue, to: wallpapers)
            scheduleWallpapersAutoPersist()
        }
    }
    var didLoad: ((Set<String>) -> Void)?
    var unreadableRecovery: (() -> Void)?
    private let defaults: UserDefaults
    private let wallpaperIndexStore = WallpaperIndexStore.shared
    private let wallpapersKey = "Wallpapers"
    private var wallpapersAutoSaveWorkItem: DispatchWorkItem?
    private struct WallpaperIndexSaveSnapshot {
        let wallpapers: [VideoWallpaper]
        let revision: UInt64
        let epoch: UInt64
    }
    private var wallpaperIndexSaveRevision: UInt64 = 0
    private(set) var wallpaperIndexSaveEpoch: UInt64 = 0
    @Published private(set) var didFinishInitialIndexLoad = false
    private var initialIndexChanges = WallpaperIndexStartupChanges()
    private var initialIndexLoadGeneration: UInt64 = 0
    private var initialIndexLoadInFlight = false
    private var initialIndexInternalPublication = false
    private var initialIndexGlobalMutationDepth = 0
    private var wallpaperIndexSaveInFlight: WallpaperIndexSaveSnapshot?
    private var pendingWallpaperIndexSave: WallpaperIndexSaveSnapshot?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func append(_ rows: [VideoWallpaper]) {
        guard !rows.isEmpty else { return }
        wallpapers.append(contentsOf: rows)
    }

    func clearPreviews() {
        withInitialIndexGlobalMutation(.clearPreviews) {
            wallpapers = wallpapers.map { row in
                var cleared = row
                cleared.staticFramePath = nil
                return cleared
            }
        }
    }

    func persistCurrentIndex() throws {
        try persistWallpaperIndexNow(wallpapers)
    }

    func persistReplacement(_ rows: [VideoWallpaper]) throws {
        try persistWallpaperIndexNow(rows)
        guard wallpapers != rows else { return }
        initialIndexInternalPublication = true
        wallpapers = rows
        initialIndexInternalPublication = false
    }

    private func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func saveCodableValue<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value), data != defaults.data(forKey: key) {
            defaults.set(data, forKey: key)
        }
    }

    private var initialIndexChangesKey: String { "WallpaperIndexStartupChangesV1" }
    private var unreadableInitialIndexChangesKey: String { "WallpaperIndexStartupChangesUnreadable" }

    private func beginInitialIndexLoad() {
        initialIndexLoadGeneration &+= 1
        initialIndexLoadInFlight = false
        initialIndexChanges = WallpaperIndexStartupChanges()
        if let data = defaults.data(forKey: initialIndexChangesKey) {
            do {
                let decoded = try JSONDecoder().decode(WallpaperIndexStartupChanges.self, from: data)
                guard decoded.isValid(normalize: normalizedPath) else { throw CocoaError(.coderReadCorrupt) }
                initialIndexChanges = decoded
            } catch {
                // Keep one exact, bounded recovery copy; never reinterpret it as
                // an empty complete library or overwrite the existing SQLite DB.
                defaults.set(data, forKey: unreadableInitialIndexChangesKey)
                defaults.removeObject(forKey: initialIndexChangesKey)
                unreadableRecovery?()
            }
        }
    }

    func loadWallpapers() {
        beginInitialIndexLoad()
        initialIndexInternalPublication = true
        defer { initialIndexInternalPublication = false }
        // A complete failed-save snapshot (including []) supersedes SQLite.
        if let data = defaults.data(forKey: wallpapersKey),
           let fallback = try? JSONDecoder().decode([VideoWallpaper].self, from: data) {
            wallpapers = deduplicatedWallpapersByPath(fallback)
            didFinishInitialIndexLoad = true
            saveWallpapers()
            return
        }
        wallpapers = initialIndexChanges.merged(with: [], materializePatches: true, normalize: normalizedPath)
        retryInitialIndexLoadIfNeeded()
    }

    func recordInitialIndexUserSelection(_ wallpaper: VideoWallpaper) {
        guard !didFinishInitialIndexLoad else { return }
        initialIndexChanges.record(path: normalizedPath(wallpaper.path), old: nil, new: wallpaper)
    }

    private func recordInitialIndexChanges(from old: [VideoWallpaper], to new: [VideoWallpaper]) {
        guard !didFinishInitialIndexLoad, initialIndexGlobalMutationDepth == 0 else { return }
        let oldByPath = firstWallpapersByPath(old), newByPath = firstWallpapersByPath(new)
        for wallpaper in old {
            let path = normalizedPath(wallpaper.path)
            if newByPath[path] == nil { initialIndexChanges.record(path: path, old: wallpaper, new: nil) }
        }
        for wallpaper in new {
            let path = normalizedPath(wallpaper.path)
            if oldByPath[path] != wallpaper {
                initialIndexChanges.record(path: path, old: oldByPath[path], new: wallpaper)
            }
        }
    }

    private func firstWallpapersByPath(_ source: [VideoWallpaper]) -> [String: VideoWallpaper] {
        source.reduce(into: [:]) { values, wallpaper in
            let path = normalizedPath(wallpaper.path)
            if values[path] == nil { values[path] = wallpaper }
        }
    }

    private func withInitialIndexGlobalMutation(_ step: WallpaperIndexStartupChanges.Step, _ body: () -> Void) {
        guard !didFinishInitialIndexLoad else { body(); return }
        initialIndexGlobalMutationDepth += 1
        body()
        initialIndexGlobalMutationDepth -= 1
        initialIndexChanges.steps.append(step)
        persistInitialIndexChanges()
    }

    private func persistInitialIndexChanges() {
        guard !initialIndexChanges.isEmpty else { return }
        saveCodableValue(initialIndexChanges, forKey: initialIndexChangesKey)
    }

    private func retryInitialIndexLoadIfNeeded() {
        guard !didFinishInitialIndexLoad, !initialIndexLoadInFlight else { return }
        initialIndexLoadInFlight = true
        initialIndexLoadGeneration &+= 1
        let generation = initialIndexLoadGeneration, epoch = wallpaperIndexSaveEpoch
        wallpaperIndexStore.loadInitialIndexAsync { [weak self] result in
            guard let self, self.wallpaperIndexSaveEpoch == epoch,
                  self.initialIndexLoadGeneration == generation else { return }
            self.initialIndexLoadInFlight = false
            switch result {
            case .success(let index):
                if self.settleInitialIndex(index) { self.saveWallpapers() }
            case .failure:
                self.persistInitialIndexChanges()
            }
        }
    }

    private func settleInitialIndexForFlush() -> Bool {
        guard !didFinishInitialIndexLoad else { return true }
        initialIndexLoadGeneration &+= 1
        initialIndexLoadInFlight = false
        do {
            return settleInitialIndex(try wallpaperIndexStore.loadInitialIndex())
        } catch {
            persistInitialIndexChanges()
            return false
        }
    }

    private func settleInitialIndex(_ index: WallpaperIndexStore.LoadedIndex) -> Bool {
        initialIndexLoadGeneration &+= 1
        initialIndexLoadInFlight = false
        initialIndexInternalPublication = true
        let baseline = index.wallpapers
        let merged = initialIndexChanges.merged(with: baseline, normalize: normalizedPath)
        let removed = initialIndexChanges.removedPaths
        let needsSave = !index.initialized || !initialIndexChanges.isEmpty
        // This commit already includes any edit waiting on the debounce.
        wallpapersAutoSaveWorkItem?.cancel()
        wallpapersAutoSaveWorkItem = nil
        wallpapers = merged
        initialIndexInternalPublication = false
        didFinishInitialIndexLoad = true
        didLoad?(removed)
        scheduleInitialIndexFileSizes(merged)
        return needsSave
    }

    private func scheduleInitialIndexFileSizes(_ snapshot: [VideoWallpaper]) {
        let missing = snapshot.filter { $0.fileSize == nil }.map { (id: $0.id, path: $0.path) }
        guard !missing.isEmpty else { return }
        let epoch = wallpaperIndexSaveEpoch
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let updates = missing.compactMap { item -> (id: String, path: String, size: Int64)? in
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: item.path),
                      let size = attributes[.size] as? Int64 else { return nil }
                return (item.id, item.path, size)
            }
            guard !updates.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.wallpaperIndexSaveEpoch == epoch else { return }
                var wanted: [String: [String: Int64]] = [:]
                for update in updates where wanted[update.id]?[update.path] == nil {
                    wanted[update.id, default: [:]][update.path] = update.size
                }
                var updated = self.wallpapers
                var changed = false
                for index in updated.indices {
                    let id = updated[index].id, path = updated[index].path
                    guard let size = wanted[id]?.removeValue(forKey: path) else { continue }
                    if wanted[id]?.isEmpty == true { wanted.removeValue(forKey: id) }
                    if updated[index].fileSize == nil {
                        updated[index].fileSize = size
                        changed = true
                    }
                    if wanted.isEmpty { break }
                }
                if changed { self.wallpapers = updated }
            }
        }
    }

    private func clearInitialIndexRecoveryAfterSave() {
        defaults.removeObject(forKey: initialIndexChangesKey)
        initialIndexChanges = WallpaperIndexStartupChanges()
    }

    private func invalidateInitialIndexLoad() {
        initialIndexLoadGeneration &+= 1
        initialIndexLoadInFlight = false
        clearInitialIndexRecoveryAfterSave()
        defaults.removeObject(forKey: unreadableInitialIndexChangesKey)
    }

    private func scheduleWallpapersAutoPersist() {
        wallpapersAutoSaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.wallpapersAutoSaveWorkItem = nil
            self.saveWallpapers()
        }
        wallpapersAutoSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: workItem)
    }

    private func deduplicatedWallpapersByPath(_ source: [VideoWallpaper]) -> [VideoWallpaper] {
        // 按标准化路径合并索引中的重复项。
        var loaded: [VideoWallpaper] = []
        loaded.reserveCapacity(source.count)
        var seenPaths = Set<String>()
        for wallpaper in source {
            let dedupePath = URL(fileURLWithPath: wallpaper.path).standardizedFileURL.path
            if seenPaths.insert(dedupePath).inserted {
                loaded.append(wallpaper)
            }
        }
        return loaded
    }

    private func saveWallpapers() {
        guard didFinishInitialIndexLoad else {
            persistInitialIndexChanges()
            retryInitialIndexLoadIfNeeded()
            return
        }
        wallpaperIndexSaveRevision &+= 1
        pendingWallpaperIndexSave = WallpaperIndexSaveSnapshot(
            wallpapers: wallpapers, revision: wallpaperIndexSaveRevision, epoch: wallpaperIndexSaveEpoch
        )
        submitPendingWallpaperIndexSave()
    }

    private func submitPendingWallpaperIndexSave() {
        guard wallpaperIndexSaveInFlight == nil, let request = pendingWallpaperIndexSave else { return }
        pendingWallpaperIndexSave = nil
        wallpaperIndexSaveInFlight = request
        wallpaperIndexStore.saveWallpapersAsync(request.wallpapers) { [weak self] result in
            guard let self, self.wallpaperIndexSaveInFlight?.revision == request.revision,
                  self.wallpaperIndexSaveInFlight?.epoch == request.epoch else { return }
            self.wallpaperIndexSaveInFlight = nil
            if self.wallpaperIndexSaveEpoch == request.epoch,
               self.wallpaperIndexSaveRevision == request.revision {
                self.applyWallpaperIndexSaveResult(result, snapshot: request.wallpapers)
            }
            self.submitPendingWallpaperIndexSave()
        }
    }

    private func applyWallpaperIndexSaveResult(_ result: Result<Void, Error>, snapshot: [VideoWallpaper]) {
        switch result {
        case .success:
            defaults.removeObject(forKey: wallpapersKey)
            clearInitialIndexRecoveryAfterSave()
        case .failure:
            saveCodableValue(snapshot, forKey: wallpapersKey)
        }
    }

    func flushWallpaperIndex() {
        // Settled saves need no second full-table write at exit. Retain the
        // original barrier for a debounced edit, unfinished write or recovery.
        guard !didFinishInitialIndexLoad || wallpapersAutoSaveWorkItem != nil
            || wallpaperIndexSaveInFlight != nil || pendingWallpaperIndexSave != nil
            || defaults.object(forKey: wallpapersKey) != nil else { return }
        wallpapersAutoSaveWorkItem?.cancel()
        wallpapersAutoSaveWorkItem = nil
        // A failed read retains the old DB and a versioned delta, never a partial full snapshot.
        guard settleInitialIndexForFlush() else { return }
        let snapshot = wallpapers
        do {
            try persistWallpaperIndexNow(snapshot)
        } catch {
            applyWallpaperIndexSaveResult(.failure(error), snapshot: snapshot)
        }
    }

    /// Explicit profile import and exit share the original serial SQLite owner.
    /// Revoke the old MainActor completion slots before the synchronous queue
    /// barrier, so an older pending snapshot cannot overwrite the imported one.
    private func persistWallpaperIndexNow(_ snapshot: [VideoWallpaper]) throws {
        guard didFinishInitialIndexLoad else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: String(localized: "The library is still loading. Save the full index after loading finishes.")])
        }
        wallpapersAutoSaveWorkItem?.cancel()
        wallpapersAutoSaveWorkItem = nil
        // 最新值排在已提交事务之后；退出不能等回主队列的旧 completion。
        wallpaperIndexSaveRevision &+= 1
        pendingWallpaperIndexSave = nil
        wallpaperIndexSaveInFlight = nil
        try wallpaperIndexStore.saveWallpapers(snapshot)
        applyWallpaperIndexSaveResult(.success(()), snapshot: snapshot)
    }

    func reset() {
        wallpapersAutoSaveWorkItem?.cancel()
        wallpapersAutoSaveWorkItem = nil
        wallpaperIndexSaveEpoch &+= 1
        invalidateInitialIndexLoad()
        didFinishInitialIndexLoad = true
        pendingWallpaperIndexSave = nil
        // Keep an in-flight writer's slot until its earlier transaction returns.
        wallpapers.removeAll()
        wallpaperIndexStore.resetStore()
    }

    nonisolated struct ImportedAssetMetadataUpdate: Sendable {
        let path: String
        let size: Int64
        let duration: Int?
        let resolution: String?
    }

    func applyImportedAssetMetadataUpdates(_ updates: [ImportedAssetMetadataUpdate], notify: (String) -> Void) {
        guard !updates.isEmpty else { return }
        // 按需解析尚未扫描的主库前缀：小批次首项命中不必扫整库，整批最多扫描一次。
        // 同路径只登记首项，保留旧 firstIndex 的匹配语义。
        var indexByPath: [String: Int] = [:]
        indexByPath.reserveCapacity(min(wallpapers.count, updates.count))
        var nextUnindexedIndex = 0

        var updatedWallpapers = wallpapers
        var matchedUpdates: [(path: String, index: Int)] = []
        matchedUpdates.reserveCapacity(updates.count)
        for update in updates {
            let normalized = normalizedPath(update.path)
            while indexByPath[normalized] == nil, nextUnindexedIndex < wallpapers.count {
                let index = nextUnindexedIndex
                nextUnindexedIndex += 1
                let candidate = normalizedPath(wallpapers[index].path)
                if indexByPath[candidate] == nil { indexByPath[candidate] = index }
            }
            guard let index = indexByPath[normalized] else { continue }
            updatedWallpapers[index].fileSize = update.size
            updatedWallpapers[index].duration = update.duration
            updatedWallpapers[index].resolution = update.resolution
            matchedUpdates.append((update.path, index))
        }
        // 仅比较命中行的最终状态；重复更新最终没有变化时也不发布整库。
        if matchedUpdates.contains(where: { updatedWallpapers[$0.index] != wallpapers[$0.index] }) {
            wallpapers = updatedWallpapers
        }
        // 保留每条匹配更新的通知及顺序，包括字段未变化的匹配项。
        for update in matchedUpdates {
            notify(update.path)
        }
    }

    func updateAssetPaths(for normalized: String, thumbnailPath: String?, staticFramePath: String?) {
        if let index = wallpapers.firstIndex(where: { normalizedPath($0.path) == normalized }) {
            var wallpaper = wallpapers[index]
            if Self.applyAssetPaths(
                to: &wallpaper,
                thumbnailPath: thumbnailPath,
                staticFramePath: staticFramePath
            ) {
                wallpapers[index] = wallpaper
            }
        }
    }

    static func applyAssetPaths(
        to wallpaper: inout VideoWallpaper,
        thumbnailPath: String?,
        staticFramePath: String?
    ) -> Bool {
        var didChange = false
        if let thumbnailPath, wallpaper.thumbnailPath != thumbnailPath {
            wallpaper.thumbnailPath = thumbnailPath
            didChange = true
        }
        if let staticFramePath, wallpaper.staticFramePath != staticFramePath {
            wallpaper.staticFramePath = staticFramePath
            didChange = true
        }
        return didChange
    }
}
