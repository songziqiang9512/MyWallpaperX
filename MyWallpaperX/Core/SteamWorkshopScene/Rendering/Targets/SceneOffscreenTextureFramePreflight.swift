import Foundation
import Metal

/// Pure whole-frame residency simulation. It mirrors graph replacement,
/// history demotion, the two-generation ceiling, and LRU pressure before any
/// Metal texture is allocated or any capability-owned layer is claimed.
nonisolated enum SceneOffscreenTextureFramePreflight {
    nonisolated enum Result: Equatable {
        case ready
        case temporarilyBlocked
        case rejected(reasonCode: String)
    }

    nonisolated enum Location: Equatable {
        case currentGraph(SceneLayerGraphTargetPlan.Key)
        case currentOther
        case retired
        case history
    }

    nonisolated struct Resident {
        let id: Int
        var location: Location
        var graphPlan: SceneLayerGraphTargetPlan?
        var history: SceneGraphHistoryResidency?
        var demotedHistory: SceneGraphHistoryResidency?
        var byteCost: Int
        var submissionPinCount: Int
        var historyPinCount: Int
        var permitsOrderedReuse: Bool
        let isResetInvalidated: Bool
        var lastAccess: UInt64
        let existedBeforeFrame: Bool
        var requiredByFrame: Bool

        fileprivate func canReuse(for plan: SceneLayerGraphTargetPlan) -> Bool {
            (submissionPinCount == 0 || permitsOrderedReuse)
                && !plan.slots.contains { $0.historyEffect != nil }
                && graphPlan == plan
        }

        fileprivate mutating func reserve(at access: UInt64) {
            submissionPinCount += 1
            permitsOrderedReuse = false
            requiredByFrame = true
            lastAccess = access
        }

        fileprivate static func reservation(
            for plan: SceneLayerGraphTargetPlan, id: Int, access: UInt64
        ) -> Resident {
            .init(
                id: id,
                location: .currentGraph(plan.key),
                graphPlan: plan,
                history: nil,
                demotedHistory: nil,
                byteCost: plan.residentByteCost,
                submissionPinCount: 1,
                historyPinCount: plan.historyEffects.count,
                permitsOrderedReuse: false,
                isResetInvalidated: false,
                lastAccess: access,
                existedBeforeFrame: false,
                requiredByFrame: true
            )
        }

        var isFullGraph: Bool { graphPlan != nil }
        var isTransientBlocker: Bool {
            existedBeforeFrame
                && (submissionPinCount > 0 || isResetInvalidated)
        }
    }

    static func evaluate(
        plans: [SceneLayerGraphTargetPlan],
        residents: [Resident],
        byteBudget: Int
    ) -> Result {
        guard byteBudget >= 0,
              Set(plans.map(\.key)).count == plans.count,
              plans.allSatisfy({
                  $0.residentByteCost >= 0 && $0.residentByteCost <= byteBudget
              }), residents.allSatisfy({
                  $0.byteCost >= 0
                      && $0.submissionPinCount >= 0
                      && $0.historyPinCount >= 0
              }) else {
            return .rejected(reasonCode: "frame-target-plan-invalid")
        }
        var values = residents
        var nextID = (values.map(\.id).max() ?? -1)
        var access = values.map(\.lastAccess).max() ?? 0
        // Small batches do not amortize a key index. For larger ones, simulate
        // the simple prefix in place; the first replacement or budget miss hands
        // that exact state to the general simulation for the rest of the frame.
        var remaining = byteBudget
        var current = plans.count >= 8
            ? singleGenerationIndices(values, remaining: &remaining) : nil
        for plan in plans {
            guard nextID < Int.max, access < UInt64.max else {
                return .rejected(reasonCode: "frame-target-identity-overflow")
            }
            nextID += 1
            access += 1
            if let indices = current {
                if let index = indices[plan.key] {
                    let pins = values[index].submissionPinCount
                    if SceneResolvedMaterialInFlightCapacity.admitsNewSubmission(CollectionOfOne(pins)),
                       values[index].canReuse(for: plan) {
                        values[index].reserve(at: access)
                        continue
                    }
                } else if plan.residentByteCost <= remaining {
                    remaining -= plan.residentByteCost
                    values.append(.reservation(for: plan, id: nextID, access: access))
                    continue
                }
                current = nil
            }
            if let result = apply(
                plan,
                values: &values,
                nextID: nextID,
                access: access,
                byteBudget: byteBudget
            ) {
                return result
            }
        }
        return .ready
    }

    // Until an eviction or replacement, only existing pins change and new
    // keys append. Unique requests never need to look up their own additions.
    private static func singleGenerationIndices(
        _ residents: [Resident], remaining: inout Int
    ) -> [SceneLayerGraphTargetPlan.Key: Int]? {
        guard !residents.contains(where: {
            $0.location == .retired || $0.location == .history || $0.isResetInvalidated
        }) else { return nil }
        var current: [SceneLayerGraphTargetPlan.Key: Int] = [:]
        current.reserveCapacity(residents.count)
        for index in residents.indices {
            guard residents[index].id == index,
                  residents[index].byteCost <= remaining else { return nil }
            remaining -= residents[index].byteCost
            if case let .currentGraph(key) = residents[index].location {
                guard residents[index].graphPlan?.key == key,
                      current.updateValue(index, forKey: key) == nil else { return nil }
            } else if residents[index].graphPlan != nil { return nil }
        }
        return current
    }

    private static func apply(
        _ plan: SceneLayerGraphTargetPlan,
        values: inout [Resident],
        nextID: Int,
        access: UInt64,
        byteBudget: Int
    ) -> Result? {
        let currentIDs = values.filter {
            $0.location == .currentGraph(plan.key)
        }.map(\.id)
        guard currentIDs.count <= 1 else {
            return .rejected(reasonCode: "frame-target-current-ambiguous")
        }
        let pinCounts = values.compactMap {
            $0.graphPlan?.key == plan.key ? $0.submissionPinCount : nil
        }
        guard SceneResolvedMaterialInFlightCapacity.admitsNewSubmission(pinCounts)
        else { return blocked(values, byteBudget: byteBudget) }
        let currentID = currentIDs.first
        if let currentID, let index = index(of: currentID, in: values),
           values[index].canReuse(for: plan) {
            values[index].reserve(at: access)
            return fit(&values, byteBudget: byteBudget)
        }

        let idle = values.filter {
            $0.location == .retired
                && $0.submissionPinCount == 0
                && $0.historyPinCount == 0
                && !$0.isResetInvalidated
                && $0.graphPlan?.key == plan.key
        }.sorted {
            ($0.lastAccess, $0.id) < ($1.lastAccess, $1.id)
        }
        let reusable = idle.first { $0.graphPlan == plan }
        let consumed = reusable ?? idle.first
        var replacementIDs = Set<Int>()
        if let currentID, let index = index(of: currentID, in: values),
           values[index].submissionPinCount == 0 {
            replacementIDs.insert(currentID)
        }
        if let consumed { replacementIDs.insert(consumed.id) }
        let retainedCount = values.filter {
            $0.isFullGraph && $0.graphPlan?.key == plan.key
                && !replacementIDs.contains($0.id)
        }.count
        guard retainedCount < SceneResolvedMaterialInFlightCapacity.maximumSubmissions
        else { return blocked(values, byteBudget: byteBudget) }

        let pinnedCurrentSeed: SceneGraphHistoryResidency?
        if let currentID, let index = index(of: currentID, in: values),
           values[index].submissionPinCount > 0,
           values[index].demotedHistory?.isCompatible(with: plan) == true {
            pinnedCurrentSeed = values[index].demotedHistory
        } else {
            pinnedCurrentSeed = nil
        }
        if let currentID, let index = index(of: currentID, in: values) {
            let current = values[index]
            values.remove(at: index)
            if current.submissionPinCount > 0 {
                var retired = current
                retired.location = .retired
                values.append(retired)
            } else if let history = current.demotedHistory {
                values.append(historyResident(from: current, history: history))
            }
        }
        if let consumed, let index = index(of: consumed.id, in: values) {
            values.remove(at: index)
        }
        let compatibleHistoryCount = values.filter {
            $0.location == .history && !$0.isResetInvalidated
                && $0.history?.isCompatible(with: plan) == true
        }.count
        guard pinnedCurrentSeed != nil || compatibleHistoryCount <= 1 else {
            return .rejected(reasonCode: "frame-target-history-ambiguous")
        }
        values.append(.reservation(for: plan, id: nextID, access: access))
        return fit(&values, byteBudget: byteBudget)
    }

    private static func fit(
        _ values: inout [Resident],
        byteBudget: Int
    ) -> Result? {
        guard var total = cost(values) else {
            return .rejected(reasonCode: "frame-target-byte-cost-overflow")
        }
        while total > byteBudget {
            var victimIndex: Int?
            for i in values.indices where values[i].submissionPinCount == 0
                && !values[i].isResetInvalidated && !values[i].requiredByFrame
                && (values[i].location == .currentOther || values[i].location == .retired
                    || isCurrentGraph(values[i].location)) {
                if let old = victimIndex, (values[old].lastAccess, values[old].id)
                    <= (values[i].lastAccess, values[i].id) { continue }
                victimIndex = i
            }
            guard let victimIndex, let index = index(of: values[victimIndex].id, in: values)
            else { return blocked(values, byteBudget: byteBudget) }
            let victim = values[victimIndex]
            values.remove(at: index)
            if let history = victim.demotedHistory {
                values.append(historyResident(from: victim, history: history))
            }
            // A shared-pair graph may consist entirely of history FBOs. Its
            // full graph and history-only projections then have equal byte
            // cost, but demotion still removes that entry from the evictable
            // set and lets the LRU walk continue to the next resident. This
            // mirrors AllocationCache.evictToFit, which also permits a
            // zero-byte demotion before considering the next victim.
            guard let next = cost(values), next <= total else {
                return .rejected(reasonCode: "frame-target-eviction-invariant")
            }
            total = next
        }
        return nil
    }

    private static func blocked(
        _ values: [Resident],
        byteBudget: Int
    ) -> Result {
        let required = values.filter(\.requiredByFrame)
        let requiredBytes = cost(required)
        if requiredBytes.map({ $0 > byteBudget }) != false {
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains(
                "--mwx-debug-scene-evidence-dir"
            ) {
                NSLog(
                    "MWX DEBUG SCENE: phase=frame-target-budget-blocked requiredBytes=%lld budgetBytes=%ld residents=%ld",
                    requiredBytes ?? -1,
                    byteBudget,
                    values.count
                )
            }
#endif
            return .rejected(reasonCode: "frame-target-byte-budget-exceeded")
        }
        let transientIDs = Set(values.filter(\.isTransientBlocker).map(\.id))
        guard !transientIDs.isEmpty else {
            return .rejected(reasonCode: "frame-target-residency-unavailable")
        }

        // A submission pin can disappear on GPU completion, but any history
        // owned by that generation remains immutable. Classify the frame as
        // deferred only when releasing every pre-frame transient blocker would
        // actually make the requested workload fit beside that residual state.
        var residual: [Resident] = []
        for value in values {
            guard transientIDs.contains(value.id) else {
                residual.append(value)
                continue
            }
            if value.requiredByFrame {
                residual.append(value)
                continue
            }
            if value.isResetInvalidated { continue }
            if let history = value.demotedHistory {
                residual.append(historyResident(from: value, history: history))
            }
        }
        guard cost(residual).map({ $0 <= byteBudget }) == true else {
            return .rejected(reasonCode: "frame-target-residency-unavailable")
        }
        return .temporarilyBlocked
    }

    private static func historyResident(
        from value: Resident,
        history: SceneGraphHistoryResidency
    ) -> Resident {
        var result = value
        result.location = .history
        result.graphPlan = nil
        result.history = history
        result.demotedHistory = nil
        result.byteCost = history.byteCost
        result.submissionPinCount = 0
        result.permitsOrderedReuse = false
        result.requiredByFrame = false
        return result
    }

    private static func isCurrentGraph(_ location: Location) -> Bool {
        guard case .currentGraph = location else { return false }
        return true
    }

    private static func index(of id: Int, in values: [Resident]) -> Int? {
        values.firstIndex { $0.id == id }
    }

    private static func cost(_ values: [Resident]) -> Int? {
        var total = 0
        for value in values {
            let (next, overflow) = total.addingReportingOverflow(value.byteCost)
            guard !overflow else { return nil }
            total = next
        }
        return total
    }
}
