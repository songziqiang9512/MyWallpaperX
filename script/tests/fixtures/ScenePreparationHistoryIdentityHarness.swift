import Foundation
struct EffectKey:Hashable {let i:Int}
struct Token:Hashable {let rawValue:String; init(_ i:Int){rawValue="physical-\(i)"}}
final class Texture { let tag:Int; init(_ i:Int){tag=i} }
struct ScenePreparedPersistentGraphTargets {
    struct HistoryRehydrateCopy { var sourceToken, targetToken:Token; var sourceTexture,targetTexture:Texture }
}
typealias Copy=ScenePreparedPersistentGraphTargets.HistoryRehydrateCopy
struct Candidate {
    /* CODE */
}

let key = EffectKey(i: 0)
let row = Copy(sourceToken: Token(1), targetToken: Token(2), sourceTexture: Texture(3), targetTexture: Texture(4))
let next = Copy(sourceToken: Token(5), targetToken: Token(6), sourceTexture: Texture(7), targetTexture: Texture(8))
var wrong = row
wrong.sourceTexture = Texture(3)
let first = [key: [row]]
let both = [key: [row, next]]
precondition(Candidate.historyCopiesMatch([:], [:]))
precondition(!Candidate.historyCopiesMatch([key: []], [EffectKey(i: 9): []]))
precondition(Candidate.historyCopiesMatch(first, first))
precondition(!Candidate.historyCopiesMatch(first, [key: [wrong]]))
precondition(Candidate.historyCopiesMatch(both, [key: [next, row]]))
precondition(!Candidate.historyCopiesMatch(both, [key: [row, row]]))
precondition(Candidate.preparedSelection([], in: 0..<1) == [])
precondition(Candidate.preparedSelection([0, 2, 3], in: 0..<4) == [0, 2, 3])
precondition(Candidate.preparedSelection([0, 0], in: 0..<4) == nil)
precondition(Candidate.preparedSelection([2, 0], in: 0..<4) == nil)
precondition(Candidate.preparedSelection([4], in: 0..<4) == nil)
