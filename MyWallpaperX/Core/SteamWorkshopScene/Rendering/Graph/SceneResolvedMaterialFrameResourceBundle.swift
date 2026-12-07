import Foundation
import Metal

/// A one-use resource transfer, never a claim or a history/publication owner.
/// cancel after take cannot reach the local possession held by prepareFrame.
nonisolated final class SceneResolvedMaterialFrameResourceBundle {
    nonisolated enum PreparationResult {
        case ready(SceneResolvedMaterialFrameResourceBundle)
        case temporarilyBlocked
        case rejected(reasonCode: String)
    }

    nonisolated struct FrameIdentity {
        let runtimeInstanceIdentity: String
        let executionEpoch: UInt64
        let frameEpoch: UInt64
        let frameIndex: UInt64
    }
    nonisolated struct Possession {
        let identity: FrameIdentity
        let plans: [SceneResolvedMaterialFrameTargetPlan]
        let pool: SceneOffscreenTexturePool
        let commandBuffer: MTLCommandBuffer
        let targets: [ScenePreparedPersistentGraphTargets]
        let admission: SceneGraphPreparationHandle

        func isValidForFramePreparation(coordinator: SceneResolvedMaterialSubmissionCoordinator,
                     frame: SceneResolvedMaterialFrameSnapshot,
                     plans actual: [SceneResolvedMaterialFrameTargetPlan],
                     pool actualPool: SceneOffscreenTexturePool?,
                     commandBuffer actualBuffer: MTLCommandBuffer) -> Bool {
            guard identity.runtimeInstanceIdentity == coordinator.runtimeInstanceIdentity,
                  identity.executionEpoch == coordinator.executionEpoch,
                  identity.frameEpoch == frame.textureRegistrySnapshot.frameEpoch,
                  identity.frameIndex == frame.frameIndex,
                  actualPool === pool, actualBuffer === commandBuffer,
                  commandBuffer.status == .notEnqueued,
                  plans.count == actual.count, targets.count == actual.count else { return false }
            return zip(plans, actual).allSatisfy { expected, received in
                expected.token == received.token
                    && expected.allocation.residencyDomainID == pool.residencyDomainID
                    && received.allocation.residencyDomainID == pool.residencyDomainID
                    && expected.allocation.graphPlan == received.allocation.graphPlan
                    && expected.allocation.orderingContext?.commandBuffer
                        === received.allocation.orderingContext?.commandBuffer
                    && (received.allocation.orderingContext?.accepts(commandBuffer) ?? true)
            }
        }
    }

    private let lock = NSLock()
    private var possession: Possession?
    private init(_ value: Possession) { possession = value }

    fileprivate static func prepare(identity: FrameIdentity,
                                    plans: [SceneResolvedMaterialFrameTargetPlan],
                                    pool: SceneOffscreenTexturePool,
                                    commandBuffer: MTLCommandBuffer) -> PreparationResult {
        let allocations = plans.map(\.allocation)
        guard commandBuffer.status == .notEnqueued,
              plans.allSatisfy({ $0.allocation.orderingContext?.accepts(commandBuffer) ?? true }) else {
            return .rejected(reasonCode: "frame-target-plan-allocation-failed")
        }
        switch pool.preflightPersistentGraphTargets(allocations) {
        case .ready: break
        case .temporarilyBlocked: return .temporarilyBlocked
        case let .rejected(reasonCode): return .rejected(reasonCode: reasonCode)
        }
        guard let targets = pool.preparePreflightedPersistentGraphTargets(framePlans: allocations),
              let admission = pool.allocationCache.admitPreparedTargets(targets) else {
            return .rejected(reasonCode: "frame-target-plan-allocation-failed")
        }
        return .ready(.init(.init(identity: identity, plans: plans, pool: pool,
            commandBuffer: commandBuffer, targets: targets, admission: admission)))
    }

    func take() -> Possession? {
        lock.lock()
        defer { lock.unlock() }
        let owned = possession
        possession = nil
        return owned
    }

    func cancel() {
        let owned = take()
        owned?.admission.cancel()
    }
    deinit { cancel() }
}

nonisolated extension SceneResolvedMaterialSubmissionCoordinator {
    /// Called in the renderer's resource phase. The short lock only captures
    /// this original coordinator/frame identity; actual pool work is outside it.
    /// No capability claim is granted until prepareFrame validates its requests.
    func prepareFrameResourceBundle(
        plans: [SceneResolvedMaterialFrameTargetPlan],
        pool: SceneOffscreenTexturePool,
        commandBuffer: MTLCommandBuffer
    ) -> SceneResolvedMaterialFrameResourceBundle.PreparationResult {
        lock.lock()
        guard terminalFailureReason == nil, frameIsActive, !frameRequiresDrop,
              !frameWaitsForPendingSubmission, frameFailure == nil, let frame,
              !framePreparationComplete, activeTransactions.isEmpty,
              preparedLedgerByLayerID.isEmpty,
              commandBuffer.status == .notEnqueued,
              !plans.isEmpty, plans.count <= Self.maximumTransactionsPerSubmission,
              Set(plans.map { $0.allocation.graphPlan.key.layerID }).count == plans.count,
              Set(plans.map(\.token)).count == plans.count,
              nextTransactionID <= UInt64.max - UInt64(plans.count)
        else {
            lock.unlock()
            return .rejected(reasonCode: "frame-target-plan-allocation-failed")
        }
        let identity = SceneResolvedMaterialFrameResourceBundle.FrameIdentity(
            runtimeInstanceIdentity: runtimeInstanceIdentity, executionEpoch: executionEpoch,
            frameEpoch: frame.textureRegistrySnapshot.frameEpoch, frameIndex: frame.frameIndex)
        lock.unlock()
        return SceneResolvedMaterialFrameResourceBundle.prepare(
            identity: identity, plans: plans, pool: pool, commandBuffer: commandBuffer)
    }
}

nonisolated extension SceneResolvedMaterialSubmissionCoordinator {
    /// Transfer only an explicit ready/unavailable environment atom. A missing
    /// entry means no update; absent/pending/incomplete are not this protocol.
    /// Rejecting an invalid atom leaves the original frozen frame untouched.
    func overlayPreparedSceneEnvironment(from snapshot: SceneFrameTextureRegistrySnapshot) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard frameIsActive, !framePreparationComplete, !frameRequiresDrop,
              frameFailure == nil, let original = frame,
              snapshot.frameEpoch == original.textureRegistrySnapshot.frameEpoch,
              snapshot.frameIndex == original.frameIndex else { return false }
        guard let atom = snapshot.lookup(.sceneEnvironment) else { return true }
        guard let replacement = original.textureRegistrySnapshot.overlayingPreparedSceneEnvironment(atom),
              let overlaid = original.replacingTextureSnapshot(replacement) else { return false }
        frame = overlaid
        return true
    }
}
