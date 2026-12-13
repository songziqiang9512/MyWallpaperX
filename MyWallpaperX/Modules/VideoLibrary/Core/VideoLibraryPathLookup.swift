/// Resolve a snapshot only up to the first matching row. Never retain the
/// lookup across a callback that can replace rows or retarget an alias.
nonisolated struct VideoLibraryPathLookup {
    private let rows: [VideoWallpaper]
    private var firstByPath: [String: Int] = [:]
    private var next = 0

    init(_ rows: [VideoWallpaper]) {
        self.rows = rows
    }

    mutating func firstIndex(for path: String, normalize: (String) -> String) -> Int? {
        if let match = firstByPath[path] { return match }
        while next < rows.count {
            let index = next
            next += 1
            let candidate = normalize(rows[index].path)
            if firstByPath[candidate] == nil { firstByPath[candidate] = index }
            if candidate == path { return index }
        }
        return nil
    }
}
