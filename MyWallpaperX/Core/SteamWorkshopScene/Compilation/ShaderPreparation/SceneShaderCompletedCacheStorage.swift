import Foundation

/// Completed, reconstructible values only. The original cache owner supplies
/// synchronization, typed cost, in-flight work and the retained-value policy.
nonisolated struct SceneShaderCompletedCacheStorage<Key: Hashable, Value> {
    nonisolated private struct Entry {
        let value: Value
        let cost: Int
        var lastAccess: UInt64
    }

    let maximumBytes: Int
    let maximumEntries: Int
    private var entries: [Key: Entry] = [:]
    private var access: UInt64 = 0
    private(set) var retainedBytes = 0
    var count: Int { entries.count }

    init(maximumBytes: Int, maximumEntries: Int) {
        self.maximumBytes = max(0, maximumBytes)
        self.maximumEntries = max(0, maximumEntries)
    }

    mutating func value(for key: Key) -> Value? {
        guard var entry = entries[key] else { return nil }
        access &+= 1
        entry.lastAccess = access
        entries[key] = entry
        return entry.value
    }

    /// Admission failure never rejects the caller's newly completed result.
    /// Oversized values also do not evict unrelated useful completed entries.
    @discardableResult
    mutating func insert(_ value: Value, for key: Key, cost: Int) -> Bool {
        if let previous = entries.removeValue(forKey: key) {
            retainedBytes -= previous.cost
        }
        guard maximumEntries > 0, cost >= 0, cost <= maximumBytes else { return false }
        if entries.count >= maximumEntries || cost > maximumBytes - retainedBytes {
            // When one victim is enough, find it without
            // materializing and sorting every key under the owner lock.
            if let victim = entries.min(by: { $0.value.lastAccess < $1.value.lastAccess }),
               cost <= maximumBytes - retainedBytes + victim.value.cost {
                entries.removeValue(forKey: victim.key)
                retainedBytes -= victim.value.cost
            } else {
                for (victim, entry) in entries.sorted(by: { $0.value.lastAccess < $1.value.lastAccess }) {
                    entries.removeValue(forKey: victim)
                    retainedBytes -= entry.cost
                    if cost <= maximumBytes - retainedBytes { break }
                }
            }
        }
        access &+= 1
        entries[key] = .init(value: value, cost: cost, lastAccess: access)
        retainedBytes += cost
        return true
    }
}

nonisolated enum SceneShaderCacheDiskRetention {
    /// Frontend and preparation historically count all nonhidden entries in
    /// their private directories, and treat unavailable dates as oldest.
    static func prune(_ directory: URL, retainedEntryLimit: Int) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ), files.count > retainedEntryLimit else { return }
        let ordered = files.map { url -> (URL, Date) in
            do {
                let modification = try url.resourceValues(forKeys: keys).contentModificationDate
                return (url, modification ?? .distantPast)
            } catch {
                // A vanished or unreadable cache entry is still a prune
                // candidate, not a reason to keep it or abort cache writes.
                return (url, .distantPast)
            }
        }.sorted { $0.1 > $1.1 }
        for (url, _) in ordered.dropFirst(retainedEntryLimit) {
            try? manager.removeItem(at: url)
        }
    }
}

/// Protected by the original owner's NSCondition. Waiters retain this one
/// operation's result even if completed-cache admission fails or is evicted.
nonisolated final class SceneShaderCacheFlight<Value> {
    var result: Value?
    var waiters = 0
}

/// Explicit payload accounting with conservative per-field/container margins.
/// This weights cache ownership, including COW values shared with consumers;
/// it is not a heap/RSS measurement. Call only at completed publication.
nonisolated struct SceneShaderCacheCost {
    private(set) var bytes = 256 // cache entry, key/value boxes and LRU metadata

    mutating func add(_ amount: Int) {
        let (next, overflow) = bytes.addingReportingOverflow(amount)
        bytes = overflow || amount < 0 ? Int.max : next
    }

    mutating func string(_ value: String?) {
        guard let value else { return }
        add(64)
        add(value.utf8.count)
    }

    mutating func strings(_ values: some Sequence<String>) {
        add(64)
        for value in values { string(value) }
    }

    mutating func slots(_ count: Int) {
        let (payload, overflow) = count.multipliedReportingOverflow(by: 16)
        add(64)
        add(overflow ? Int.max : payload)
    }
}

nonisolated struct SceneShaderCompletedCacheSnapshot {
    let completedEntries: Int
    let retainedBytes: Int
    let inFlightOperations: Int
    let waitingCallers: Int
}
