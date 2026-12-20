import Foundation

struct SceneGraphCommandQueueOrderingContext {}
struct SceneGraphHistorySeed {}
struct SceneLayerGraphTargetAllocation { let generation: UInt64 }
struct SceneOffscreenTextureAllocationCache {
    struct SharedPair {
        struct Identity { let generation: UInt64 }
        let identity: Identity
    }
}
/* ACTUAL_RESERVATION */

private typealias Reservation = SceneLayerGraphAllocationReservation

private func expected(_ value: Reservation) -> [UInt64] {
    [value.cachedAllocation?.generation, value.reusableAllocation?.generation,
     value.sharedPair?.identity.generation, value.historySeedGeneration,
     value.replacedCurrentGeneration, value.consumedRetiredGeneration].compactMap { $0 }
}

private func make(_ entries: [UInt64?]) -> Reservation {
    let revision = UUID(), epoch = UUID()
    return .init(revision: revision, resetEpoch: epoch, orderingContext: nil,
        historySeed: nil, cachedAllocation: entries[0].map(SceneLayerGraphTargetAllocation.init),
        reusableAllocation: entries[1].map(SceneLayerGraphTargetAllocation.init),
        historySeedGeneration: entries[3], replacedCurrentGeneration: entries[4],
        consumedRetiredGeneration: entries[5],
        sharedPair: entries[2].map { .init(identity: .init(generation: $0)) })
}

private func recovery(_ reservations: [Reservation]) -> Set<UInt64> {
    var protectedGenerations: Set<UInt64> = [999_991]
    /* RECOVERY_PROJECTION */
    return protectedGenerations
}

private struct AdmissionInput { let reservation: Reservation }

private func admission(_ inputs: [AdmissionInput]) -> Set<UInt64> {
    var protected: Set<UInt64> = []
    for input in inputs {
        let reservation = input.reservation
        /* ADMISSION_PROJECTION */
    }
    return protected
}

private func finalization(_ inputs: [AdmissionInput], selected: Set<Int>) -> (Set<UInt64>, Set<UInt64>?) {
    var protected: Set<UInt64> = []
    var selectedDependencies: Set<UInt64>? = selected.count == inputs.count ? nil : []
    for (index, input) in inputs.enumerated() {
        let original = input.reservation
        /* FINALIZATION_PROJECTION */
    }
    return (protected, selectedDependencies)
}

@main enum Harness {
    static func main() {
        var n = 0
        for count in 0...7 {
            for mask in 0..<64 {
                for shape in 0..<3 {
                    let rows = (0..<count).map { index in
                        make((0..<6).map { lane in
                            guard (mask << (index % 2) | mask >> 5) & (1 << lane) != 0 else { return nil }
                            switch shape {
                            case 0: return 0
                            case 1: return UInt64(index * 6 + lane)
                            default: return [UInt64.max, 7, 99][(lane + index) % 3]
                            }
                        })
                    }
                    let projected = Set(rows.flatMap(expected))
                    let inputs = rows.map(AdmissionInput.init)
                    precondition(recovery(rows) == projected.union([999_991]))
                    precondition(admission(inputs) == projected)
                    for selected in [Set<Int>(), Set(0..<count), Set((0..<count).filter { $0 % 2 == 0 })] {
                        let final = finalization(inputs, selected: selected)
                        let member = selected.count == count ? nil : Set(selected.flatMap { expected(rows[$0]) })
                        precondition(final.0 == projected && final.1 == member)
                        n += 1
                    }
                }
            }
        }
        print("residency protected generations exact \(n)")
    }
}
