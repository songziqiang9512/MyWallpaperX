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
    private var initialMetadataTask: Task<Void, Never>?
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
            scheduleInitialMetadata(wallpapers)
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
        // Resolve each row once for this publication only. Keep removal order
        // and compare every incoming alias against the first previous owner.
        let oldPaths = old.map { normalizedPath($0.path) }
        let newPaths = new.map { normalizedPath($0.path) }
        let retained = Set(newPaths)
        var previous: [String: Int] = [:]
        initialIndexChanges.recordBatch { batch in
            for (index, path) in oldPaths.enumerated() {
                if !retained.contains(path) {
                    batch.record(path: path, old: old[index], new: nil)
                } else if previous[path] == nil {
                    previous[path] = index
                }
            }
            for (index, path) in newPaths.enumerated() {
                let existing = previous[path].map { old[$0] }
                if existing != new[index] {
                    batch.record(path: path, old: existing, new: new[index])
                }
            }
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
        scheduleInitialMetadata(merged)
        return needsSave
    }

    private func scheduleInitialMetadata(_ rows: [VideoWallpaper]) {
        func needsMetadata(_ index: Int) -> Bool {
            rows[index].fileSize == nil || rows[index].duration == nil || rows[index].resolution == nil
        }
        var count = 0
        for index in rows.indices where needsMetadata(index) { count += 1 }
        // Share the snapshot when all rows need work; otherwise copy just the missing rows.
        var missing: [VideoWallpaper] = []
        if count == rows.count {
            missing = rows
        } else if count > 0 {
            missing.reserveCapacity(count)
            for index in rows.indices where needsMetadata(index) {
                missing.append(rows[index])
            }
        }
        guard !missing.isEmpty else { return }
        initialMetadataTask = Task(priority: .utility) { [weak self, missing] in
            let (sizes, media) = await Self.initialFileSizes(missing)
            guard !Task.isCancelled else { return }
            self?.applyInitialMetadata(sizes)
            if !media.isEmpty {
                let updates = await Self.readInitialMetadata(media)
                guard !Task.isCancelled else { return }
                self?.applyInitialMetadata(updates)
            }
            self?.initialMetadataTask = nil
        }
    }

    private func applyInitialMetadata(_ updates: [(RowKey, Metadata)]) {
        guard !updates.isEmpty else { return }
        // One late receipt only needs the first current row with the same ID and path.
        let single = updates.count == 1 ? updates[0] : nil
        var wanted = single == nil ? Dictionary(updates, uniquingKeysWith: { first, _ in first }) : [:]
        var rows = wallpapers
        var changed = false
        for i in rows.indices {
            let update: Metadata
            if let single {
                guard RowKey(rows[i]) == single.0 else { continue }
                update = single.1
            } else {
                guard let receipt = wanted.removeValue(forKey: RowKey(rows[i])) else { continue }
                update = receipt
            }
            var row = rows[i]
            if row.fileSize == nil { row.fileSize = update.size }
            if row.duration == nil { row.duration = update.duration }
            if row.resolution == nil { row.resolution = update.resolution }
            if row != rows[i] {
                rows[i] = row
                changed = true
            }
            if wanted.isEmpty { break }
        }
        if changed { wallpapers = rows }
    }

    private func clearInitialIndexRecoveryAfterSave() {
        defaults.removeObject(forKey: initialIndexChangesKey)
        initialIndexChanges = WallpaperIndexStartupChanges()
    }

    private func invalidateInitialIndexLoad() {
        initialMetadataTask?.cancel()
        initialMetadataTask = nil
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
        var lookup = VideoLibraryPathLookup(wallpapers)
        var changed: [Int: ImportedAssetMetadataUpdate] = [:]
        var matchedPaths: [String] = []
        for update in updates {
            guard let index = lookup.firstIndex(for: normalizedPath(update.path), normalize: normalizedPath) else { continue }
            matchedPaths.append(update.path)
            let original = wallpapers[index]
            if original.fileSize == update.size, original.duration == update.duration,
               original.resolution == update.resolution {
                // The last receipt for this row may restore all original fields.
                changed.removeValue(forKey: index)
            } else {
                changed[index] = update
            }
        }
        if !changed.isEmpty {
            var rows = wallpapers
            for (index, update) in changed {
                rows[index].fileSize = update.size
                rows[index].duration = update.duration
                rows[index].resolution = update.resolution
            }
            wallpapers = rows
        }
        // Notify each matching raw path in receipt order, even on a no-op.
        for path in matchedPaths { notify(path) }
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
