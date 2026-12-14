import Foundation

/// Seeded checks for the opaque wallpaper identity contract. References are
/// persisted, compared and hashed across caches, so equality, hashing and the
/// storage key must agree exactly.
@main struct WallpaperReferenceProperties {
    static func main() {
        var random = ReferenceSeededRandom(seed: 0x5EED_2030)
        let providers = WallpaperProvider.allCases
        var equalityBreaks = 0
        var hashBreaks = 0
        var storageBreaks = 0
        var malformedAccepted = 0
        for _ in 0..<500 {
            let provider = providers[random.int(providers.count)]
            let identifier = "id-\(random.int(40))"
            let reference = WallpaperReference(provider: provider, sourceID: identifier)
            let same = WallpaperReference(provider: provider, sourceID: identifier)
            if reference != same { equalityBreaks += 1 }
            let other = WallpaperReference(
                provider: providers[random.int(providers.count)],
                sourceID: "id-\(random.int(40))"
            )
            let expected = reference.provider == other.provider
                && reference.sourceID.utf8.elementsEqual(other.sourceID.utf8)
            if (reference == other) != expected { equalityBreaks += 1 }
            if reference == other, reference.hashValue != other.hashValue { hashBreaks += 1 }
            if WallpaperReference(storageKey: reference.storageKey) != reference { storageBreaks += 1 }
        }
        let prefix = String(repeating: "图像/", count: 128)
        let opaque = ["", "a", "a\0b", "a\0c", "01", "1", "é", "e\u{301}", "👩🏽‍💻", "👩‍💻",
                      prefix + "01", prefix + "02", NSString(string: prefix + "01") as String]
        for id in opaque {
            let reference = WallpaperReference(provider: .staticImageLibrary, sourceID: id)
            for candidate in opaque {
                let expected = id.utf8.elementsEqual(candidate.utf8)
                let other = WallpaperReference(provider: .staticImageLibrary, sourceID: candidate)
                if reference.matchesSourceID(candidate) != expected || (reference == other) != expected { equalityBreaks += 1 }
                if expected, reference.hashValue != other.hashValue { hashBreaks += 1 }
            }
        }
        let sources = Array((opaque + opaque).enumerated())
        var lookupBreaks = 0
        for id in opaque + ["missing", "a\0", prefix + "03"] {
            let reference = WallpaperReference(provider: .videoLibrary, sourceID: id)
            for rows in [sources, Array(sources.reversed()), []] {
                let expected = rows.first { $0.element.utf8.elementsEqual(id.utf8) }
                var inspected = 0
                let matched = reference.firstMatchingSource(in: rows) { row in
                    inspected += 1
                    return row.element
                }
                let expectedCount = rows.firstIndex { $0.element.utf8.elementsEqual(id.utf8) }.map { $0 + 1 } ?? rows.count
                if matched?.offset != expected?.offset || inspected != expectedCount { lookupBreaks += 1 }
            }
        }
        let emptyID = WallpaperReference(provider: .videoLibrary, sourceID: "")
        if WallpaperReference(storageKey: emptyID.storageKey) != nil { malformedAccepted += 1 }
        let encoded = Data("x".utf8).base64EncodedString()
        for malformed in ["", "videoLibrary", "videoLibrary:", "videoLibrary:!!!", "unknown:\(encoded)",
                          "videoLibrary:\(encoded)extra"] {
            if WallpaperReference(storageKey: malformed) != nil { malformedAccepted += 1 }
        }
        var searchBreaks = 0
        if WallpaperProvider.workshopItemIDSearchID(from: "123456") != "123456" { searchBreaks += 1 }
        if WallpaperProvider.workshopItemIDSearchID(from: "12345") != nil { searchBreaks += 1 }
        if WallpaperProvider.workshopItemIDSearchID(from: "") != nil { searchBreaks += 1 }
        if WallpaperProvider.workshopItemIDSearchID(
            from: "https://steamcommunity.com/sharedfiles/filedetails/?id=1234567"
        ) != "1234567" { searchBreaks += 1 }
        if WallpaperProvider.workshopItemIDSearchID(from: "abc id=123456 xyz") != "123456" { searchBreaks += 1 }
        let checks = [
            "referenceEqualityFollowsProviderAndBytes": equalityBreaks == 0,
            "lookupStopsAtFirstExactSourceInCurrentOrder": lookupBreaks == 0,
            "referenceHashAgreesWithEquality": hashBreaks == 0,
            "referenceStorageKeyRoundTrips": storageBreaks == 0,
            "referenceStorageRejectsEmptyOrMalformed": malformedAccepted == 0,
            "workshopSearchAcceptsOnlyExactIDs": searchBreaks == 0,
        ]
        print(String(data: try! JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }
}

private struct ReferenceSeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func int(_ bound: Int) -> Int {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        value ^= value >> 31
        return Int(value % UInt64(bound))
    }
}
