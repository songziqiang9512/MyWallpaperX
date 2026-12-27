import Foundation
import Combine

/// Shared account-scoped truth. Unknown/unconfirmed can only trigger a read, never a write.
@MainActor
final class SteamWorkshopSubscriptionStore: ObservableObject {
    enum State: Equatable {
        case unknown, loading, known(Bool), writing, reconciling, unconfirmed(String)
    }
    @Published private(set) var states: [String: State] = [:]
    private var epoch: Int?
    private var tasks: [String: Task<Void, Never>] = [:]
    struct MembershipObservation { let epoch: Int?; let revision: Int }
    private var membershipRevision = 0
    // Only negative membership can be superseded by a subscribed-page receipt.
    private var negativeRevisions: [String: Int] = [:]
    var didReconcileWrite: ((String, Bool) -> Void)?
    private let identity: () -> Int?
    private let read: (String) async throws -> Bool
    private let write: (String, Bool) async throws -> Void

    init(identity: @escaping () -> Int?, read: @escaping (String) async throws -> Bool,
         write: @escaping (String, Bool) async throws -> Void) {
        self.identity = identity
        self.read = read
        self.write = write
    }

    func synchronizeAccount() {
        let current = identity()
        guard epoch != current else { return }
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        states.removeAll()
        membershipRevision = 0
        negativeRevisions.removeAll()
        epoch = current
    }

    func state(for id: String) -> State {
        synchronizeAccount()
        return states[id] ?? .unknown
    }

    /// A successful current-account subscribed page proves positive membership.
    /// Never overwrite an in-flight mutation or a newer known/readback result.
    /// Newly proven IDs are merged into a copy and published once: a loop of
    /// per-ID writes fans one page load into N full-store broadcasts, and every
    /// broadcast re-runs every live card's heart chrome.
    func beginMembershipObservation() -> MembershipObservation {
        synchronizeAccount()
        return MembershipObservation(epoch: epoch, revision: membershipRevision)
    }

    func observeSubscribedIDs(_ ids: [String], observation: MembershipObservation? = nil) {
        synchronizeAccount()
        guard epoch != nil else { return }
        if let observation, observation.epoch != epoch { return }
        var merged = states
        var changed = false
        for id in ids where tasks[id] == nil {
            let canUpdateNegative = states[id] == .known(false) && observation.map {
                $0.revision >= negativeRevisions[id, default: 0]
            } == true
            guard states[id] == nil || canUpdateNegative else { continue }
            merged[id] = .known(true)
            membershipRevision += 1
            // A synchronously delivered observer can still see the negative
            // row until publication commits. Keep its newer watermark first.
            if canUpdateNegative { negativeRevisions[id] = membershipRevision }
            changed = true
        }
        if changed {
            states = merged
        }
    }

    func refresh(_ id: String) {
        synchronizeAccount()
        guard let epoch, tasks[id] == nil else { return }
        states[id] = .loading
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            do {
                let value = try await self.read(id)
                guard self.isCurrent(epoch) else { return }
                self.publishKnown(value, for: id)
            } catch {
                guard self.isCurrent(epoch) else { return }
                self.states[id] = .unconfirmed(String(localized: "Subscription status can’t be confirmed right now. Click to check again."))
            }
            self.tasks[id] = nil
        }
    }

    func toggle(_ id: String) {
        synchronizeAccount()
        guard let epoch, tasks[id] == nil, case .known(let old) = state(for: id) else { return }
        let desired = !old
        states[id] = .writing
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            // Timeout/connection failure is an ambiguous write, so always reconcile once.
            // Never automatically repeat a write, even when the read fails.
            do { try await self.write(id, desired) } catch { }
            guard self.isCurrent(epoch) else { return }
            self.states[id] = .reconciling
            do {
                let actual = try await self.read(id)
                guard self.isCurrent(epoch) else { return }
                self.publishKnown(actual, for: id)
                self.didReconcileWrite?(id, actual)
            } catch {
                guard self.isCurrent(epoch) else { return }
                self.states[id] = .unconfirmed(String(localized: "The operation’s result is unconfirmed. Refresh and try again."))
            }
            self.tasks[id] = nil
        }
    }

    private func publishKnown(_ subscribed: Bool, for id: String) {
        membershipRevision += 1
        if !subscribed { negativeRevisions[id] = membershipRevision }
        states[id] = .known(subscribed)
    }

    private func isCurrent(_ captured: Int) -> Bool {
        !Task.isCancelled && captured == epoch && identity() == captured
    }
}
