import Foundation

/// Seeded property checks for the pure grid prefetch planner. Full-regression
/// only: no AppKit, no cache, no network, no fixture IO.
@main struct GridThumbnailPrefetchDemandProperties {
    static func main() {
        var random = GridPrefetchSeededRandom(seed: 0x5EED_2026)
        var outOfBounds = 0
        var duplicates = 0
        var overLimit = 0
        var insideVisible = 0
        var emptyVisibleDemand = 0
        var zeroLimitDemand = 0
        var directionMismatch = 0
        for _ in 0..<2000 {
            let count = random.int(80)
            let limit = random.int(12)
            let direction = random.int(2) == 0 ? 1 : -1
            let visibleCount = count == 0 ? 0 : random.int(min(8, count) + 1)
            var visible: [Int] = []
            if visibleCount > 0 {
                let start = random.int(count - visibleCount + 1)
                visible = Array(start..<(start + visibleCount))
            }
            let predicted = (0..<count).filter { _ in random.int(6) == 0 }
            let result = GridThumbnailPrefetchDemand.indices(
                visibleIndices: visible, predictedIndices: predicted,
                itemCount: count, neighborLimit: limit, direction: direction)
            if result.contains(where: { $0 < 0 || $0 >= count }) { outOfBounds += 1 }
            if Set(result).count != result.count { duplicates += 1 }
            if result.count > limit { overLimit += 1 }
            if let first = visible.min(), let last = visible.max(),
               result.contains(where: { $0 >= first && $0 <= last }) { insideVisible += 1 }
            if visible.isEmpty && !result.isEmpty { emptyVisibleDemand += 1 }
            if limit == 0 && !result.isEmpty { zeroLimitDemand += 1 }
            if let first = result.first, direction > 0, limit > 0,
               let lastVisible = visible.max(), lastVisible < count - 1,
               first != lastVisible + 1 { directionMismatch += 1 }
        }
        let reverse = GridThumbnailPrefetchDemand.indices(visibleIndices: [11, 10, 10, -1, 50],
            predictedIndices: [19, 21, 19, 17, 8, 9, 17, -1, 31], itemCount: 30, neighborLimit: 7, direction: -1, forwardBias: 2)
        let overBudget = GridThumbnailPrefetchDemand.indices(visibleIndices: [10, 11],
            predictedIndices: Array(20...25), itemCount: 30, neighborLimit: 7, direction: 1, forwardBias: 2)
        let checks = [
            "reverseLandingDeduplicatesInTravelOrder": reverse == [9, 8, 17, 19, 21, 12, 7],
            "oneUnfundedLandingItemRestoresAllNeighbors": overBudget == [12, 13, 9, 14, 15, 8, 16],
            "prefetchIndicesStayInBounds": outOfBounds == 0,
            "prefetchIndicesAreUnique": duplicates == 0,
            "prefetchIndicesRespectLimit": overLimit == 0,
            "prefetchIndicesSkipVisibleRange": insideVisible == 0,
            "emptyVisibleHasNoDemand": emptyVisibleDemand == 0,
            "zeroLimitHasNoDemand": zeroLimitDemand == 0,
            "forwardTravelPrefersNextIndices": directionMismatch == 0,
        ]
        print(String(data: try! JSONEncoder().encode(checks), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }
}

private struct GridPrefetchSeededRandom {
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
