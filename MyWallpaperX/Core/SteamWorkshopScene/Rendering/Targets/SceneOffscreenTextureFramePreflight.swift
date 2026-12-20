import Foundation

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

        var isTransientBlocker: Bool {
            existedBeforeFrame
                && (submissionPinCount > 0 || isResetInvalidated)
        }
    }

    /// Resident identity and LRU order come from the same immutable view.
    private static func residentExtrema(_ residents: [Resident]) -> (Int, UInt64) {
        if residents.count <= 1 { return (residents.first?.id ?? -1, residents.first?.lastAccess ?? 0) }
        var nextID = Int.min
        var access: UInt64 = 0
        for entry in residents {
            nextID = max(nextID, entry.id)
            access = max(access, entry.lastAccess)
        }
        return (nextID, access)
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
        var (nextID, access) = residentExtrema(values)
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
        var currentID: Int?
        var pinCount = 0
        let capacity = SceneResolvedMaterialInFlightCapacity.maximumSubmissions
        for resident in values {
            if resident.location == .currentGraph(plan.key) {
                guard currentID == nil else {
                    return .rejected(reasonCode: "frame-target-current-ambiguous")
                }
                currentID = resident.id
            }
            if resident.graphPlan?.key == plan.key {
                pinCount = min(capacity, pinCount + min(capacity, resident.submissionPinCount))
            }
        }
        guard pinCount < capacity else { return blocked(values, byteBudget: byteBudget) }
        let current = currentID.flatMap { index(of: $0, in: values) }
        if let current, values[current].canReuse(for: plan) {
            values[current].reserve(at: access)
            return fit(&values, byteBudget: byteBudget)
        }

        let consumed = oldestRetired(in: values, for: plan)
        var replacementIDs = Set<Int>()
        if let current, let currentID, values[current].submissionPinCount == 0 {
            replacementIDs.insert(currentID)
        }
        if let consumed { replacementIDs.insert(consumed.id) }
        var retainedCount = 0
        for resident in values where resident.graphPlan?.key == plan.key
            && !replacementIDs.contains(resident.id) {
            retainedCount += 1
            if retainedCount == capacity { return blocked(values, byteBudget: byteBudget) }
        }

        let pinnedCurrentSeed: SceneGraphHistoryResidency?
        if let current, values[current].submissionPinCount > 0,
           values[current].demotedHistory?.isCompatible(with: plan) == true {
            pinnedCurrentSeed = values[current].demotedHistory
        } else {
            pinnedCurrentSeed = nil
        }
        if let current {
            let current = values.remove(at: current)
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
        if pinnedCurrentSeed == nil {
            var hasCompatibleHistory = false
            for resident in values where resident.location == .history
                && !resident.isResetInvalidated && resident.history?.isCompatible(with: plan) == true {
                guard !hasCompatibleHistory else {
                    return .rejected(reasonCode: "frame-target-history-ambiguous")
                }
                hasCompatibleHistory = true
            }
        }
        values.append(.reservation(for: plan, id: nextID, access: access))
        return fit(&values, byteBudget: byteBudget)
    }

    static func oldestRetired(in values: [Resident], for plan: SceneLayerGraphTargetPlan) -> Resident? {
        var oldest: Int?
        var reusable: Int?
        for i in values.indices {
            let resident = values[i]
            guard resident.location == .retired, resident.submissionPinCount == 0,
                  resident.historyPinCount == 0, !resident.isResetInvalidated,
                  resident.graphPlan?.key == plan.key else { continue }
            let rank = (resident.lastAccess, resident.id)
            if oldest.map({ rank < (values[$0].lastAccess, values[$0].id) }) ?? true { oldest = i }
            if resident.graphPlan == plan,
               reusable.map({ rank < (values[$0].lastAccess, values[$0].id) }) ?? true {
                reusable = i
            }
        }
        return (reusable ?? oldest).map { values[$0] }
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
            let remaining = total - values.remove(at: index).byteCost
            if let history = victim.demotedHistory {
                let demoted = historyResident(from: victim, history: history)
                // Equal-cost demotion still removes this entry from the
                // evictable set, so the next pass can pick another victim.
                let (next, overflow) = remaining.addingReportingOverflow(demoted.byteCost)
                guard !overflow, next <= total else {
                    return .rejected(reasonCode: "frame-target-eviction-invariant")
                }
                values.append(demoted)
                total = next
            } else {
                total = remaining
            }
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
