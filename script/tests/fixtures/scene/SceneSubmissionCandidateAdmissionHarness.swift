import Foundation

// This harness executes the product coordinator's CPU decision functions
// against value-only leaves. Native fixtures own real Metal and GPU pin tests.
struct Graph {
    struct EffectKey: Hashable {
        let layerID: Int
        let effectIndex: Int
        let descriptorID: String
        init(_ i: Int) { layerID = 1; effectIndex = i; descriptorID = "effect-\(i)" }
    }
    var renderTargets: [Int] = [1]
}
struct State: Equatable {
    struct PhysicalToken: Hashable { let index: Int }
    struct Version: Equatable { let token: PhysicalToken }
    let allocationGeneration: Int
    let historyClosureIdentities: Set<Int>
    let logicalMapping: [Int: Version]
    init(_ generation: Int = 2, _ identities: Set<Int> = [], _ logical: [Int: Version] = [:]) {
        allocationGeneration = generation
        historyClosureIdentities = identities
        logicalMapping = logical
    }
}
struct Target { let effect: Graph.EffectKey }
struct Plan { let output: Target }
struct Table { let plan: Plan }
struct Lease {
    let generation: Int
    let table: Table
    init(_ effect: Graph.EffectKey, _ generation: Int = 2) {
        self.generation = generation
        table = .init(plan: .init(output: .init(effect: effect)))
    }
}
struct ScenePreparedPersistentGraphTargets { var leases: [Lease] }
struct Transaction {
    var allocationGeneration = 2
    var intents: [Int] = []
    var mappingBefore: [Int] = []
    var mappingAfter: [Int] = []
}
struct Transition { var transaction = Transaction(); var nextState = State() }
struct Stage {
    var effect: Graph.EffectKey
    var graph = Graph()
    var transition = Transition()
    var discardedPersistentTargetState = false
    var effectLocalFailureReasonCode: String? = nil
    var effectLocalActivationBypassReasonCode: String? = nil
    var frameResources: [Int] = []
    var persistentResources: [Int] = []
}
struct SceneResolvedMaterialGraphExecutor {
    struct PreparedGraph {
        var stages: [Stage] = []
        var placementTailEffect: Graph.EffectKey? = nil
        var historyTokensByEffect: [Graph.EffectKey: Set<State.PhysicalToken>] = [:]
    }
}
struct CandidateBlueprint {
    var states: [Graph.EffectKey: State] = [:]
    var resources: [Graph.EffectKey: [Int: Int]] = [:]
    var mappingGenerations: [Graph.EffectKey: UInt64] = [:]
}
struct Commit { var historyPinsByEffect: [Graph.EffectKey: Int] = [:] }
struct Tail: Equatable {
    let state: State
    let persistentResources: [Int: Int]
    let historyPin: Int?
    let mappingGeneration: UInt64
}
struct Scenario {
    var targets = ScenePreparedPersistentGraphTargets(leases: [])
    var prepared = SceneResolvedMaterialGraphExecutor.PreparedGraph()
    var blueprint = CandidateBlueprint()
    var base: [Graph.EffectKey: Tail] = [:]
    var commit = Commit()
    init(_ count: Int, every: Int, width: Int) {
        for i in 0..<count {
            let key = Graph.EffectKey(i)
            let history = every != 0 && i.isMultiple(of: every)
            let zero = State.PhysicalToken(index: i)
            let mapping = Dictionary(uniqueKeysWithValues: (0..<width).map {
                ($0, State.Version(token: $0 < 2 ? zero : .init(index: $0)))
            })
            let state = State(2, history ? [0, 1] : [], mapping)
            prepared.stages.append(.init(effect: key))
            targets.leases.append(.init(key))
            blueprint.states[key] = state
            blueprint.resources[key] = history ? [0: 5, 1: 8] : [:]
            blueprint.mappingGenerations[key] = UInt64(i)
            if history && width > 0 {
                prepared.historyTokensByEffect[key] = [zero]
                commit.historyPinsByEffect[key] = 99
            }
            base[key] = .init(state: state, persistentResources: [7: 2], historyPin: 88, mappingGeneration: 7)
        }
        base[.init(640)] = .init(state: State(), persistentResources: [30: 1], historyPin: 34, mappingGeneration: 2)
    }
    mutating func mutate(_ kind: Int, _ i: Int) {
        let key = Graph.EffectKey(i)
        let unknown = Graph.EffectKey(901 + i)
        switch kind {
        case 0: break
        case 1: prepared.stages.append(prepared.stages[i]); targets.leases.append(.init(key))
        case 2: prepared.stages[i].effect = unknown
        case 3: if targets.leases.indices.contains(i) { targets.leases[i] = .init(key, 8) }
        case 4: blueprint.states[key] = nil
        case 5: blueprint.resources[unknown] = blueprint.resources.removeValue(forKey: key)
        case 6: blueprint.mappingGenerations[unknown] = blueprint.mappingGenerations.removeValue(forKey: key)
        case 7: prepared.historyTokensByEffect[key] = []
        case 8: prepared.historyTokensByEffect[unknown] = [.init(index: 22)]
        case 9: prepared.historyTokensByEffect[key] = [.init(index: 955)]
        case 10: blueprint.resources[key] = [0: 5, 2: 8]
        case 11: prepared.stages[i].transition.transaction.allocationGeneration = 3
        case 12: if let state = blueprint.states[key] {
            blueprint.states[key] = .init(3, state.historyClosureIdentities, state.logicalMapping)
        }
        case 13:
            prepared.stages[i].discardedPersistentTargetState = true
            prepared.stages[i].effectLocalFailureReasonCode = "local"
            prepared.historyTokensByEffect[key] = nil
            blueprint.states[key] = State()
            blueprint.resources[key] = [:]
        case 14: prepared.stages[i].discardedPersistentTargetState = true
        case 15:
            mutate(13, i); prepared.stages[i].effectLocalFailureReasonCode = nil
            prepared.stages[i].effectLocalActivationBypassReasonCode = "off"
        case 16: mutate(13, i); prepared.stages[i].graph.renderTargets = []
        case 17: mutate(13, i); prepared.stages[i].frameResources = [3]
        case 18: mutate(13, i); prepared.stages[i].persistentResources = [3]
        case 19: mutate(13, i); prepared.stages[i].transition.transaction.mappingBefore = [3]
        case 20: mutate(13, i); prepared.stages[i].transition.transaction.mappingAfter = [3]
        case 21: mutate(13, i); prepared.stages[i].transition.transaction.intents = [3]
        case 22: mutate(13, i); prepared.stages[i].transition.nextState = .init(2, [3])
        case 23: prepared.placementTailEffect = unknown
        case 24: prepared.placementTailEffect = unknown; targets.leases.append(.init(unknown))
        case 25:
            prepared.placementTailEffect = unknown; targets.leases.append(.init(unknown)); targets.leases.append(.init(key))
        case 26: targets.leases.append(.init(key))
        case 27: _ = targets.leases.popLast()
        case 28, 29:
            if let state = blueprint.states[key] {
                var mappings = state.logicalMapping
                mappings[0] = kind == 28 ? nil : .init(token: .init(index: 977))
                blueprint.states[key] = .init(2, state.historyClosureIdentities, mappings)
            }
        case 30: mutate(13, i); prepared.historyTokensByEffect[key] = [.init(index: 33)]
        case 31: blueprint.resources[key] = [6: 2, 8: 5, 9: 8]
        default: preconditionFailure("unknown mutation")
        }
    }
}

struct Candidate { /* CANDIDATE */ }
typealias Output = (Bool, [Graph.EffectKey: Tail]?, [Graph.EffectKey: Tail])
func execute(_ s: Scenario) -> Output {
    let owner = Candidate()
    return (
        owner.candidateIsCommitReadyLocked(targets: s.targets, prepared: s.prepared, blueprint: s.blueprint),
        owner.provisionalCandidateTailsLocked(blueprint: s.blueprint, startingAt: s.base, prepared: s.prepared),
        owner.committedCandidateTailsLocked(blueprint: s.blueprint, startingAt: s.base, commit: s.commit, prepared: s.prepared)
    )
}
for kind in 0...31 {
    var s = Scenario(4, every: 2, width: 6)
    s.mutate(kind, 0)
    let (admitted, pending, completed) = execute(s)
    precondition(admitted == [0, 13, 15, 24, 25, 28].contains(kind), "admission \(kind)")
    if [4, 5, 6].contains(kind) {
        precondition(pending == nil && completed[.init(0)] == s.base[.init(0)], "incomplete tail \(kind)")
    }
}
let baseline = Scenario(4, every: 2, width: 6)
let (admitted, pending, completed) = execute(baseline)
precondition(admitted && pending?.count == 3 && completed.count == 3)
for i in [0, 2] {
    let key = Graph.EffectKey(i)
    precondition(pending?[key]?.historyPin == nil && completed[key]?.historyPin == 99)
    precondition(pending?[key]?.mappingGeneration == UInt64(i) && completed[key]?.mappingGeneration == UInt64(i))
    precondition(pending?[key]?.persistentResources == [0: 5, 1: 8] && completed[key]?.persistentResources == [0: 5, 1: 8])
}
precondition(pending?[.init(640)] == baseline.base[.init(640)] && completed[.init(640)] == baseline.base[.init(640)])
precondition(!execute(Scenario(0, every: 0, width: 0)).0)
