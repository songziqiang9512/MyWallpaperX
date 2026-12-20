import Foundation

actor PreviewOperationGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private(set) var entries = 0
    func wait() async {
        entries += 1
        await withCheckedContinuation { continuations.append($0) }
    }
    func releaseAll() { let values = continuations; continuations.removeAll(); values.forEach { $0.resume() } }
}

actor PreviewOrderedGate {
    private var continuations: [String: CheckedContinuation<Void, Never>] = [:]
    private var releases: Set<String> = []
    private(set) var order: [String] = []
    func wait(_ name: String) async {
        order.append(name)
        if releases.remove(name) != nil { return }
        await withCheckedContinuation { continuations[name] = $0 }
    }
    func release(_ name: String) {
        if let waiting = continuations.removeValue(forKey: name) { waiting.resume() }
        else { releases.insert(name) }
    }
}

extension SteamWorkshopPreviewRequestScheduler {
    func snapshot() -> (Int, Int, Int, Int) {
        (activeUserRequests, activeVisibleRequests, activePrefetchRequests, waiting.count)
    }
}

@main struct SteamPreviewSchedulingChecks {
    static func main() async throws {
        var checks: [String: Bool] = [:]
        func settle(_ condition: () async -> Bool) async -> Bool {
            for _ in 0..<500 {
                if await condition() { return true }
                try? await Task.sleep(for: .milliseconds(2))
            }
            return await condition()
        }
        let scheduler = SteamWorkshopPreviewRequestScheduler()
        let active = PreviewOperationGate()
        let first = Task { await scheduler.run(priority: .prefetch) { await active.wait() } }
        let second = Task { await scheduler.run(priority: .prefetch) { await active.wait() } }
        checks["existingPrefetchBoundRemainsTwo"] = await settle { await active.entries == 2 }
        let promoted = PreviewOperationGate()
        let target = Task { await scheduler.run(priority: .prefetch, key: "promoted") { await promoted.wait() } }
        checks["thirdPrefetchWaitsWithoutTakingSlot"] = await settle { await scheduler.snapshot().3 == 1 }
        await scheduler.promoteVisible(key: "promoted")
        checks["visibleJoinPromotesRegisteredPrefetch"] = await settle { await promoted.entries == 1 }
        let promotedState = await scheduler.snapshot()
        checks["promotionAccountsForVisibleInsteadOfPrefetchSlot"] = promotedState.1 == 1 && promotedState.2 == 2
        let beforeRegistration = PreviewOperationGate()
        let alreadyVisible = Task {
            await scheduler.run(priority: .prefetch, key: "early", priorityProvider: { .visible }) {
                await beforeRegistration.wait()
            }
        }
        checks["earlyPromotionProviderReadAtRegistration"] = await settle { await beforeRegistration.entries == 1 }
        await promoted.releaseAll(); await beforeRegistration.releaseAll(); await target.value; await alreadyVisible.value
        let cancelled = Task { await scheduler.run(priority: .prefetch, key: "cancelled") { Task.isCancelled } }
        _ = await settle { await scheduler.snapshot().3 == 1 }
        cancelled.cancel()
        checks["cancelledWaiterSettlesBeforeActiveRequestsComplete"] = await cancelled.value
        checks["cancelledWaiterReleasesQueuedState"] = await scheduler.snapshot().3 == 0
        await active.releaseAll(); await first.value; await second.value
        let final = await scheduler.snapshot()
        checks["allAcquiredSlotsSettleExactlyOnce"] = final.0 == 0 && final.1 == 0 && final.2 == 0 && final.3 == 0
        // Six different requests share a saturated queue. User intent either
        // gets the next eligible visible slot or blocks lower classes.
        let drains = SteamWorkshopPreviewRequestScheduler()
        let visibleGate = PreviewOperationGate()
        let visible = (0..<4).map { _ in
            Task { await drains.run(priority: .visible) { await visibleGate.wait() } }
        }
        checks["visibleCapacityRemainsFour"] = await settle { await visibleGate.entries == 4 }
        let queuedNames = ["warm-first", "visible-first", "warm-second", "user-first", "visible-second", "user-second"]
        let queuedPriorities: [SteamWorkshopPreviewRequestPriority] = [.prefetch, .visible, .prefetch,
            .userInitiated, .visible, .userInitiated]
        let ordered = PreviewOrderedGate()
        var queued: [Task<Void, Never>] = []
        for (i, name) in queuedNames.enumerated() {
            let priority = queuedPriorities[i]
            queued.append(Task { await drains.run(priority: priority, key: name) { await ordered.wait(name) } })
            _ = await settle { await drains.snapshot().3 == i + 1 }
        }
        // Promote an old prefetch while no visible permit is available. Its
        // original order now precedes the two already visible waiters.
        await drains.promoteVisible(key: "warm-first")
        await visibleGate.releaseAll()
        checks["userPrecedesEarlierVisibleAndPrefetchQueue"] = await settle { await ordered.order == ["user-first"] }
        await ordered.release("user-first")
        checks["sameUserPriorityRetainsRegistrationOrder"] = await settle { await ordered.order == ["user-first", "user-second"] }
        await ordered.release("user-second")
        checks["visibleAndPrefetchUseTheirOwnCapacity"] = await settle { await ordered.order.count == 5 }
        let stateAfterUser = await drains.snapshot()
        let granted = await ordered.order
        checks["promotedAndVisibleSetAdmittedBeforePrefetch"] = stateAfterUser.0 == 0 && stateAfterUser.1 == 3
            && stateAfterUser.2 == 0 && stateAfterUser.3 == 1
            && Set(granted.dropFirst(2)) == ["warm-first", "visible-first", "visible-second"]
        await ordered.release("warm-first")
        checks["twoVisibleRequestsStillBlockPrefetch"] = await drains.snapshot().3 == 1
        await ordered.release("visible-first")
        checks["oneVisibleAllowsOriginalPrefetchToResume"] = await settle { await ordered.order.last == "warm-second" }
        await ordered.release("warm-second")
        await ordered.release("visible-second")
        for task in visible + queued { await task.value }
        checks["mixedPriorityReturnsAllPermits"] = await drains.snapshot() == (0,0,0,0)

        // Multiple registrations at the same URL are promoted together.
        let duplicates = SteamWorkshopPreviewRequestScheduler()
        let holdPrefetch = PreviewOperationGate()
        let occupying = (0..<2).map { _ in
            Task { await duplicates.run(priority: .prefetch) { await holdPrefetch.wait() } }
        }
        _ = await settle { await holdPrefetch.entries == 2 }
        let twins = PreviewOperationGate()
        let twinsWork = (0..<2).map { _ in
            Task { await duplicates.run(priority: .prefetch, key: "same") { await twins.wait() } }
        }
        _ = await settle { await duplicates.snapshot().3 == 2 }
        await duplicates.promoteVisible(key: "same")
        checks["duplicateKeyPromotionAffectsAllWaitingConsumers"] = await settle { await twins.entries == 2 }
        await holdPrefetch.releaseAll(); await twins.releaseAll()
        for work in occupying + twinsWork { await work.value }
        checks["duplicatePromotionDoesNotLeakPrefetchSlots"] = await duplicates.snapshot() == (0,0,0,0)

        // A throwing operation must release both its direct and queued grants.
        enum Stop: Error { case deliberate }
        do {
            try await drains.run(priority: .userInitiated) { throw Stop.deliberate }
            checks["throwReleasesDirectPermit"] = false
        } catch {
            checks["throwReleasesDirectPermit"] = await drains.snapshot() == (0,0,0,0)
        }
        let throwGate = PreviewOperationGate()
        let blockers = Task { await drains.run(priority: .userInitiated) { await throwGate.wait() } }
        _ = await settle { await throwGate.entries == 1 }
        let failing = Task { try await drains.run(priority: .visible) { throw Stop.deliberate } }
        let wasQueued = await settle { await drains.snapshot().3 == 1 }
        await throwGate.releaseAll()
        await blockers.value
        do {
            try await failing.value
            checks["throwReleasesHandedOffPermit"] = false
        } catch {
            let afterThrow = await drains.snapshot()
            checks["throwReleasesHandedOffPermit"] = wasQueued && afterThrow == (0,0,0,0)
        }
        print(String(data: try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
