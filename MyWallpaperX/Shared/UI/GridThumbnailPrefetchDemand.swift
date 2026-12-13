import Foundation

/// Bounded nearby demand plus the next native layout viewport, ordered for travel.
/// Visible consumers serve the viewport; equal scores favor travel direction.
nonisolated enum GridThumbnailPrefetchDemand {
    static func indices(visibleIndices: [Int], predictedIndices: [Int] = [], itemCount: Int, neighborLimit: Int, direction: Int,
                        forwardBias: Int = 1) -> [Int] {
        guard itemCount > 0, neighborLimit > 0 else { return [] }
        var first = itemCount, last = -1
        for index in visibleIndices where (0..<itemCount).contains(index) {
            first = min(first, index)
            last = max(last, index)
        }
        guard last >= 0 else { return [] }
        let span = last - first + 1
        let limit = min(neighborLimit, itemCount - span)
        var result: [Int] = []
        result.reserveCapacity(limit)
        var before = first - 1, after = last + 1
        let beforeWeight = direction > 0 ? forwardBias : 1
        let afterWeight = direction < 0 ? forwardBias : 1
        while result.count < limit {
            let takeBefore: Bool
            if before < 0 { takeBefore = false }
            else if after >= itemCount { takeBefore = true }
            else {
                let beforeDistance = (first - before) * beforeWeight
                let afterDistance = (after - last) * afterWeight
                takeBefore = direction < 0 ? beforeDistance <= afterDistance : beforeDistance < afterDistance
            }
            if takeBefore { result.append(before); before -= 1 }
            else { result.append(after); after += 1 }
        }
        // Protect one viewport of nearest neighbors. If the entire landing
        // cannot fit beside it, keep the original order without partial demand.
        guard limit > span, predictedIndices.contains(where: {
            (0..<itemCount).contains($0) && ($0 <= before || $0 >= after)
        }) else { return result }
        var planned: [Int] = []
        planned.reserveCapacity(limit)
        // Every step extends one edge, so the protected prefix and visible
        // range form a single interval. Only predicted indices need a set.
        var lower = first, upper = last
        for index in result.prefix(span) {
            lower = min(lower, index)
            upper = max(upper, index)
            planned.append(index)
        }
        var landing = Set<Int>(minimumCapacity: min(predictedIndices.count, limit - span))
        for offset in predictedIndices.indices {
            let index = predictedIndices[direction < 0 ? predictedIndices.count - 1 - offset : offset]
            guard (0..<itemCount).contains(index), !(lower...upper).contains(index),
                  landing.insert(index).inserted else { continue }
            guard planned.count < limit else { return result }
            planned.append(index)
        }
        for index in result.dropFirst(span) {
            if planned.count == limit { break }
            if !landing.contains(index) { planned.append(index) }
        }
        return planned
    }
}
