import Foundation

extension WallpaperLibraryPresentationHarness {
    @MainActor static func checkSelectionCompletions(checks: inout [String: Bool], suite: String, defaults: UserDefaults,
        controller: UserCollectionsController, store: UserCollectionsStore, relations: UserCollectionsSnapshot,
        nfc: WallpaperReference, backing: WallpaperReference
    ) async throws {
        func ref(_ provider: WallpaperProvider, _ id: String) -> WallpaperReference { .init(provider: provider, sourceID: id) }
        func item(_ reference: WallpaperReference, title: String? = nil, kind: WallpaperMediaKind = .video,
                  available: Bool = true, thumbnail: String? = "/isolated/cover.png", owner: WallpaperReference? = nil) -> WallpaperContentItem {
            .init(reference: reference, providerReference: owner ?? reference,
                  locator: .init(path: "/isolated/media", titleHint: title ?? reference.sourceID, mediaKind: kind),
                  title: title ?? reference.sourceID, kind: kind, publishedAvailability: available ? .available : .unavailable,
                  capabilities: available ? [.play, .organize, .inspect] : [.inspect],
                  metadata: .init(thumbnailPath: thumbnail), acquisition: .idle, update: .idle, aliases: [])
        }
        let one = ref(.steamWorkshop, "one"), two = ref(.pixabay, "two"), three = ref(.steamWorkshop, "three")
        func removalCatalog(_ revision: UInt64, _ references: [WallpaperReference]) -> WallpaperLibraryCatalog {
            let names = [one: "A", two: "B-Test-Playable", three: "C"]
            return .init(videos: [item(nfc)], downloads: references.map { item($0, title: names[$0]) }, revision: revision)
        }
        func deletionModel(_ catalog: WallpaperLibraryCatalog) -> WallpaperLibraryPresentation {
            defaults.removeObject(forKey: WallpaperLibraryPresentation.settingsKey)
            let view = WallpaperLibraryPresentation(collections: controller, defaults: defaults)
            view.update(catalog: catalog, relationships: controller.snapshot)
            view.switchPage(.downloads)
            view.setQueryState(.init(sort: .name))
            return view
        }
        do {
            let old = removalCatalog(10, [one, two, three]), view = deletionModel(old)
            view.setSelection([one, two], focused: one, isSelecting: true)
            let receipt = view.beginRemoval([one, two], from: .downloads)
            let original = view.selectionState
            view.completeRemoval(receipt, succeeded: [one])
            checks["deletionReceiptDoesNotInventCatalogOrPruneBeforeSourcePublication"] = view.queryResult.items.map(\.reference) == [one, two, three]
                && view.selectionState == original
            view.update(catalog: removalCatalog(11, [two, three]), relationships: controller.snapshot)
            checks["mixedPartialRemovalRetainsFailedSelectionFocusAndMultiselect"] = view.queryResult.items.map(\.reference) == [two, three]
                && view.selectionState.references == [two] && view.selectionState.focusedReference == two && view.selectionState.isSelecting
            checks["lateOldCatalogCannotResurrectRemovedCardOrClearFailedSelection"] = !view.update(catalog: old, relationships: controller.snapshot)
                && view.queryResult.items.map(\.reference) == [two, three] && view.selectionState.references == [two]
            let failed = view.beginRemoval([two], from: .downloads), before = view.selectionState
            view.completeRemoval(failed, succeeded: [])
            checks["allRemovalFailuresPreserveSelectionSessionFocusAndMode"] = view.selectionState == before
            view.setSelection([two], focused: two)
            let single = view.beginRemoval([two], from: .downloads)
            view.completeRemoval(single, succeeded: [two])
            view.update(catalog: removalCatalog(12, [three]), relationships: controller.snapshot)
            checks["successfulSingleDeleteRestoresAdjacentCardInUnifiedOwner"] = view.queryResult.items.map(\.reference) == [three]
                && view.selectionState.references == [three] && view.selectionState.focusedReference == three && !view.selectionState.isSelecting
        }
        do {
            let view = deletionModel(removalCatalog(20, [one, two, three]))
            view.setSelection([three], focused: three)
            let receipt = view.beginRemoval([three], from: .downloads)
            view.update(catalog: removalCatalog(21, [one, two]), relationships: controller.snapshot)
            checks["sourceCanPruneBeforeAsynchronousRemovalCallback"] = view.selectionState.references.isEmpty
            view.completeRemoval(receipt, succeeded: [three])
            checks["lateSuccessUsesOriginalPredecessorAfterAutomaticPruning"] = view.selectionState.references == [two]
                && view.selectionState.focusedReference == two
        }
        do {
            let view = deletionModel(removalCatalog(30, [one, two, three]))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.setQueryState(.init(sort: .name, ascending: false))
            view.completeRemoval(receipt, succeeded: [one])
            view.update(catalog: removalCatalog(31, [two, three]), relationships: controller.snapshot)
            checks["deletionNeighborUsesCapturedDisplayOrderInsteadOfLaterSortIndex"] = view.queryResult.items.map(\.reference) == [three, two]
                && view.selectionState.references == [two]
        }
        do {
            let view = deletionModel(removalCatalog(40, [one, two, three]))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.completeRemoval(receipt, succeeded: [one])
            view.setQueryState(.init(search: "B-Test-Playable", sort: .name))
            checks["searchHidingADeletedTargetIsNotSourceDeletionEvidence"] = view.selectionState.references.isEmpty
                && view.queryResult.items.map(\.reference) == [two]
            view.setQueryState(.init(sort: .name))
            view.update(catalog: removalCatalog(41, [two, three]), relationships: controller.snapshot)
            checks["receiptSurvivesOnlyAutomaticFilterPruningUntilRealAbsence"] = view.selectionState.references == [two]
        }
        do {
            let name = suite + ".download-presence", isolated = UserDefaults(suiteName: name)!
            defer { isolated.removePersistentDomain(forName: name) }
            let view = WallpaperLibraryPresentation(collections: controller, defaults: isolated)
            let input = UserCollectionsSnapshot(revision: 5, resetEpoch: relations.resetEpoch, playlists: [], members: [],
                favorites: [], recent: [], aliases: [], locators: [])
            var current = removalCatalog(45, [one, two, three])
            current.downloads.append(item(one, title: "A", owner: backing))
            view.update(catalog: current, relationships: input)
            view.switchPage(.downloads)
            view.setQueryState(.init(sort: .name, scrollAnchor: two, scrollOffset: -12))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.completeRemoval(receipt, succeeded: [one])
            view.setQueryState(.init(sort: .name, ascending: false, scrollAnchor: two, scrollOffset: -12))
            current.revision += 1
            current.excludedDownloadReferences = [one]
            view.update(catalog: current, relationships: input)
            checks["download-removal-keeps-waiting-if-another-provider-still-admits-the-reference"] =
                view.selectionState.focusedReference == one && view.queryResult.items.contains { $0.reference == one }
            current.revision += 1
            current.sessionHiddenDownloadReferences = [one]
            view.update(catalog: current, relationships: input)
            checks["download-removal-uses-real-hide-and-captured-neighbor-with-original-anchor"] =
                view.queryResult.items.map(\.reference) == [three, two] && view.selectionState.focusedReference == two
                    && view.queryState.scrollAnchor == two && view.queryState.scrollOffset == -12
        }
        do {
            let name = suite + ".receipt-cycle", isolated = UserDefaults(suiteName: name)!
            defer { isolated.removePersistentDomain(forName: name) }
            let view = WallpaperLibraryPresentation(collections: controller, defaults: isolated)
            let empty = UserCollectionsSnapshot(revision: 30, resetEpoch: relations.resetEpoch, playlists: [], members: [],
                favorites: [], recent: [], aliases: [], locators: [])
            view.update(catalog: removalCatalog(46, [one, two, three]), relationships: empty)
            view.switchPage(.downloads)
            view.setQueryState(.init(sort: .name))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            let ghost = ref(.pixabay, "cycle outside current catalog")
            let cycle = UserCollectionsSnapshot(revision: 31, resetEpoch: empty.resetEpoch, playlists: [], members: [],
                favorites: [], recent: [], aliases: [.init(alias: two, canonical: ghost, proof: .explicitUserRelocation),
                    .init(alias: ghost, canonical: two, proof: .explicitUserRelocation)], locators: [])
            let accepted = view.update(catalog: removalCatalog(47, [one, three]), relationships: cycle)
            let previous = view.selectionState
            view.completeRemoval(receipt, succeeded: [one])
            checks["waiting-download-receipt-still-validates-captured-aliases-before-existence"] =
                accepted && view.lastError != nil && view.selectionState == previous && view.queryResult.items.map(\.reference) == [one, three]
        }
        do {
            let view = deletionModel(removalCatalog(50, [one, two, three]))
            view.setSelection([three], focused: three)
            let receipt = view.beginRemoval([two], from: .downloads)
            view.completeRemoval(receipt, succeeded: [two])
            view.update(catalog: removalCatalog(51, [one, three]), relationships: controller.snapshot)
            checks["contextDeleteOfUnselectedCardDoesNotStealExistingSelection"] = view.selectionState.references == [three]
                && view.selectionState.focusedReference == three
            view.setSelection([])
            let noSelection = view.beginRemoval([one], from: .downloads)
            view.completeRemoval(noSelection, succeeded: [one])
            view.update(catalog: removalCatalog(52, [three]), relationships: controller.snapshot)
            checks["contextDeleteWithoutSelectionDoesNotInventAdjacentSelection"] = view.selectionState.references.isEmpty
        }
        do {
            let view = deletionModel(removalCatalog(60, [one, two, three]))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.update(catalog: removalCatalog(61, [two, three]), relationships: controller.snapshot)
            view.setSelection([three], focused: three)
            view.completeRemoval(receipt, succeeded: [one])
            checks["newUserSelectionRevokesOldDeletionAfterAutomaticPruning"] = view.selectionState.references == [three]
            let later = view.beginRemoval([three], from: .downloads)
            view.switchPage(.videos)
            view.setSelection([nfc], focused: nfc)
            view.completeRemoval(later, succeeded: [three])
            checks["oldPageDeletionCompletionCannotChangeNewPageSelection"] = view.page == .videos && view.selectionState.references == [nfc]
            view.switchPage(.downloads)
            view.update(catalog: removalCatalog(62, [two]), relationships: controller.snapshot)
            checks["returnVisitDoesNotReactivateOldDeletionReceipt"] = view.selectionState.references.isEmpty
        }
        do {
            let view = deletionModel(removalCatalog(70, [one, two, three]))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.completeRemoval(receipt, succeeded: [one])
            var reimported = removalCatalog(71, [one, two, three])
            reimported.downloads[0] = item(one, title: "A reimported")
            view.update(catalog: reimported, relationships: controller.snapshot)
            checks["sameIDReimportWithoutObservedAbsenceDoesNotForceNeighborOrHideSource"] = view.selectionState.references == [one]
                && view.queryResult.items.contains { $0.reference == one && $0.title == "A reimported" }
            view.setSelection([three], focused: three)
            view.update(catalog: removalCatalog(72, [two, three]), relationships: controller.snapshot)
            checks["explicitSelectionEndsWaitingReceiptAfterSameIDReimport"] = view.selectionState.references == [three]
        }
        do {
            let view = deletionModel(removalCatalog(80, [one, two, three]))
            view.setSelection([one], focused: one)
            let receipt = view.beginRemoval([one], from: .downloads)
            view.completeRemoval(receipt, succeeded: [one])
            let oldRelationships = controller.snapshot
            try await controller.reset()
            view.update(catalog: removalCatalog(81, [one, two, three]), relationships: controller.snapshot)
            view.setSelection([three], focused: three)
            view.completeRemoval(receipt, succeeded: [one])
            view.update(catalog: removalCatalog(82, [two, three]), relationships: controller.snapshot)
            checks["resetRevokesDeletionReceiptBeforeLaterSourceAbsence"] = view.selectionState.references == [three]
            checks["lateRelationshipSnapshotCannotRestorePreResetSelectionAuthority"] = !view.update(catalog: removalCatalog(83, [one, two, three]), relationships: oldRelationships)
                && view.selectionState.references == [three] && view.queryResult.items.map(\.reference) == [two, three]
        }
        do {
            let view = deletionModel(removalCatalog(90, [one, two, three]))
            view.setSelection([one], focused: one)
            let old = view.beginRemoval([one], from: .downloads)
            let latest = view.beginRemoval([two], from: .downloads)
            view.completeRemoval(old, succeeded: [one])
            view.update(catalog: removalCatalog(91, [two, three]), relationships: controller.snapshot)
            view.completeRemoval(latest, succeeded: [])
            checks["newExplicitRemovalRetiresOlderWaitingSelectionAdjustment"] = view.selectionState.references.isEmpty
                && view.queryResult.items.map(\.reference) == [two, three]
        }
        do {
            let view = deletionModel(removalCatalog(100, [one, two, three]))
            view.setSelection([one, two], focused: one, isSelecting: true)
            let old = view.beginRemoval([one, two], from: .downloads)
            let current = view.beginOrganizationOperation([one, two])
            view.completeRemoval(old, succeeded: [one])
            view.update(catalog: removalCatalog(101, [two, three]), relationships: controller.snapshot)
            checks["retired-removal-does-not-consume-current-organization-receipt"] =
                old != nil && current != nil && view.selectionState.isSelecting && view.selectionState.references == [two]
            view.completeOrganizationOperation(current, succeeded: true)
            checks["current-organization-receipt-follows-only-automatic-selection-reconciliation"] =
                view.selectionState.references == [two] && view.selectionState.focusedReference == two && !view.selectionState.isSelecting
        }
        do {
            let view = deletionModel(removalCatalog(110, [one, two, three]))
            view.setSelection([one], focused: one, isSelecting: true)
            let old = view.beginOrganizationOperation([one])
            let current = view.beginRemoval([one], from: .downloads)
            let held = view.selectionState
            view.completeOrganizationOperation(old, succeeded: true)
            view.completeRemoval(current, succeeded: [one])
            checks["retired-organization-cannot-move-selection-before-current-real-removal"] =
                old != nil && current != nil && view.selectionState == held
            view.update(catalog: removalCatalog(111, [two, three]), relationships: controller.snapshot)
            checks["current-removal-survives-retired-organization-completion"] =
                view.selectionState.references.isEmpty && !view.selectionState.isSelecting
        }
    }
}
