
import Foundation
enum Graph {
    typealias EffectKey=Int
    typealias TextureIdentity=Int
}
struct State {
    struct ResourceDescriptor:Equatable { let sample:Int }
    struct PhysicalToken:Hashable { let rawValue:Int }
    struct VersionedResource {
        let contentGeneration:UInt64
        let descriptor:ResourceDescriptor
        let token:PhysicalToken
    }
    let allocationGeneration:UInt64?
    let logicalMapping:[Graph.TextureIdentity:VersionedResource]
    let historyClosureIdentities:Set<Graph.TextureIdentity>
}
struct Tail {
    let state:State
    let persistentResources:[Graph.TextureIdentity:SceneFrameTextureResource]
    let historyPin:SceneGraphRenderTargetResidencyPin?
}
struct SceneGraphRenderTargetResidencyPin {
    enum Purpose {case history(Graph.EffectKey,Set<State.PhysicalToken>), unrelated}
    let purpose:Purpose
    let generation:UInt64
}
struct SceneFrameTextureResource {
    struct Publication {
        enum RequestIdentity:Equatable {case graph(Int),other}
        struct Candidate {
            enum Identity {
                enum Provider { case graph(UInt64,Int), other }
                case provider(Provider), other
            }
            let identity:Identity
        }
        let requestIdentity:RequestIdentity
        let contentGeneration:UInt64
        let candidate:Candidate
    }
    let publication:Publication
    let resourceGeneration:UInt64
    let sample:Int
}
struct SceneGraphRenderTargetLease {
    enum Sampling {case linearClamp}
    static func graphSamplingMatches(_ r:SceneFrameTextureResource,descriptor:State.ResourceDescriptor)->Bool{r.sample==descriptor.sample}
    static func graphSamplingMatches(_ r:SceneFrameTextureResource,expectedSampling:Sampling)->Bool{r.sample>=0}
}
struct SceneResolvedMaterialGraphExecutor {
    struct Transaction {
        let mappingAfter:[Int:State.VersionedResource]
        let allocationGeneration:UInt64
    }
    struct Transition {let transaction:Transaction; let nextState:State}
    struct Pair {let outputIdentity:Int}
    struct PreparedStage {
        let transition:Transition
        let frameResources:[Int:SceneFrameTextureResource]
        let persistentResources:[Int:SceneFrameTextureResource]
        let pairStep:Pair
        let effectOutputResource:SceneFrameTextureResource
    }
}
struct Owner {
    func physicalMapping(_ s:State)->[Int:State.PhysicalToken]{s.logicalMapping.mapValues(\.token)}
    /* RECEIPT_VALIDATION */

}

func data(_ n:Int, _ mistake:Int, _ placement:Int) -> (Tail,SceneResolvedMaterialGraphExecutor.PreparedStage) {
    var mapping:[Int:State.VersionedResource]=[:]
    var resources:[Int:SceneFrameTextureResource]=[:]
    var keys=Set<Int>(), pinKeys=Set<State.PhysicalToken>()
    let g:UInt64=mistake==2 ? 8 : 3
    for i in 0..<n {
        let value=i*2, test=i==placement
        let c:UInt64=test && mistake==4 ? 0 : 1
        let token=State.PhysicalToken(rawValue:i-i%3)
        mapping[value] = .init(contentGeneration:c,descriptor:.init(sample:value%5),token:token)
        if !(test && mistake==5) {keys.insert(value)}
        if !(test && mistake==6) {pinKeys.insert(token)}
        if test && mistake==7 {continue}
        resources[value] = .init(publication:.init(requestIdentity:test && mistake==8 ? .other : .graph(value),
            contentGeneration:test && mistake==9 ? 0 : c,candidate:.init(identity:test && mistake==10 ? .other
                : .provider(.graph(test && mistake==11 ? 0 : 3, test && mistake==13 ? i+5 : token.rawValue)))),
            resourceGeneration:test && mistake==14 ? 2 : c,sample:test && mistake==15 ? 9 : value%5)
    }
    if mistake==16 { keys.insert(Int.max) }
    if mistake==17 { mapping[-1] = .init(contentGeneration:0,descriptor:.init(sample:0),token:.init(rawValue:0)) }
    if mistake==18 { mapping[-1] = .init(contentGeneration:1,descriptor:.init(sample:0),token:.init(rawValue:0)) }
    if mistake==19 { mapping[-1]=nil }
    if mistake==20 { resources[Int.max] = resources.values.first }
    if mistake==21 { keys.removeAll() }
    if mistake==22 { resources.removeAll() }
    if mistake==23 { pinKeys.insert(.init(rawValue:43_000)) }
    var stageMap=mapping
    if mistake==25, let value=stageMap[placement*2] {
        stageMap[placement*2] = .init(contentGeneration:value.contentGeneration,descriptor:value.descriptor,token:.init(rawValue:2_000))
    }
    let pin:SceneGraphRenderTargetResidencyPin? = mistake==12 || n==0 ? nil
        : .init(purpose:mistake==3 ? .unrelated : .history(mistake==1 ? 2 : 1,pinKeys),generation:g)
    let s=State(allocationGeneration:mistake==24 ? nil : 3,logicalMapping:mapping,historyClosureIdentities:keys)
    let t=Tail(state:s,persistentResources:resources,historyPin:pin)
    let output=SceneFrameTextureResource(publication:.init(requestIdentity:.graph(8_000),contentGeneration:1,
         candidate:.init(identity:.provider(.graph(3,mistake==26 ? 0 : 11_000)))),
         resourceGeneration:1,sample:0)
    let stage=SceneResolvedMaterialGraphExecutor.PreparedStage(
        transition:.init(transaction:.init(mappingAfter:stageMap,allocationGeneration:3),nextState:s),
        frameResources:resources,persistentResources:resources,pairStep:.init(outputIdentity:8_000),
        effectOutputResource:output)
    return (t,stage)
}
@inline(never) func run(_ tails:[Int:Tail],_ stage:SceneResolvedMaterialGraphExecutor.PreparedStage)->(Bool,Bool) {
    let owner=Owner()
    return (owner.tailsAreValid(tails),owner.transitionResourcesAreValid(stage))
}

// Each fault changes one independently checkable part of the receipt.
let accepted: Set<Int> = [0, 17, 19, 23]
for width in [1, 2, 5, 81] {
    for fault in 0...26 {
        let position = fault == 6 ? 0 : width / 2
        let (tail, stage) = data(width, fault, position)
        let (hasTail, hasTransition) = run([1: tail], stage)
        // A shared token can remain pinned by a second member when the
        // first member's synthetic receipt omits it.
        let aliasPin = fault == 6 && width > 1
        // Tail receives only the original history closure tokens, even
        // when the state has other, fully checked readable resources.
        let narrowedTail = fault == 5 && width > 1
        // Transition does not consume the settled history pin.
        let transitionUnaffected = [1, 2, 3, 6, 12].contains(fault)
        // A same-output token check belongs only to the encoded transition.
        let tailUnaffected = [25, 26].contains(fault)
        precondition(hasTail == (accepted.contains(fault) || aliasPin || narrowedTail || tailUnaffected),
                     "tail width=\(width) fault=\(fault)")
        precondition(hasTransition == (accepted.contains(fault) || transitionUnaffected),
                     "transition width=\(width) fault=\(fault)")
    }
}
let noHistory = data(0, 0, 0)
precondition(run([:], noHistory.1).0 && run([1: noHistory.0], noHistory.1).0)
precondition(run([1: noHistory.0], noHistory.1).1)
let extraScratch = data(1, 17, 0) // generation-zero scratch isn't a readable receipt
precondition(run([1: extraScratch.0], extraScratch.1) == (true, true))
