import Foundation

// Application preparation builds the real dictionary. The CPU fixture supplies
// controlled owners/payloads and compiles the product init, claim and resolve.
nonisolated enum SceneSystemProviderTextureIdentity { case test }
nonisolated struct ExecutionCatalog {
    struct LayerCapability { let capabilityID: UUID }
    /* TOKEN_AND_CLAIM */
    /* CATALOG_STORAGE_AND_INIT */
    /* EXECUTION_IDS */
}

@main enum ScenePreparedExecutionLayerIDsHarness {
    static func main() {
        var checks = 0
        for count in [0,1,2,3,8,16,64,128] {
            for start in 0..<9 {
                let ownerID = UUID()
                let expected = Set((0..<count).map { start + $0 * 7 })
                let rows = Dictionary(uniqueKeysWithValues: expected.map { ($0, ExecutionCatalog.LayerCapability(capabilityID: UUID())) })
                func catalog(_ id: UUID, _ items: [Int:ExecutionCatalog.LayerCapability]) -> ExecutionCatalog {
                    .init(ownerID: id, capabilitiesByLayerID: items,
                          audioConsumerLayerIDs: [], systemProviderConsumerLayerIDs: [:],
                          productAuthorityRejectionReasonsByLayerID: [-25:"author-rejected"],
                          dynamicVisibleRootLayerIDs: [7777], reportLines: [])
                }
                let original = catalog(ownerID, rows)
                let replacement = catalog(UUID(), rows.filter { $0.key.isMultiple(of:2) })
                precondition(original.executionLayerIDs == expected)
                let replacementIDs = Set(expected.filter { $0.isMultiple(of:2) })
                precondition(replacement.executionLayerIDs == replacementIDs)
                precondition(original.claim(layerID: -25) == nil && original.productAuthorityRejectionReason(layerID: -25) == "author-rejected")
                precondition(original.claim(layerID: 7777) == nil)
                for step in 0..<30 {
                    let visibility = Set(expected.filter { ($0 + step) % 3 == 0 })
                    let available = original.executionLayerIDs.intersection(visibility)
                    var readBack = original.executionLayerIDs
                    readBack.insert(-1)
                    precondition(!original.executionLayerIDs.contains(-1) && available == visibility)
                    if let layerID = expected.sorted().dropFirst(step).first {
                        let claimed = original.claim(layerID: layerID)!
                        precondition(claimed.layerID == layerID && original.resolve(claimed.token)?.capabilityID == rows[layerID]?.capabilityID)
                        precondition(replacement.resolve(claimed.token) == nil)
                    }
                    checks += 1
                }
            }
        }
        print("\(checks) steady and replacement execution ID cases")
    }
}
