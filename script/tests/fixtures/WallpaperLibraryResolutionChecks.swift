import Foundation

nonisolated func verifyDimensionQueryReuse(_ relations: UserCollectionsSnapshot) throws -> [String: Bool] {
    let labels: [String?] = ["3840 x 2160", "1920×1080", "2560X1440", nil, "1920xxx1080"]
    func card(_ offset: Int, label: String?) -> WallpaperContentItem {
        let reference = WallpaperReference(provider: .steamWorkshop, sourceID: String(offset))
        return .init(reference: reference, providerReference: reference, locator: .init(), title: "Fixture",
                     kind: .video, publishedAvailability: .available, capabilities: [.play], metadata: .init(resolutionText: label),
                     acquisition: .idle, update: .idle, aliases: [])
    }
    let rows = (0..<640).map { card($0, label: labels[$0 % labels.count]) }
    var result: [String: Bool] = [:]
    var start = WallpaperLibraryQuery.resolutionParses
    let first = try WallpaperLibraryQuery.project(page: .downloads, state: .init(resolutions: [.uhd4k, .fhd], sort: .sourceOrder),
        catalog: .init(downloads: rows), relationships: relations)
    result["download-resolution-filter-parses-each-repeated-nonempty-label-once"] =
        first.unfilteredCount == 640 && first.items == rows.enumerated().filter { $0.offset % labels.count < 2 }.map(\.element)
        && WallpaperLibraryQuery.resolutionParses - start == 4

    // Every query gets a fresh acceptance decision, including after a
    // facet switch, a cap with more than 16 spellings, and oversized labels.
    start = WallpaperLibraryQuery.resolutionParses
    let next = try WallpaperLibraryQuery.project(page: .downloads, state: .init(resolutions: [.unknown, .qhd], sort: .sourceOrder),
        catalog: .init(downloads: rows), relationships: relations)
    result["download-resolution-switch-never-reuses-previous-facet-acceptance"] =
        next.unfilteredCount == 640 && next.items == rows.enumerated().filter { $0.offset % labels.count >= 2 }.map(\.element)
        && WallpaperLibraryQuery.resolutionParses - start == 4
    let many = (0..<60).map { i in
        let label = i % 3 == 0 ? String(repeating: " ", count: 64) + "1920 x 1080\t" : "\(720 + i) × 480"
        return card(i, label: label)
    }
    let range = try WallpaperLibraryQuery.project(page: .downloads, state: .init(resolutions: [.fhd], sort: .sourceOrder),
        catalog: .init(downloads: many), relationships: relations)
    result["resolution-cap-and-long-labels-do-not-change-accepted-format"] =
        range.unfilteredCount == 60 && range.items == many.enumerated().filter { $0.offset % 3 == 0 }.map(\.element)
    return result
}
