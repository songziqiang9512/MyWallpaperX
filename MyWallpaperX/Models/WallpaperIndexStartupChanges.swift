import Foundation

/// Recovery for an index whose complete SQLite baseline has not been read yet.
/// Batches coalesce derived updates by path; user-wide operations retain order.
nonisolated struct WallpaperIndexStartupChanges: Codable {
    enum Field: String, Codable, Hashable {
        case title, favorite, lastUsed, thumbnail, staticFrame, fileSize, duration, resolution, firstIndexedAt
    }
    struct Change: Codable {
        var wallpaper: VideoWallpaper?
        var fields: Set<Field> = []
        var tags: [String: Bool] = [:]
        var insertsIfMissing = false
        var replacesExisting = false
    }
    struct Batch: Codable {
        var order: [String] = []
        var changes: [String: Change] = [:]

        mutating func record(path: String, old: VideoWallpaper?, new: VideoWallpaper?,
                             fields explicit: Set<Field> = [], tags explicitTags: [String: Bool] = [:]) {
            let previous = changes[path]
            if previous == nil { order.append(path) }
            else if previous?.wallpaper == nil, new != nil {
                order.removeAll { $0 == path }
                order.append(path)
            }
            guard let new else {
                changes[path] = Change(wallpaper: nil)
                return
            }
            var change = previous ?? Change(wallpaper: new)
            if change.wallpaper == nil { change = Change(wallpaper: new, replacesExisting: true) }
            change.wallpaper = new
            change.fields.formUnion(explicit)
            change.tags.merge(explicitTags) { _, latest in latest }
            if let old {
                if old.title != new.title { change.fields.insert(.title) }
                if old.isFavorite != new.isFavorite { change.fields.insert(.favorite) }
                if old.lastUsed != new.lastUsed { change.fields.insert(.lastUsed) }
                if old.firstIndexedAt != new.firstIndexedAt { change.fields.insert(.firstIndexedAt) }
                if old.thumbnailPath != new.thumbnailPath { change.fields.insert(.thumbnail) }
                if old.staticFramePath != new.staticFramePath { change.fields.insert(.staticFrame) }
                if old.fileSize != new.fileSize { change.fields.insert(.fileSize) }
                if old.duration != new.duration { change.fields.insert(.duration) }
                if old.resolution != new.resolution { change.fields.insert(.resolution) }
                if old.tags != new.tags {
                    for tag in old.tags where !new.tags.contains(tag) { change.tags[tag] = false }
                    for tag in new.tags where !old.tags.contains(tag) { change.tags[tag] = true }
                }
            }
            change.insertsIfMissing = change.insertsIfMissing || old == nil
                || !change.fields.isDisjoint(with: [.title, .favorite, .lastUsed]) || !change.tags.isEmpty
            changes[path] = change
        }
    }
    enum Step: Codable {
        case changes(Batch)
        case renameTag(String, String)
        case removeTag(String)
        case clearPreviews
    }
    var version = 1
    var steps: [Step] = []
    var isEmpty: Bool { steps.isEmpty }

    func isValid(normalize: (String) -> String) -> Bool {
        guard version == 1 else { return false }
        for step in steps {
            if case .changes(let batch) = step {
                let paths = Set(batch.order)
                guard paths.count == batch.order.count, paths == Set(batch.changes.keys) else { return false }
                for (path, change) in batch.changes {
                    guard !path.isEmpty, normalize(path) == path else { return false }
                    if let wallpaper = change.wallpaper, normalize(wallpaper.path) != path { return false }
                }
            }
        }
        return true
    }

    func contains(_ path: String) -> Bool {
        steps.contains { if case .changes(let batch) = $0 { return batch.changes[path] != nil }; return false }
    }

    var removedPaths: Set<String> {
        var paths = Set<String>()
        for step in steps {
            if case .changes(let batch) = step {
                for (path, change) in batch.changes {
                    if change.wallpaper == nil { paths.insert(path) } else { paths.remove(path) }
                }
            }
        }
        return paths
    }

    /// Take ownership of the tail before writing multiple row changes.
    /// Global steps remain boundaries; the persisted representation is unchanged.
    mutating func recordBatch(_ update: (inout Batch) -> Void) {
        var batch = Batch()
        let hadBatch: Bool
        if case .changes(let last)? = steps.last {
            batch = last
            steps.removeLast()
            hadBatch = true
        } else { hadBatch = false }
        update(&batch)
        if hadBatch || !batch.order.isEmpty { steps.append(.changes(batch)) }
    }

    mutating func record(path: String, old: VideoWallpaper?, new: VideoWallpaper?,
                         fields: Set<Field> = [], tags: [String: Bool] = [:]) {
        recordBatch { $0.record(path: path, old: old, new: new, fields: fields, tags: tags) }
    }

    func merged(with baseline: [VideoWallpaper], materializePatches: Bool = false,
                normalize: (String) -> String) -> [VideoWallpaper] {
        guard !isEmpty else { return baseline }
        // A symlink can be retargeted after import. Use its resolved path to match
        // a pending change, never as the identity of already indexed rows.
        var rows = baseline
        var retired: [Bool] = []
        var retiredCount = 0
        var firstIndex: [String: Int] = [:]
        if !baseline.isEmpty {
            var pending = Set<String>()
            for case .changes(let batch) in steps { pending.formUnion(batch.order) }
            for index in baseline.indices {
                guard !pending.isEmpty else { break }
                let path = normalize(baseline[index].path)
                if pending.remove(path) != nil { firstIndex[path] = index }
            }
        }
        for step in steps {
            switch step {
            case .changes(let batch):
                for path in batch.order {
                    guard let change = batch.changes[path] else { continue }
                    if change.wallpaper == nil || change.replacesExisting {
                        if let index = firstIndex.removeValue(forKey: path) {
                            if retired.isEmpty { retired = Array(repeating: false, count: rows.count) }
                            retired[index] = true
                            retiredCount += 1
                        }
                    }
                    guard let incoming = change.wallpaper else { continue }
                    guard let index = firstIndex[path] else {
                        if change.insertsIfMissing || materializePatches {
                            firstIndex[path] = rows.count
                            rows.append(incoming)
                            if !retired.isEmpty { retired.append(false) }
                        }
                        continue
                    }
                    let existing = rows[index]
                    var tags = existing.tags
                    if !change.tags.isEmpty {
                        tags = tags.filter { change.tags[$0] != false }
                        for tag in incoming.tags where change.tags[tag] == true && !tags.contains(tag) { tags.append(tag) }
                    }
                    rows[index] = VideoWallpaper(
                        id: existing.id, title: change.fields.contains(.title) ? incoming.title : existing.title,
                        path: existing.path,
                        thumbnailPath: change.fields.contains(.thumbnail) ? incoming.thumbnailPath ?? existing.thumbnailPath : existing.thumbnailPath,
                        staticFramePath: change.fields.contains(.staticFrame) ? incoming.staticFramePath ?? existing.staticFramePath : existing.staticFramePath,
                        isFavorite: change.fields.contains(.favorite) ? incoming.isFavorite : existing.isFavorite,
                        lastUsed: change.fields.contains(.lastUsed) ? incoming.lastUsed : existing.lastUsed,
                        tags: tags,
                        fileSize: change.fields.contains(.fileSize) ? incoming.fileSize ?? existing.fileSize : existing.fileSize,
                        duration: change.fields.contains(.duration) ? incoming.duration ?? existing.duration : existing.duration,
                        resolution: change.fields.contains(.resolution) ? incoming.resolution ?? existing.resolution : existing.resolution,
                        // An early import can discover a path before the SQL
                        // baseline. Its new admission clock must not turn an
                        // already indexed legacy record into a new import.
                        firstIndexedAt: existing.firstIndexedAt ?? (change.fields.contains(.firstIndexedAt) ? incoming.firstIndexedAt : nil)
                    )
                }
            case .renameTag(let old, let new):
                for index in rows.indices where (retired.isEmpty || !retired[index]) && rows[index].tags.contains(old) {
                    rows[index].tags.removeAll { $0 == old }
                    if !rows[index].tags.contains(new) { rows[index].tags.append(new) }
                }
            case .removeTag(let tag):
                for index in rows.indices where retired.isEmpty || !retired[index] { rows[index].tags.removeAll { $0 == tag } }
            case .clearPreviews:
                for index in rows.indices where retired.isEmpty || !retired[index] { rows[index].staticFramePath = nil }
            }
        }
        guard !retired.isEmpty else { return rows }
        // Retired positions have no remaining path owner and never publish.
        var live: [VideoWallpaper] = []
        live.reserveCapacity(rows.count - retiredCount)
        for index in rows.indices where !retired[index] { live.append(rows[index]) }
        return live
    }
}
