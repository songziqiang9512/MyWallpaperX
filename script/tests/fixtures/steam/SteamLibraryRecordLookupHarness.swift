import Foundation

#if os(Linux)
extension String {
    nonisolated init(localized: String) { self = localized }
    nonisolated init(localized: String, defaultValue: String, comment: String) { self = defaultValue }
}
#endif

/// Real owner index and record value, with only the unrelated JobStore publication omitted.
final class SteamWorkshopService {
    func refreshDownloadIntentProjection() {}
    var fallbacks = 0
    var covered: Int { indexedDownloadCount }
    // WORKSHOP_LOOKUP_OWNER
}

/// Execute the mixed card's real source switch; only non-Steam providers are inert leaves.
final class MixedCard {
    private enum Source {
        case video(Other), image(Other), steam(SteamWorkshopDownloadRecord), pixabay(Other), onlineImage(Other), missing
    }
    private struct Other { let id: String }
    private struct Local { var wallpapers: [Other] = [] }
    private struct Downloaded { func entry(id: Int) -> Other? { nil } }
    private struct Pixabay { let downloadedContent = Downloaded() }
    private struct OnlineImageLibrary {
        static let shared = Self()
        func record(for reference: WallpaperReference) -> Other? { nil }
    }
    private let manager = Local()
    private let images = Local()
    private let steam: SteamWorkshopService
    private let pixabay = Pixabay()
    init(_ steam: SteamWorkshopService) { self.steam = steam }
    // MIXED_CARD_LOOKUP
    func installedRecord(_ id: String) -> SteamWorkshopDownloadRecord? {
        if case let .steam(record) = resolveSource(.init(provider: .steamWorkshop, sourceID: id)) { return record }
        return nil
    }
}

@main enum SteamLibraryRecordLookupChecks {
    static func main() {
        func row(_ id: String, _ title: String, _ status: SteamWorkshopDownloadRecord.Status = .ready,
                 _ account: String = "account") -> SteamWorkshopDownloadRecord {
            .transientIntent(id: id, title: title, status: status, account: account,
                             folderURL: URL(fileURLWithPath: "/isolated"), updatedAt: .distantPast,
                             sizeText: "", browserItem: nil)
        }
        let owner = SteamWorkshopService()
        let mixed = MixedCard(owner)
        let ordinary = (0..<200).map { row("row-\($0)", "num-\($0)") }
        let composed = "é", decomposed = "e\u{301}"
        let targeted = ["row-190", "row-191", "short", composed, decomposed, "00123", "123", "a\0b", "ab", "not-present"]
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
            checks += 1
        }
        func get(_ id: String) -> SteamWorkshopDownloadRecord? {
            mixed.installedRecord(id)
        }
        func compare(_ target: String) -> Bool {
            get(target) == owner.downloads.first { $0.id.utf8.elementsEqual(target.utf8) }
        }
        owner.downloads = [row("short", "short")]
        check(get("short")?.title == "short", "short source hit")
        check(get("missing") == nil && owner.covered == 0, "short miss must not incidentally build positions")
        owner.downloads = ordinary + [row(composed, "composed first"), row(decomposed, "decomposed"),
            row(composed, "duplicate"), row("00123", "leading"), row("123", "number"),
            row("a\0b", "nul"), row("ab", "plain"), row("tied", "intent", .queued, "old"), row("tied", "ready")]
        for target in targeted { check(compare(target), "cold differs from the first exact record for \(target)") }
        check(owner.covered == 0, "library reads don't create a prefix")
        _ = owner.gridDownloadRecord(for: "row-100", prefetch: true)
        check(owner.covered == 101, "short native prefix")
        let short = owner.fallbacks
        check(get("row-4")?.title == "num-4" && owner.fallbacks == short + 1, "short prefix retains native scan")
        _ = owner.gridDownloadRecord(for: "row-190", prefetch: true)
        let covered = owner.covered
        let warm = owner.fallbacks
        check(get("row-190")?.title == "num-190", "borrowed actual row position")
        let warmFallback = owner.fallbacks - warm
        check(get("row-191")?.title == "num-191" && owner.fallbacks == warm + warmFallback + 1, "outside prefix falls back")
        check(owner.covered == covered, "no borrowed read extends prefix")
        _ = owner.gridDownloadRecord(for: "not-present", prefetch: true)
        check(owner.covered == owner.downloads.count, "complete source index")
        check(get(composed)?.title == "composed first" && get(decomposed)?.title == "decomposed", "canonical-equivalent IDs remain distinct")
        for target in ["00123", "123", "a\0b", "ab", "not-present"] {
            check(compare(target), "fully warmed differs from exact byte input")
        }
        check(get("tied")?.status == .queued && get("tied")?.intentAccountSteamID == "old", "no new account or readiness check")
        owner.downloads.reverse()
        check(owner.covered == 0 && get(composed)?.title == "duplicate", "reorder revokes positions and selects new first")
        check(get("tied")?.status == .ready, "current first record beats earlier pending")
        owner.downloads.removeAll { $0.id.utf8.elementsEqual("tied".utf8) }
        check(get("tied") == nil && owner.covered == 0, "remove revokes old record")
        owner.downloads.append(row("tied", "new", .downloading, "new-account"))
        check(get("tied")?.intentAccountSteamID == "new-account", "new publication wins after a miss")
        owner.downloads.removeAll()
        check(owner.covered == 0 && get(composed) == nil, "clear source")
        check(owner.covered == 0 && get("tied") == nil, "cold empty lookup")
        owner.downloads = ordinary
        _ = owner.gridDownloadRecord(for: "row-126", prefetch: true)
        let beforeBoundary = owner.fallbacks
        check(owner.covered == 127, "ends just short of the reuse threshold")
        check(get("row-126")?.title == "num-126" && owner.fallbacks == beforeBoundary + 1, "127 still scans")
        _ = owner.gridDownloadRecord(for: "row-127", prefetch: true)
        let atBoundary = owner.fallbacks
        check(owner.covered == 128, "first eligible prefix")
        check(get("row-127")?.title == "num-127" && owner.fallbacks == atBoundary + warmFallback, "128 uses the eligible prefix")
        _ = owner.gridDownloadRecord(for: "row-199", prefetch: true)
        let beforeMiss = owner.fallbacks
        check(get("never-present") == nil && owner.fallbacks == beforeMiss + 1
            && owner.covered == ordinary.count, "warm miss neither builds nor replaces a prefix")
        print("checks=\(checks) positive warmFallback=\(warmFallback)")
    }
}
