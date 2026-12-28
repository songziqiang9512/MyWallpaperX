import Foundation

typealias Sequence = WallpaperPlaybackSequence

@main struct WallpaperPlaybackSequenceHarness {
    static func main() throws {
        var checks: [String: Bool] = [:]
        var epoch: UInt64 = 0
        func ticket(_ runtime: WallpaperRuntimeKind) -> PlaybackSwitchTicket {
            epoch += 1
            return .init(epoch: epoch, id: UUID(), runtime: runtime)
        }
        func ref(_ id: String, _ provider: WallpaperProvider = .videoLibrary) -> WallpaperReference { .init(provider: provider, sourceID: id) }
        func entry(_ id: String, _ runtime: WallpaperRuntimeKind = .video, playable: Bool = true) -> Sequence.Entry {
            .init(reference: ref(id, runtime == .systemStill ? .staticImageLibrary : runtime == .video ? .videoLibrary : .steamWorkshop),
                  runtime: runtime, isPlayable: playable)
        }
        let a = entry("a"), b = entry("b"), c = entry("c"), d = entry("d")
        checks.merge(try WallpaperPlaybackQueuePanel.verify(a.reference, b.reference, c.reference)) { _, value in value }
        let source = Sequence.Source.page(.playlist(UUID()))
        func snapshot(_ entries: [Sequence.Entry], _ revision: UInt64 = 1, source selectedSource: Sequence.Source? = nil) throws -> Sequence.Snapshot {
            try .init(source: selectedSource ?? source, revision: revision, entries: entries)
        }
        let all = try snapshot([a, b, c, d])
        func commit(_ model: inout Sequence, _ proposal: Sequence.Proposal) -> Sequence.Commit {
            let value = ticket(proposal.entry.runtime!)
            precondition(model.stage(proposal, ticket: value))
            return model.commit(value)!
        }
        func start(_ item: Sequence.Entry = a, from input: Sequence.Snapshot? = nil) -> Sequence {
            var result = Sequence()
            _ = commit(&result, result.proposeSelection(item.reference, from: input ?? all)!)
            return result
        }
        var empty = Sequence()
        checks["noSessionNeverInventsGlobalFallback"] = empty.proposeAdvance(mode: .random, chooseIndex: { _ in 0 }) == nil
        do { _ = try snapshot([a], source: .page(.workshop)); checks["remoteBrowseCannotBecomeWholeRemoteQueue"] = false }
        catch { checks["remoteBrowseCannotBecomeWholeRemoteQueue"] = true }
        do { _ = try snapshot([a, b], source: .single(a.reference)); checks["singleSourceCannotContainForeignItem"] = false }
        catch { checks["singleSourceCannotContainForeignItem"] = true }
        let unicode = [Sequence.Entry(reference: ref("\u{E9}"), runtime: .video, isPlayable: true),
                       Sequence.Entry(reference: ref("e\u{301}"), runtime: .video, isPlayable: true),
                       Sequence.Entry(reference: ref("\u{E9}", .pixabay), runtime: .video, isPlayable: true)]
        checks["canonicalOpaqueIdentityDedupsExactBytesOnly"] = try snapshot(unicode + [unicode[0]]).entries == unicode
        let refreshedDuplicate = Sequence.Entry(reference: unicode[0].reference, runtime: .scene,
            isPlayable: true, resourceRevision: "changed")
        checks["late-duplicates-cannot-change-the-first-entry-or-prefix-order"] = try snapshot(
            [unicode[2], unicode[0], refreshedDuplicate, unicode[1], unicode[2]]).entries == [unicode[2], unicode[0], unicode[1]]
        let invalidDuplicate = Sequence.Entry(reference: unicode[0].reference, runtime: nil, isPlayable: true)
        do {
            _ = try snapshot(unicode + [refreshedDuplicate, invalidDuplicate])
            checks["even-after-deduplication-an-invalid-duplicate-fails-admission"] = false
        } catch Sequence.Failure.invalidSnapshot {
            checks["even-after-deduplication-an-invalid-duplicate-fails-admission"] = true
        }
        do {
            let prior = try snapshot(unicode)
            let revised = Sequence.Entry(reference: unicode[1].reference, runtime: nil, isPlayable: false, resourceRevision: "later")
            let next = [unicode[0], revised, unicode[2]]
            let changed = try Sequence.Snapshot(source: source, revision: 2, entries: next, previous: prior)
            checks["sameOrderUsesIncomingFacts"] = changed.entries == next && changed.revision == 2
            let repeated = try Sequence.Snapshot(source: source, revision: 3, entries: [revised, revised, unicode[2]], previous: changed)
            checks["equalCountIsNotIdentityOrUniqueness"] = repeated.entries == [revised, unicode[2]]
            let invalid = Sequence.Entry(reference: revised.reference, runtime: nil, isPlayable: true)
            do {
                _ = try Sequence.Snapshot(source: source, revision: 4, entries: [unicode[0], invalid, unicode[2]], previous: prior)
                checks["matchedReferencesCannotAdmitInvalidRuntime"] = false
            } catch Sequence.Failure.invalidSnapshot { checks["matchedReferencesCannotAdmitInvalidRuntime"] = true }
            do {
                _ = try Sequence.Snapshot(source: .single(unicode[0].reference), revision: 4, entries: unicode, previous: prior)
                checks["matchedReferencesCannotAdmitForeignSingleRows"] = false
            } catch Sequence.Failure.invalidSource { checks["matchedReferencesCannotAdmitForeignSingleRows"] = true }
        }
        var model = start()
        let old = model.committed!, oldBack = model.backHistory
        checks["queueUsesCapturedOrderAndOmitsUnavailableEntries"] =
            start(c, from: try snapshot([a, entry("b", playable: false), c, d])).upcomingReferences(mode: .sequential)
            == [d.reference, a.reference]
        checks["loopAndNoSessionHaveNoUpcomingItems"] = model.upcomingReferences(mode: .loop).isEmpty
            && empty.upcomingReferences(mode: .sequential).isEmpty
        var pendingRandom = start()
        let randomCandidate = pendingRandom.proposeAdvance(mode: .random, cause: .timer, chooseIndex: { $0 - 1 })!
        pendingRandom.stage(randomCandidate, ticket: ticket(.video))
        checks["queueShowsAdmittedCandidateFirstWithoutReplacingPlayingItem"] =
            pendingRandom.upcomingReferences(mode: .random) == [d.reference, b.reference, c.reference]
            && pendingRandom.committed?.reference == a.reference
        checks["manualChangeWhileLoopingShowsTheAdmittedItem"] = pendingRandom.upcomingReferences(mode: .loop) == [d.reference]
        var filtered = start()
        var differentQuery = WallpaperLibraryQueryState()
        differentQuery.search = "other"
        let otherSelection = try Sequence.Snapshot(source: source, revision: 2, entries: [d], sourceQuery: differentQuery)
        let otherProposal = filtered.proposeSelection(d.reference, from: otherSelection)!
        filtered.stage(otherProposal, ticket: ticket(.video))
        checks["queueDoesNotMixPendingSelectionFromAnotherFilter"] = filtered.upcomingReferences(mode: .sequential)
            == [b.reference, c.reference, d.reference]
        let proposal = model.proposeAdvance(policy: .adjacent, mode: .random, chooseIndex: { _ in 3 })!
        checks["explicitAdjacentPolicyRetainsListOrderInRandomMode"] = proposal.entry == b
        let badRuntime = ticket(.web)
        checks["wrongRuntimeCannotAttachOriginalTicketToProposal"] = !model.stage(proposal, ticket: badRuntime) && model.pending == nil
        let bTicket = ticket(.video)
        model.stage(proposal, ticket: bTicket)
        checks["prepareDoesNotChangeSourceCursorOrHistory"] = model.committed == old && model.backHistory == oldBack && model.forwardHistory.isEmpty
        checks["pendingSuppressesTimerEndedAndRepeatedAdvance"] = model.proposeAdvance(mode: .random, cause: .timer, chooseIndex: { _ in 0 }) == nil
            && model.proposeAdvance(mode: .sequential, cause: .ended, chooseIndex: { _ in 0 }) == nil
        checks["lateFailureCannotClearCurrentPending"] = !model.fail(ticket(.video)) && model.pending?.ticket == bTicket
        let committedB = model.commit(bTicket)!
        checks["onlyRealCommitUpdatesCursorAndSuccessfulBackHistory"] = model.committed?.reference == b.reference && model.backHistory == [a.reference]
            && committedB.ticket == bTicket && committedB.cause == .manualNavigation && committedB.shouldRecordRecent
        checks["duplicateSelectionCommitDoesNotPublishNewSuccess"] = model.commit(bTicket) == nil
        _ = commit(&model, model.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })!)
        checks["successHistoryKeepsActualVisitOrder"] = model.committed?.reference == c.reference && model.backHistory == [a.reference, b.reference]
        let backProposal = model.proposeAdvance(.previous, policy: .randomHistory, mode: .random, chooseIndex: { _ in 0 })!
        let beforeBack = model.backHistory
        let backTicket = ticket(.video)
        model.stage(backProposal, ticket: backTicket)
        checks["randomPreviousDoesNotPopUntilSuccessfulCommit"] = backProposal.entry == b && model.backHistory == beforeBack && model.forwardHistory.isEmpty
        model.fail(backTicket)
        checks["failedRandomHistoryLeavesBothCommittedStacksUntouched"] = model.backHistory == beforeBack && model.forwardHistory.isEmpty && model.committed?.reference == c.reference
        _ = commit(&model, model.proposeAdvance(.previous, policy: .randomHistory, mode: .random, chooseIndex: { _ in 0 })!)
        checks["successfulRandomBackPushesCurrentToForwardOnly"] = model.committed?.reference == b.reference && model.backHistory == [a.reference] && model.forwardHistory == [c.reference]
        let forwardProposal = model.proposeAdvance(.next, policy: .randomHistory, mode: .random, chooseIndex: { _ in 0 })!
        checks["randomNextConsumesForwardBeforeSampling"] = forwardProposal.entry == c
        _ = commit(&model, forwardProposal)
        checks["forwardCommitRestoresSuccessfulBackBranch"] = model.backHistory == [a.reference, b.reference] && model.forwardHistory.isEmpty
        _ = commit(&model, model.proposeAdvance(.previous, policy: .randomHistory, mode: .random, chooseIndex: { _ in 0 })!)
        _ = commit(&model, model.proposeSelection(a.reference, from: all)!)
        checks["explicitSelectionResetsForwardBranchOnlyAtCommit"] = model.forwardHistory.isEmpty && model.backHistory == [b.reference]
        do {
            var switching = start()
            for _ in 0..<2 { _ = commit(&switching, switching.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })!) }
            _ = commit(&switching, switching.proposeAdvance(.previous, policy: .randomHistory, mode: .random, chooseIndex: { _ in 0 })!)
            let newSource = try snapshot([d, b], 2, source: .page(.downloads))
            let staged = switching.proposeSelection(d.reference, from: newSource)!
            checks["aDifferentSourceDoesNotBorrowVisitsEvenWhenItContainsThePreviousWallpaper"] =
                switching.backHistory == [a.reference] && switching.forwardHistory == [c.reference]
                && commit(&switching, staged).source == newSource.source
                && switching.committed?.snapshot == newSource
                && switching.backHistory.isEmpty && switching.forwardHistory.isEmpty
            let sameSource = try snapshot([a, entry("d", playable: false), b], 3, source: newSource.source)
            _ = commit(&switching, switching.proposeSelection(a.reference, from: sameSource)!)
            checks["sameSourceReselectionStillRetainsItsPreviousMemberWhenTemporarilyUnavailable"] =
                switching.backHistory == [d.reference] && switching.forwardHistory.isEmpty
        }
        let repeated = commit(&model, model.proposeSelection(a.reference, from: all)!)
        checks["explicitSameContentNewTicketRecordsRecentAgain"] = repeated.shouldRecordRecent && model.committed?.reference == a.reference
        let beforeRecovery = model.committed!, historyBeforeRecovery = model.backHistory
        let another = model.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })!
        let newer = ticket(.video)
        model.stage(another, ticket: newer)
        let recovery = model.commit(beforeRecovery.ticket, recovery: true)
        checks["oldCommittedRecoveryCannotConsumeNewerPendingOrWriteRecent"] = recovery?.shouldRecordRecent == false && recovery?.isRecovery == true
            && model.pending?.ticket == newer && model.committed == beforeRecovery && model.backHistory == historyBeforeRecovery
        model.cancel(newer)
        for _ in 0..<25 { _ = commit(&model, model.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })!) }
        checks["successHistoryHasOriginalTenItemBound"] = model.backHistory.count == 10 && Sequence.historyLimit == 10
        var withoutHistory = start()
        let fallbackPrevious = withoutHistory.proposeAdvance(.previous, policy: .randomHistory, mode: .random, chooseIndex: { _ in 0 })!
        checks["exhaustedRandomBackUsesSequentialPrevious"] = fallbackPrevious.entry == d
        _ = commit(&withoutHistory, fallbackPrevious)
        let randomized = withoutHistory.proposeAdvance(.next, policy: .randomHistory, mode: .random, chooseIndex: { $0 - 1 })!
        checks["forwardExhaustionUsesInjectedRandomChoice"] = randomized.entry == c

        do {
            var shuffled = start()
            _ = commit(&shuffled, shuffled.proposeAdvance(mode: .sequential, chooseIndex: { _ in -1 })!)
            _ = commit(&shuffled, shuffled.proposeAdvance(.previous, policy: .randomHistory, mode: .random, chooseIndex: { _ in -1 })!)
            var drawn: [Int] = []
            let first = shuffled.proposeAdvance(.next, policy: .randomHistory, mode: .random) { drawn.append($0); return 0 }!
            let historic = ticket(.video)
            shuffled.stage(first, ticket: historic)
            let second = shuffled.retryAfterFailure(historic) { drawn.append($0); return 1 }!
            let random = ticket(.video)
            shuffled.stage(second, ticket: random)
            let ignored = shuffled.retryAfterFailure(historic) { drawn.append($0); return 0 }
            let third = shuffled.retryAfterFailure(random) { drawn.append($0); return 0 }!
            let final = ticket(.video)
            shuffled.stage(third, ticket: final)
            let exhausted = shuffled.retryAfterFailure(final) { drawn.append($0); return 0 }
            checks["shuffleFailureRetiresHistoryThenDropsOnlyTheChosenRank"] = first.entry == b && second.entry == d
                && third.entry == c && ignored == nil && exhausted == nil && drawn == [2, 1]
                && shuffled.forwardHistory == [b.reference] && shuffled.committed?.reference == a.reference && shuffled.isExhausted

            var invalid = start()
            let preRetry = invalid.proposeAdvance(mode: .random, cause: .timer, chooseIndex: { _ in 1 })!
            let preRetryTicket = ticket(.video)
            invalid.stage(preRetry, ticket: preRetryTicket)
            let cached = invalid.retryAfterFailure(preRetryTicket, chooseIndex: { _ in 1 })!
            let cachedTicket = ticket(.video)
            invalid.stage(cached, ticket: cachedTicket)
            let bad = invalid.retryAfterFailure(cachedTicket) { $0 }
            checks["invalidReadOfRetainedRanksDoesNotFallback"] = bad == nil && invalid.isExhausted
                && invalid.pending == nil && invalid.committed?.reference == a.reference

            var revoked = start()
            let oldPick = revoked.proposeAdvance(mode: .random, cause: .timer, chooseIndex: { _ in 0 })!
            let oldTicket = ticket(.video)
            revoked.stage(oldPick, ticket: oldTicket)
            let suspended = revoked.retryAfterFailure(oldTicket, chooseIndex: { _ in 0 })!
            let suspendedTicket = ticket(.video)
            revoked.stage(suspended, ticket: suspendedTicket)
            revoked.updateSource(try snapshot([a, d, c], 2), reason: .explicitMembers)
            let stale = revoked.retryAfterFailure(suspendedTicket, chooseIndex: { _ in 0 })
            checks["sourceEditDiscardsEarlierShuffleRanks"] = stale == nil && revoked.pending == nil
                && revoked.proposeAdvance(mode: .random, cause: .timer, chooseIndex: { _ in 0 })?.entry == d
        }

        do {
            let revised = Sequence.Entry(reference: d.reference, runtime: .scene, isPlayable: true,
                                         resourceRevision: "replacement")
            var choices = start(a, from: try snapshot([a, entry("b", playable: false), c, revised]))
            var counts: [Int] = []
            let pick = choices.proposeAdvance(mode: .random, cause: .timer) { count in
                counts.append(count)
                return count - 1
            }!
            let selectedTicket = ticket(.scene)
            let staged = choices.stage(pick, ticket: selectedTicket)
            let retry = choices.retryAfterFailure(selectedTicket) { count in
                counts.append(count)
                return 0
            }
            checks["randomRanksKeepEntryAndVisitOnlyEligiblePositions"] = staged && pick.entry == revised
                && retry?.entry == c && counts == [2, 1] && choices.committed?.reference == a.reference
        }

        do {
            let visits = (0..<12).map { entry("visit-\($0)") }
            var edited = start(visits[0], from: try snapshot(visits))
            for _ in 0..<10 { _ = commit(&edited, edited.proposeAdvance(mode: .sequential, chooseIndex: { _ in -1 })!) }
            let next = edited.proposeAdvance(mode: .sequential, chooseIndex: { _ in -1 })!
            let pending = ticket(.video)
            let staged = edited.stage(next, ticket: pending)
            var surviving = visits
            surviving[5] = entry("visit-5", playable: false)
            surviving.remove(at: 2)
            let unvisited = (0..<80).map { entry("extra-\($0)") }
            edited.updateSource(try snapshot(surviving + unvisited, 2), reason: .explicitMembers, targetTicket: pending)
            checks["historyPrunesAbsentBeforeLimitButRetainsUnavailableVisits"] = staged
                && edited.commit(pending)?.reference == visits[11].reference
                && edited.backHistory == surviving.dropLast().map(\.reference)
        }

        do {
            var cleared = start()
            _ = commit(&cleared, cleared.proposeAdvance(mode: .sequential, chooseIndex: { _ in -1 })!)
            let next = cleared.proposeAdvance(mode: .sequential, chooseIndex: { _ in -1 })!
            let pending = ticket(.video)
            let staged = cleared.stage(next, ticket: pending)
            cleared.updateSource(try snapshot([], 2), reason: .explicitMembers, targetTicket: pending)
            let accepted = cleared.commit(pending)
            checks["emptySourceSettlesAdmittedIdentityWithoutHistoryOrSuccessor"] = staged
                && accepted?.reference == c.reference && cleared.committed?.snapshot.entries.isEmpty == true
                && cleared.backHistory.isEmpty && cleared.forwardHistory.isEmpty
                && cleared.upcomingReferences(mode: .sequential).isEmpty
                && cleared.proposeAdvance(mode: .sequential, chooseIndex: { _ in -1 }) == nil
        }

        var revisited = start()
        for index in [0, 0, 1, 2] {
            _ = commit(&revisited, revisited.proposeAdvance(mode: .random, cause: .timer, chooseIndex: { _ in index })!)
        }
        revisited.updateSource(try snapshot([a, b, entry("c", playable: false), d], 2), reason: .availability)
        let latestVisit = revisited.proposeAdvance(.previous, policy: .randomHistory, mode: .random, chooseIndex: { _ in -1 })!
        _ = commit(&revisited, latestVisit)
        checks["historyUsesLatestRepeatedVisitAfterUnavailableTail"] =
            latestVisit.entry == a && revisited.backHistory == [a.reference, b.reference] && revisited.forwardHistory == [d.reference]

        var failed = start()
        let failedOriginal = failed.committed!, failedHistory = failed.backHistory
        let firstAttempt = failed.proposeAdvance(mode: .sequential, cause: .timer, chooseIndex: { _ in 0 })!
        let firstTicket = ticket(.video)
        failed.stage(firstAttempt, ticket: firstTicket)
        let secondAttempt = failed.retryAfterFailure(firstTicket, chooseIndex: { _ in 0 })!
        let secondTicket = ticket(.video)
        failed.stage(secondAttempt, ticket: secondTicket)
        checks["automaticFailureSkipsWithinOriginalSourceWithoutCommitting"] = firstAttempt.entry == b && secondAttempt.entry == c
            && failed.committed == failedOriginal && failed.backHistory == failedHistory
        checks["oldCandidateFailureDoesNotChangeNextAttempt"] = failed.retryAfterFailure(firstTicket, chooseIndex: { _ in 0 }) == nil && failed.pending?.ticket == secondTicket
        let thirdAttempt = failed.retryAfterFailure(secondTicket, chooseIndex: { _ in 0 })!
        let thirdTicket = ticket(.video)
        failed.stage(thirdAttempt, ticket: thirdTicket)
        checks["failureRoundVisitsEachOtherCandidateAtMostOnce"] = thirdAttempt.entry == d && failed.retryAfterFailure(thirdTicket, chooseIndex: { _ in 0 }) == nil
            && failed.isExhausted && failed.committed == failedOriginal && failed.backHistory == failedHistory
        checks["allFailedBlocksAutomaticRetryUntilExplicitActionOrResourceChange"] = failed.proposeAdvance(mode: .random, cause: .timer, chooseIndex: { _ in 0 }) == nil
        let exhaustedGeneration = failed.rotationGeneration
        failed.updateSource(try snapshot(all.entries, 2), reason: .availability)
        checks["unchangedResourceRefreshCannotReviveExhaustedRound"] = failed.isExhausted && failed.rotationGeneration == exhaustedGeneration
            && failed.proposeAdvance(mode: .sequential, cause: .timer, chooseIndex: { _ in 0 }) == nil
        var onlyCurrentChanged = failed
        let replacedA = Sequence.Entry(reference: a.reference, runtime: .video, isPlayable: true, resourceRevision: "current-v2")
        onlyCurrentChanged.updateSource(try snapshot([replacedA, b, c, d], 3), reason: .availability)
        checks["healthyCurrentVersionChangeCannotReviveOtherFailedCandidates"] = onlyCurrentChanged.isExhausted
        var resourceRevived = failed
        let replacedB = Sequence.Entry(reference: b.reference, runtime: .video, isPlayable: true, resourceRevision: "published-v2")
        resourceRevived.updateSource(try snapshot([a, replacedB, c, d], 3), reason: .availability)
        checks["newPublishedResourceVersionPermitsOneNewBoundedRound"] = !resourceRevived.isExhausted
            && resourceRevived.proposeAdvance(mode: .sequential, cause: .timer, chooseIndex: { _ in 0 })?.entry == replacedB
        let unavailable = Sequence.Entry(reference: b.reference, runtime: .video, isPlayable: false, resourceRevision: "missing-v2")
        var unavailableRefresh = failed
        unavailableRefresh.updateSource(try snapshot([a, unavailable, c, d], 3), reason: .availability)
        checks["unavailableResourceMetadataCannotReviveAnExhaustedRound"] = unavailableRefresh.isExhausted
            && unavailableRefresh.committed?.snapshot.entries[1] == unavailable
        unavailableRefresh.updateSource(try snapshot([a, b, c, d], 4), reason: .availability)
        checks["newlyPlayableCandidateRearmsTheOriginalExhaustedRound"] = !unavailableRefresh.isExhausted
            && unavailableRefresh.proposeAdvance(mode: .sequential, cause: .timer, chooseIndex: { _ in 0 })?.entry == b
        var activeRefresh = start()
        let activeAdvance = activeRefresh.proposeAdvance(mode: .sequential, cause: .timer, chooseIndex: { _ in 0 })!
        let activeTicket = ticket(.video)
        precondition(activeRefresh.stage(activeAdvance, ticket: activeTicket))
        let activeGeneration = activeRefresh.rotationGeneration
        activeRefresh.updateSource(try snapshot([replacedA, b, c, d], 3), reason: .availability)
        checks["activeRefreshStillAppliesCurrentResourceAndSettlesTheAdmittedTicket"] = !activeRefresh.isExhausted
            && activeRefresh.rotationGeneration != activeGeneration && activeRefresh.pending?.ticket == activeTicket
            && activeRefresh.committed?.snapshot.entries.first == replacedA
            && activeRefresh.commit(activeTicket)?.reference == b.reference
            && activeRefresh.committed?.snapshot.entries.first == replacedA
        let explicitRetry = failed.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })!
        checks["explicitManualRetryStartsNewBoundedRound"] = explicitRetry.entry == b
        let retryTicket = ticket(.video)
        failed.stage(explicitRetry, ticket: retryTicket)
        failed.cancel(retryTicket)

        var edited = start()
        let preparingB = edited.proposeAdvance(mode: .sequential, cause: .timer, chooseIndex: { _ in 0 })!
        let preparingTicket = ticket(.video)
        edited.stage(preparingB, ticket: preparingTicket)
        edited.updateSource(try snapshot([a, c, d], 2), reason: .explicitMembers)
        checks["memberEditDoesNotCancelAlreadyAdmittedOriginalTicket"] = edited.pending?.ticket == preparingTicket && edited.committed?.reference == a.reference
        _ = edited.commit(preparingTicket)
        checks["pendingSuccessCannotOverwriteNewerMemberSnapshot"] = edited.committed?.reference == b.reference && edited.committed?.snapshot.revision == 2
            && edited.committed?.snapshot.entries.map(\.reference) == [a.reference, c.reference, d.reference] && edited.committed?.cursor == nil
        edited.updateSource(all, reason: .explicitMembers)
        checks["lateLowerRevisionCannotRestoreDeletedMembers"] = edited.committed?.snapshot.revision == 2 && edited.committed?.snapshot.entries.map(\.reference) == [a.reference, c.reference, d.reference]
        var removedQueue = edited
        let admittedAfterRemoval = removedQueue.proposeAdvance(.previous, mode: .sequential, chooseIndex: { _ in -1 })!
        removedQueue.stage(admittedAfterRemoval, ticket: ticket(.video))
        removedQueue.updateSource(try snapshot([entry("c", playable: false), d, entry("new")], 3), reason: .explicitMembers)
        checks["removedQueuePinsAdmittedFirstSkipsUnavailableAndAppendsNewMembers"] =
            removedQueue.upcomingReferences(mode: .sequential) == [a.reference, d.reference, ref("new")]
        // After two explicit edits, directions retain independent history.
        // The old ring gave next=[c,d,a] and previous=[a,d,c].
        var twoRemovals = start(b)
        let inserted = entry("brand-new")
        twoRemovals.updateSource(try snapshot([inserted, d, a, c], 2), reason: .explicitMembers)
        checks["removedAnchorUsesCircularSurvivorsBeforeNewListOrder"] =
            twoRemovals.upcomingReferences(mode: .sequential) == [c, d, a, inserted].map(\.reference)
        let latest = entry("newest")
        twoRemovals.updateSource(try snapshot([latest, inserted, d, c], 3), reason: .explicitMembers)
        var priorDirection = twoRemovals
        checks["secondEditPreservesEachOwnRemovalBoundaryBeforeFurtherInserts"] =
            twoRemovals.upcomingReferences(mode: .sequential) == [c, d, inserted, latest].map(\.reference)
            && priorDirection.proposeAdvance(.previous, mode: .sequential, chooseIndex: { _ in -1 })?.entry == d
        // A removal can leave the prior and next directions mirrored. A later
        // insertion splits their boundaries; removing it recovers the same value
        // as the direct pure-removal history, retaining no new source member.
        var firstRemoval = start(b)
        firstRemoval.updateSource(try snapshot([a, c, d], 2), reason: .explicitMembers)
        var reorderedSurvivors = firstRemoval
        reorderedSurvivors.updateSource(try snapshot([a, d], 4), reason: .explicitMembers)
        var reinserted = firstRemoval
        reinserted.updateSource(try snapshot([inserted, a, c, d], 3), reason: .explicitMembers)
        var divergentPrevious = reinserted
        checks["firstInsertionFromRemovedCursorPreservesBothIndependentBoundaries"] =
            reinserted.upcomingReferences(mode: .sequential) == [c, d, a, inserted].map(\.reference)
            && divergentPrevious.proposeAdvance(.previous, mode: .sequential, chooseIndex: { _ in 0 })?.entry == a
        reinserted.updateSource(try snapshot([a, d], 4), reason: .explicitMembers)
        var recombinedPrevious = reinserted
        checks["removingInsertedMembersRecoversExactlyTheSameCommittedBoundary"] =
            reinserted.committed == reorderedSurvivors.committed
            && reinserted.upcomingReferences(mode: .sequential) == [d.reference, a.reference]
            && recombinedPrevious.proposeAdvance(.previous, mode: .sequential, chooseIndex: { _ in 0 })?.entry == a
        var emptyRemovedCursor = firstRemoval
        emptyRemovedCursor.updateSource(try snapshot([], 3), reason: .explicitMembers)
        emptyRemovedCursor.updateSource(try snapshot([inserted, d], 4), reason: .explicitMembers)
        var repopulatedPrevious = emptyRemovedCursor
        checks["emptyRemovedCursorStartsBothDirectionsInTheNewListOrder"] =
            emptyRemovedCursor.committed?.reference == b.reference && emptyRemovedCursor.committed?.cursor == nil
            && emptyRemovedCursor.upcomingReferences(mode: .sequential) == [inserted.reference, d.reference]
            && repopulatedPrevious.proposeAdvance(.previous, mode: .sequential, chooseIndex: { _ in 0 })?.entry == d
        let unrelatedRows = (0..<80).map { entry("other-\($0)") }
        var tinySubset = start(b, from: try snapshot([a, b, c] + unrelatedRows + [d]))
        tinySubset.updateSource(try snapshot([d, c], 2), reason: .explicitMembers)
        var reverseSubset = tinySubset
        checks["bothDirectionsKeepSparseSurvivingCircleIndependentOfNewOrder"] =
            tinySubset.upcomingReferences(mode: .sequential) == [c.reference, d.reference]
            && reverseSubset.proposeAdvance(.previous, mode: .sequential, chooseIndex: { _ in -1 })?.entry == d
        var endedAfterRemoval = edited
        checks["removedCurrentVideoEndedStillUsesResolvedSuccessor"] = endedAfterRemoval.proposeAdvance(mode: .sequential, cause: .ended, chooseIndex: { _ in 0 })?.entry == c
        let successor = edited.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })!
        checks["removedCurrentKeepsOutputAndChoosesResolvedSuccessor"] = successor.entry == c
        let successorTicket = ticket(.video)
        edited.stage(successor, ticket: successorTicket)
        edited.fail(successorTicket)
        let predecessor = edited.proposeAdvance(.previous, mode: .sequential, chooseIndex: { _ in 0 })!
        checks["removedCurrentRetainsResolvedPreviousBoundary"] = predecessor.entry == a
        let predecessorTicket = ticket(.video)
        edited.stage(predecessor, ticket: predecessorTicket)
        edited.cancel(predecessorTicket)
        var changedDuringFailure = start()
        let obsolete = changedDuringFailure.proposeAdvance(mode: .sequential, cause: .timer, chooseIndex: { _ in 0 })!
        let obsoleteTicket = ticket(.video)
        changedDuringFailure.stage(obsolete, ticket: obsoleteTicket)
        changedDuringFailure.updateSource(try snapshot([a, d], 3), reason: .explicitMembers)
        checks["revisionChangeRevokesOldVisitedRoundWithoutGlobalRetry"] = changedDuringFailure.retryAfterFailure(obsoleteTicket, chooseIndex: { _ in 0 }) == nil && changedDuringFailure.pending == nil
        checks["newRoundUsesOnlyLatestExplicitMembers"] = changedDuringFailure.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })?.entry == d
        var detached = start(b)
        detached.updateSource(try snapshot([], 2), reason: .sourceDeleted)
        checks["deletedPlaylistKeepsSessionSnapshotWithoutLibraryFallback"] = detached.committed?.isDetached == true && detached.committed?.snapshot.entries == all.entries
            && detached.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })?.entry == c
        detached.updateSource(try snapshot([a, b, entry("c", playable: false), d], 3), reason: .availability)
        checks["detachedSnapshotStillReceivesResourceAvailability"] = detached.committed?.snapshot.entries.first(where: { $0.reference == c.reference })?.isPlayable == false
        var reloadedDetached = start(b)
        reloadedDetached.updateSource(try snapshot([], 2), reason: .sourceDeleted)
        let reload = reloadedDetached.proposeSelection(b.reference, from: all, cause: .settingsReload)!
        let reloadTicket = ticket(.video)
        reloadedDetached.stage(reload, ticket: reloadTicket)
        reloadedDetached.updateSource(try snapshot([b, d], 3), reason: .explicitMembers)
        let reloadCommit = reloadedDetached.commit(reloadTicket)
        checks["settingsReloadKeepsDeletedSourceDetachedAndRetainsItsEntries"] = reloadCommit?.shouldRecordRecent == false
            && reloadedDetached.committed?.isDetached == true && reloadedDetached.committed?.snapshot.entries == all.entries
        var reloadedRemoved = start(b)
        let remaining = try snapshot([a, c, d], 2)
        reloadedRemoved.updateSource(remaining, reason: .explicitMembers)
        let removedReload = reloadedRemoved.proposeSelection(b.reference, from: all, cause: .settingsReload)
        let removedTicket = ticket(.video)
        if let removedReload { reloadedRemoved.stage(removedReload, ticket: removedTicket) }
        let removedCommit = reloadedRemoved.commit(removedTicket)
        var previousAfterReload = reloadedRemoved
        checks["settingsReloadRetainsRemovedCurrentSourceAndNavigationBoundary"] =
            removedReload?.entry.reference == b.reference && removedCommit?.shouldRecordRecent == false
            && reloadedRemoved.committed?.snapshot == remaining
            && reloadedRemoved.proposeAdvance(.next, mode: .sequential, chooseIndex: { _ in 0 })?.entry == c
            && previousAfterReload.proposeAdvance(.previous, mode: .sequential, chooseIndex: { _ in 0 })?.entry == a
        var recent = start(b, from: try snapshot([a, b, c], source: .page(.recent)))
        recent.updateSource(try snapshot([b, a, c], 2, source: .page(.recent)), reason: .recentSuccessReorder)
        checks["recentSuccessfulMoveToFrontDoesNotReorderActiveSnapshot"] = recent.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })?.entry == c
        do {
            let input = try snapshot([a, b, c, d])
            var shifted = start(c, from: input)
            let moved = try snapshot([c, a, b, d], 2)
            shifted.updateSource(moved, reason: .explicitMembers)
            var earlier = shifted
            checks["manual-cursor-rechecks-the-position-after-an-explicit-reorder"] = shifted.committed?.cursor == 0
                && shifted.proposeAdvance(.next, mode: .sequential, chooseIndex: { _ in -1 })?.entry == a
                && earlier.proposeAdvance(.previous, mode: .sequential, chooseIndex: { _ in -1 })?.entry == d

            var inFlight = start(a, from: input)
            let proposal = inFlight.proposeAdvance(.next, mode: .sequential, chooseIndex: { _ in -1 })!
            let movedTicket = ticket(.video)
            precondition(inFlight.stage(proposal, ticket: movedTicket))
            inFlight.updateSource(try snapshot([d, a, c, b], 2), reason: .explicitMembers)
            checks["admitted-commit-finds-the-same-id-in-the-new-snapshot"] =
                inFlight.commit(movedTicket)?.reference == b.reference && inFlight.committed?.cursor == 3
                && inFlight.proposeAdvance(.next, mode: .sequential, chooseIndex: { _ in -1 })?.entry == d

            var pending = start(d, from: input)
            let next = pending.proposeAdvance(.next, mode: .sequential, chooseIndex: { _ in -1 })!
            let rejected = ticket(.video)
            precondition(pending.stage(next, ticket: rejected))
            let retry = pending.retryAfterFailure(rejected, chooseIndex: { _ in -1 })!
            let cancelled = ticket(.video)
            precondition(pending.stage(retry, ticket: cancelled))
            let didCancel = pending.cancel(cancelled)
            let retryStillLate = pending.retryAfterFailure(cancelled, chooseIndex: { _ in -1 }) == nil
            let updated = try snapshot([entry("a", playable: false), b, c, d], 2)
            pending.updateSource(updated, reason: .availability)
            checks["cancel-after-wrap-failure-does-not-move-the-committed-cursor"] =
                next.entry == a && retry.entry == b && didCancel && retryStillLate && pending.committed?.cursor == 3
                && pending.proposeAdvance(.next, mode: .sequential, chooseIndex: { _ in -1 })?.entry == b
        }
        var availability = start()
        let beforeResourceGeneration = availability.rotationGeneration
        availability.updateSource(try snapshot([a, entry("b", playable: false), c, d, entry("foreign")], 4), reason: .availability)
        checks["resourceRefreshCannotAppendForeignMembers"] = availability.committed?.snapshot.entries.map(\.reference) == all.entries.map(\.reference)
            && availability.proposeAdvance(mode: .sequential, expectedGeneration: beforeResourceGeneration, chooseIndex: { _ in 0 }) == nil
            && availability.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })?.entry == c
        var sharedRefresh = start()
        let captured = try Sequence.Snapshot(source: source, revision: 1, entries: [d, b, entry("pending-only")],
            sourceQuery: .init(search: "captured"))
        let capturedProposal = sharedRefresh.proposeSelection(d.reference, from: captured)!
        let capturedTicket = ticket(.video)
        sharedRefresh.stage(capturedProposal, ticket: capturedTicket)
        sharedRefresh.updateSource(try snapshot([d, c, a, entry("foreign")], 2), reason: .availability)
        checks["sharedRefreshPreservesCommittedOrderAndMissingMembers"] = sharedRefresh.committed?.snapshot.entries
            == [a, entry("b", playable: false), c, d] && sharedRefresh.pending?.ticket == capturedTicket
        _ = sharedRefresh.commit(capturedTicket)
        checks["sharedRefreshKeepsPendingQueryAndIndependentMissingMembers"] = sharedRefresh.committed?.snapshot.entries
            == [d, entry("b", playable: false), entry("pending-only", playable: false)]
            && sharedRefresh.committed?.snapshot.sourceQuery == captured.sourceQuery && sharedRefresh.committed?.snapshot.revision == 2
        var scoped = start(from: try snapshot([a], source: .single(a.reference)))
        checks["singleItemOrEmptySourceNeverEscapesToOtherLibrary"] = scoped.proposeAdvance(mode: .random, cause: .timer, chooseIndex: { _ in 0 }) == nil
        var invalidChoice = start()
        let beforeInvalid = invalidChoice.committed
        checks["invalidRandomIndexDoesNotClampOrPickArbitraryFallback"] = invalidChoice.proposeAdvance(mode: .random, cause: .timer, chooseIndex: { _ in -1 }) == nil && invalidChoice.committed == beforeInvalid
        var loop = start()
        checks["loopNeverInventsAutomaticOrEndedAdvance"] = loop.proposeAdvance(mode: .loop, cause: .timer, chooseIndex: { _ in 0 }) == nil
            && loop.proposeAdvance(mode: .loop, cause: .ended, chooseIndex: { _ in 0 }) == nil
        checks["loopManualAdjacentRemainsAvailable"] = loop.proposeAdvance(mode: .loop, chooseIndex: { _ in 0 })?.entry == b
        let still = entry("still", .systemStill)
        var staticSession = start(still, from: try snapshot([still, a]))
        checks["staticImageDoesNotPretendToHaveNaturalEnded"] = staticSession.proposeAdvance(mode: .sequential, cause: .ended, chooseIndex: { _ in 0 }) == nil
        var unavailableHistory = start()
        _ = commit(&unavailableHistory, unavailableHistory.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })!)
        _ = commit(&unavailableHistory, unavailableHistory.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })!)
        unavailableHistory.updateSource(try snapshot([a, entry("b", playable: false), c, d], 2), reason: .availability)
        let skipUnavailable = unavailableHistory.proposeAdvance(.previous, policy: .randomHistory, mode: .random, chooseIndex: { _ in 0 })!
        let skipTicket = ticket(.video)
        unavailableHistory.stage(skipUnavailable, ticket: skipTicket)
        unavailableHistory.fail(skipTicket)
        checks["unavailableHistorySkippedWithoutPrematureStackMutation"] = skipUnavailable.entry == a && unavailableHistory.backHistory == [a.reference, b.reference]
        var stopped = start()
        let stale = stopped.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })!
        let staleTicket = ticket(.video)
        stopped.stage(stale, ticket: staleTicket)
        let stoppedGeneration = stopped.rotationGeneration
        stopped.stop()
        stopped.updateSource(all, reason: .availability)
        checks["stopRevokesPendingSuccessFailureAndQueuedAdvance"] = stopped.rotationGeneration != stoppedGeneration && stopped.committed == nil && stopped.pending == nil
            && stopped.commit(staleTicket) == nil && !stopped.fail(staleTicket) && !stopped.stage(stale, ticket: staleTicket)
            && stopped.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 }) == nil
        checks["settingsOrAutomaticCauseCannotRecreateStoppedSession"] = stopped.proposeSelection(a.reference, from: all, cause: .settingsReload) == nil
            && stopped.proposeSelection(a.reference, from: all, cause: .timer) == nil && stopped.proposeSelection(a.reference, from: all, cause: .ended) == nil
        checks["lateRestoreGenerationCannotRecreateStoppedSession"] = stopped.proposeSelection(a.reference, from: all, cause: .restore, expectedGeneration: stoppedGeneration) == nil
        for cause in [WallpaperPlaybackCause.restore, .settingsReload] {
            var restored = cause == .restore ? Sequence() : start()
            let event = commit(&restored, restored.proposeSelection(a.reference, from: all, cause: cause)!)
            checks["internalCauseDoesNotCreateNewRecent-\(cause.rawValue)"] = !event.shouldRecordRecent && event.cause == cause
        }
        var settingsPending = start()
        let userPending = settingsPending.proposeSelection(b.reference, from: all)!
        let pendingUserTicket = ticket(.video)
        settingsPending.stage(userPending, ticket: pendingUserTicket)
        checks["settingsReloadCannotSupersedeNewerUserPending"] = settingsPending.proposeSelection(a.reference, from: all, cause: .settingsReload) == nil && settingsPending.pending?.ticket == pendingUserTicket
        // A new source can change synchronously while the original Manager
        // accepts an intent, before its ticket is staged in this pure value.
        let otherSource = Sequence.Source.page(.playlist(UUID()))
        let otherSnapshot = try snapshot([b, c], source: otherSource)
        var reservedEdit = start()
        let reservedOriginal = reservedEdit.committed!
        let reservedProposal = reservedEdit.proposeSelection(b.reference, from: otherSnapshot)!
        let reservedGeneration = reservedEdit.rotationGeneration
        reservedEdit.updateSource(try snapshot([c], 2, source: otherSource), reason: .explicitMembers)
        checks["differentSourceMemberEditRevokesUnstagedReservation"] = reservedEdit.rotationGeneration != reservedGeneration
            && !reservedEdit.stage(reservedProposal, ticket: ticket(.video)) && reservedEdit.pending == nil
            && reservedEdit.committed == reservedOriginal
        var reservedOffline = start()
        let offlineProposal = reservedOffline.proposeSelection(b.reference, from: otherSnapshot)!
        reservedOffline.updateSource(try snapshot([entry("b", playable: false), c], 2, source: otherSource), reason: .availability)
        checks["differentSourceResourceLossRevokesUnstagedReservation"] = !reservedOffline.stage(offlineProposal, ticket: ticket(.video))
            && reservedOffline.committed?.reference == a.reference
        var reservedDeleted = start()
        let deletedProposal = reservedDeleted.proposeSelection(b.reference, from: otherSnapshot)!
        reservedDeleted.updateSource(try snapshot([], 2, source: otherSource), reason: .sourceDeleted)
        checks["differentSourceDeletionRevokesUnstagedReservationWithoutDetachingOldSource"] = !reservedDeleted.stage(deletedProposal, ticket: ticket(.video))
            && reservedDeleted.committed?.reference == a.reference && reservedDeleted.committed?.isDetached == false
        var reservedHeartbeat = start()
        let heartbeatProposal = reservedHeartbeat.proposeSelection(b.reference, from: otherSnapshot)!
        let heartbeatGeneration = reservedHeartbeat.rotationGeneration
        reservedHeartbeat.updateSource(try snapshot([b, c], 2, source: otherSource), reason: .availability)
        checks["sameResourceFactsKeepUnstagedReservationAndGeneration"] = reservedHeartbeat.rotationGeneration == heartbeatGeneration
            && reservedHeartbeat.stage(heartbeatProposal, ticket: ticket(.video))
        var reservedStale = start()
        let newestReserved = try snapshot([b, c], 4, source: otherSource)
        let currentProposal = reservedStale.proposeSelection(b.reference, from: newestReserved)!
        reservedStale.updateSource(try snapshot([c], 3, source: otherSource), reason: .explicitMembers)
        checks["olderDifferentSourceEditCannotRevokeNewerReservation"] = reservedStale.stage(currentProposal, ticket: ticket(.video))
        let types: [WallpaperRuntimeKind] = [.video, .web, .scene, .systemStill]
        let mixed = try snapshot(types.map { entry($0.rawValue, $0) })
        for from in types {
            for to in types where from != to {
                var directed = start(entry(from.rawValue, from), from: mixed)
                let selection = directed.proposeSelection(entry(to.rawValue, to).reference, from: mixed)!
                let result = commit(&directed, selection)
                checks["pureDirectedTypeTransition-\(from.rawValue)-to-\(to.rawValue)"] = result.reference == entry(to.rawValue, to).reference
                    && result.ticket.runtime == to && result.shouldRecordRecent && directed.committed?.reference == result.reference
            }
        }

        var failedOutput = start()
        let failedOutputOriginal = failedOutput.committed!
        let loopRecovery = failedOutput.proposeAdvance(mode: .loop, cause: .failureRecovery, chooseIndex: { _ in 0 })!
        let loopRecoveryTicket = ticket(.video)
        _ = failedOutput.stage(loopRecovery, ticket: loopRecoveryTicket)
        checks["lostLoopOutputMayTryBoundedSameSourceSuccessor"] = loopRecovery.entry == b
            && loopRecovery.snapshot.source == source && loopRecovery.cause == .failureRecovery
            && failedOutput.committed == failedOutputOriginal && failedOutput.backHistory.isEmpty
        let recoveredOutput = failedOutput.commit(loopRecoveryTicket)!
        checks["replacementAfterOutputLossRecordsOnlyActualNewSuccess"] = recoveredOutput.shouldRecordRecent
            && !recoveredOutput.isRecovery && recoveredOutput.cause == .failureRecovery
            && recoveredOutput.ticket == loopRecoveryTicket && failedOutput.committed?.reference == b.reference
        var exhaustedOutput = start(from: try snapshot([a, b, c]))
        var lostAttempt = exhaustedOutput.proposeAdvance(mode: .loop, cause: .failureRecovery, chooseIndex: { _ in 0 })!
        var attemptedLost: [WallpaperReference] = []
        while true {
            attemptedLost.append(lostAttempt.entry.reference)
            let t = ticket(lostAttempt.entry.runtime!)
            _ = exhaustedOutput.stage(lostAttempt, ticket: t)
            guard let next = exhaustedOutput.retryAfterFailure(t, chooseIndex: { _ in 0 }) else { break }
            lostAttempt = next
        }
        checks["lostOutputExhaustionNeverRetriesHealthyIdentityOrLeavesSource"] = attemptedLost == [b.reference, c.reference]
            && exhaustedOutput.isExhausted && exhaustedOutput.pending == nil
            && exhaustedOutput.committed?.reference == a.reference && exhaustedOutput.backHistory.isEmpty
            && exhaustedOutput.proposeAdvance(mode: .loop, cause: .failureRecovery, chooseIndex: { _ in 0 }) == nil
        var lostAfterStop = Sequence()
        checks["failureRecoveryCannotInventStoppedOrForeignSelection"] = lostAfterStop.proposeAdvance(mode: .loop,
            cause: .failureRecovery, chooseIndex: { _ in 0 }) == nil
            && lostAfterStop.proposeSelection(b.reference, from: all, cause: .failureRecovery) == nil
        var randomLost = start()
        checks["randomLostOutputUsesInjectedChoiceWithinSameSource"] = randomLost.proposeAdvance(mode: .random,
            cause: .failureRecovery, chooseIndex: { $0 - 1 })?.entry == d

        var randomRound = start()
        let randomRoundOriginal = randomRound.committed
        var randomSamples: [Int] = []
        var randomAttempt = randomRound.proposeAdvance(mode: .random, cause: .timer, chooseIndex: { count in
            randomSamples.append(count)
            return count - 1
        })
        var randomAttempts: [Sequence.Proposal] = []
        for _ in 0..<all.entries.count {
            guard let attempt = randomAttempt else { break }
            randomAttempts.append(attempt)
            let t = ticket(attempt.entry.runtime!)
            precondition(randomRound.stage(attempt, ticket: t))
            randomAttempt = randomRound.retryAfterFailure(t, chooseIndex: { count in
                randomSamples.append(count)
                return count - 1
            })
        }
        checks["automaticRandomFailuresExhaustOnlyRemainingSourceCandidates"] = randomAttempts.map(\.entry.reference) == [d.reference, c.reference, b.reference]
            && randomSamples == [3, 2, 1] && randomAttempt == nil && randomRound.isExhausted
            && randomAttempts.allSatisfy { $0.snapshot == all && $0.cause == .timer }
            && randomRound.committed == randomRoundOriginal && randomRound.pending == nil
            && randomRound.backHistory.isEmpty && randomRound.forwardHistory.isEmpty
            && randomRound.proposeAdvance(mode: .random, cause: .timer, chooseIndex: { _ in 0 }) == nil

        var filteredQuery = WallpaperLibraryQueryState()
        filteredQuery.search = "blue"
        filteredQuery.providers = [.videoLibrary, .steamWorkshop]
        filteredQuery.kinds = [.video, .scene]
        filteredQuery.ratings = [.safe, .unknown]
        filteredQuery.resolutions = [.portrait4k, .qhd]
        filteredQuery.sort = .name
        filteredQuery.preferredColumns = 3
        filteredQuery.scrollAnchor = a.reference
        filteredQuery.scrollOffset = -17.5
        filteredQuery.scrollAtTop = false
        let filteredSnapshot = try Sequence.Snapshot(source: source, revision: 1, entries: [a, c], sourceQuery: filteredQuery)
        var filteredSession = start(from: filteredSnapshot)
        let filteredOriginal = filteredSession.committed!
        checks["playbackSnapshotKeepsQueryWithoutViewOnlyState"] = filteredOriginal.snapshot.sourceQuery?.search == "blue"
            && filteredOriginal.snapshot.sourceQuery?.providers == [.videoLibrary, .steamWorkshop]
            && filteredOriginal.snapshot.sourceQuery?.kinds == [.video, .scene]
            && filteredOriginal.snapshot.sourceQuery?.ratings == [.safe, .unknown]
            && filteredOriginal.snapshot.sourceQuery?.resolutions == [.portrait4k, .qhd]
            && filteredOriginal.snapshot.sourceQuery?.sort == .name
            && filteredOriginal.snapshot.sourceQuery?.preferredColumns == 5 && filteredOriginal.snapshot.sourceQuery?.scrollAnchor == nil
            && filteredOriginal.snapshot.sourceQuery?.scrollOffset == nil && filteredOriginal.snapshot.sourceQuery?.scrollAtTop == nil
        var viewportOnly = filteredQuery
        viewportOnly.preferredColumns = 6
        viewportOnly.scrollOffset = 63
        viewportOnly.scrollAtTop = true
        let viewportOnlySnapshot = try Sequence.Snapshot(source: source, revision: 1, entries: [a, c], sourceQuery: viewportOnly)
        checks["queryRolesPreserveDensityForViewButNotForPlayback"] =
            filteredQuery.withoutScrollReceipt.preferredColumns == 3 && viewportOnly.withoutScrollReceipt.preferredColumns == 6
            && filteredQuery.withoutScrollReceipt.scrollAnchor == nil && filteredQuery.withoutScrollReceipt.scrollOffset == nil
            && filteredQuery.withoutScrollReceipt.scrollAtTop == nil && filteredQuery.scrollAnchor == a.reference
            && filteredQuery.scrollOffset == -17.5 && filteredQuery.scrollAtTop == false
            && viewportOnlySnapshot.sourceQuery == filteredOriginal.snapshot.sourceQuery
        var byteSensitiveQuery = filteredQuery
        byteSensitiveQuery.search = "cafe\u{301}"
        byteSensitiveQuery.ascending = false
        let byteSensitiveSnapshot = try Sequence.Snapshot(source: source, revision: 1, entries: [a, c], sourceQuery: byteSensitiveQuery)
        checks["geometryProjectionKeepsAuthoredSearchBytesAndDirection"] =
            byteSensitiveQuery.withoutScrollReceipt.search.utf8.elementsEqual(byteSensitiveQuery.search.utf8)
            && byteSensitiveSnapshot.sourceQuery?.search.utf8.elementsEqual(byteSensitiveQuery.search.utf8) == true
            && byteSensitiveQuery.withoutScrollReceipt.ascending == false && byteSensitiveSnapshot.sourceQuery?.ascending == false
        filteredSession.updateSource(all, reason: .explicitMembers)
        checks["unfilteredMemberEditCannotExpandFilteredPlaybackSource"] = filteredSession.committed == filteredOriginal
        filteredSession.updateSource(try Sequence.Snapshot(source: source, revision: 2, entries: [c, d], sourceQuery: filteredQuery),
            reason: .explicitMembers)
        checks["matchingFilteredEditUsesOnlyReprojectedMembers"] = filteredSession.committed?.snapshot.entries == [c, d]
            && filteredSession.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })?.entry == c
        var filteredAvailability = start(from: filteredSnapshot)
        filteredAvailability.updateSource(try snapshot([a, b, c, d], 3), reason: .availability)
        checks["broadAvailabilityRefreshRetainsFilteredMembershipAndQuery"] = filteredAvailability.committed?.snapshot.entries == [a, c]
            && filteredAvailability.committed?.snapshot.sourceQuery == filteredOriginal.snapshot.sourceQuery
        let recoveredQuery = try JSONDecoder().decode(WallpaperLibraryQueryState.self,
            from: JSONEncoder().encode(filteredOriginal.snapshot.sourceQuery!))
        var restoredFilter = Sequence()
        let restoreSnapshot = try Sequence.Snapshot(source: source, revision: 9, entries: [c], sourceQuery: recoveredQuery)
        let restoredFilterCommit = commit(&restoredFilter, restoredFilter.proposeSelection(c.reference, from: restoreSnapshot, cause: .restore)!)
        checks["restoredFilteredDescriptorDoesNotBecomeUnfilteredOrWriteRecent"] = restoredFilter.committed?.snapshot.sourceQuery == filteredOriginal.snapshot.sourceQuery
            && restoredFilter.committed?.snapshot.entries == [c] && !restoredFilterCommit.shouldRecordRecent
        do {
            _ = try Sequence.Snapshot(source: .global, revision: 1, entries: [a], sourceQuery: filteredQuery)
            checks["pageQueryCannotBeSmuggledIntoGlobalSource"] = false
        } catch { checks["pageQueryCannotBeSmuggledIntoGlobalSource"] = true }

        for (oldEntry, newEntry) in [(a, b), (b, a)] {
            let suffix = oldEntry.reference.sourceID + "-to-" + newEntry.reference.sourceID
            var targeted = start(oldEntry)
            let oldTicket = targeted.committed!.ticket
            let next = targeted.proposeSelection(newEntry.reference, from: all)!
            let pendingTicket = ticket(.video)
            precondition(targeted.stage(next, ticket: pendingTicket))
            let pendingProjection = try snapshot([newEntry, c], 50)
            let committedProjection = try snapshot([oldEntry, c], 2)
            targeted.updateSource(pendingProjection, reason: .explicitMembers, targetTicket: pendingTicket)
            targeted.updateSource(committedProjection, reason: .explicitMembers, targetTicket: oldTicket)
            checks["ticketScopedRevisionDoesNotCompareOtherSession-" + suffix] = targeted.committed?.snapshot == committedProjection
                && targeted.pending?.proposal == next
            var failed = targeted
            _ = failed.fail(pendingTicket)
            checks["ticketScopedPendingFailurePreservesOriginalOwnerSlots-" + suffix] = failed.committed?.snapshot.entries == [oldEntry, c]
                && failed.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })?.entry == c
            _ = targeted.commit(pendingTicket)
            checks["ticketScopedSuccessUsesItsOwnPendingProjection-" + suffix] = targeted.committed?.snapshot == pendingProjection
                && targeted.committed?.reference == newEntry.reference
            let beforeLate = targeted.committed, generationBeforeLate = targeted.rotationGeneration
            let late = try snapshot([d], 99)
            targeted.updateSource(late, reason: .explicitMembers, targetTicket: oldTicket)
            targeted.updateSource(late, reason: .sourceDeleted, targetTicket: oldTicket)
            checks["lateTicketScopedUpdateCannotChangeNewCommittedSource-" + suffix] = targeted.committed == beforeLate
                && targeted.rotationGeneration == generationBeforeLate
            let reservation = targeted.proposeSelection(c.reference, from: pendingProjection)!
            targeted.updateSource(late, reason: .availability, targetTicket: oldTicket)
            let reservedTicket = ticket(.video)
            checks["lateTicketScopedUpdateCannotRevokeNewReservation-" + suffix] = targeted.stage(reservation, ticket: reservedTicket)
        }


        do {
            // Distinct containers contain both opaque Unicode spellings and a
            // reference with the same raw bytes in a different provider.
            let order = [a, unicode[0], unicode[1], unicode[2], d]
            let initial = try snapshot(order, 2)
            let currentTicketResult = start(from: initial)
            let authorization = currentTicketResult.committed!.ticket
            var shared = currentTicketResult
            let unchangedGeneration = shared.rotationGeneration
            shared.updateSource(initial.atRevision(3), reason: .availability, targetTicket: authorization)
            checks["sharedAvailabilityStoragePreservesEarlierRevisionAndRotation"] =
                shared.committed?.snapshot == initial && shared.rotationGeneration == unchangedGeneration

            func facts(_ previous: Sequence.Entry, playable: Bool? = nil, runtime: WallpaperRuntimeKind? = nil,
                       revision: String? = nil) -> Sequence.Entry {
                .init(reference: previous.reference, runtime: runtime ?? previous.runtime,
                      isPlayable: playable ?? previous.isPlayable, resourceRevision: revision ?? previous.resourceRevision)
            }
            for (index, label, changed) in [
                (0, "playable", facts(a, playable: false)),
                (2, "runtime", facts(unicode[1], runtime: .scene)),
                (4, "resource", facts(d, revision: "late-mip"))
            ] {
                var sameOrder = currentTicketResult
                var items = order
                items[index] = changed
                let updated = try snapshot(items, 3)
                sameOrder.updateSource(updated, reason: .availability, targetTicket: authorization)
                checks["sameReferenceOrderedAvailabilityTracksEachFact-" + label] =
                    sameOrder.committed?.snapshot == updated && sameOrder.rotationGeneration == unchangedGeneration + 1
                    && sameOrder.committed?.ticket == authorization
            }
            // A mismatch after equal first slots must take the ID index path.
            // Temporary comparison results cannot mark a pure reorder changed.
            var tail = currentTicketResult
            tail.updateSource(try snapshot([a, unicode[0], unicode[1], d, unicode[2]], 4), reason: .availability)
            checks["lastPositionMismatchDoesNotAdvanceGenerationForReorderOnly"] =
                tail.committed?.snapshot == initial && tail.rotationGeneration == unchangedGeneration
            let recovered = facts(unicode[1], revision: "restored-decomposed")
            tail.updateSource(try snapshot([a, unicode[0], d, unicode[2], recovered], 5), reason: .availability)
            checks["lateMismatchStillRoutesFactsByOpaqueBytes"] =
                tail.committed?.snapshot.entries == [a, unicode[0], recovered, unicode[2], d]
                && tail.committed?.snapshot.revision == 5 && tail.rotationGeneration == unchangedGeneration + 1

            let removedRefresh = facts(unicode[2], playable: false)
            tail.updateSource(try snapshot([a, unicode[0], d, recovered, b], 6), reason: .availability)
            checks["lateDifferentOwnerNeverInsertsForeignOrDropsOldMembership"] =
                tail.committed?.snapshot.entries == [a, unicode[0], recovered, removedRefresh, d]
                    && tail.upcomingReferences(mode: .sequential) == [unicode[0].reference, unicode[1].reference, d.reference]

            // Same source but separate queries and different original order.
            var pendingQuery = WallpaperLibraryQueryState()
            pendingQuery.search = "pending-only"
            var pending = currentTicketResult
            let pendingInput = try Sequence.Snapshot(source: source, revision: 2, entries: [d, a, unicode[0]], sourceQuery: pendingQuery)
            let taking = pending.proposeSelection(d.reference, from: pendingInput)!
            let pendingIdentity = ticket(.video)
            precondition(pending.stage(taking, ticket: pendingIdentity))
            let mixed = try snapshot([unicode[0], unicode[2], a, d, recovered], 7)
            let beforePending = pending
            pending.updateSource(mixed, reason: .availability)
            checks["mixedReceiptPreservesBothSnapshotsOwnOrderAndTickets"] =
                pending.committed?.snapshot.entries == [a, unicode[0], recovered, unicode[2], d]
                    && pending.pending?.proposal == taking && pending.pending?.ticket == pendingIdentity
            let pendingCommit = pending.commit(pendingIdentity)
            checks["unchangedQueriedPendingReceivesAcceptedRevisionOnlyWithRealSharedRefresh"] =
                pendingCommit?.reference == d.reference && pending.committed?.snapshot.entries == pendingInput.entries
                    && pending.committed?.snapshot.sourceQuery == pendingInput.sourceQuery
                    && pending.committed?.snapshot.revision == 7
            var scoped = beforePending
            let old = scoped.committed!
            let onlyPending = try snapshot([facts(d, revision: "only-pending"), a, unicode[0]], 8)
            scoped.updateSource(onlyPending, reason: .availability, targetTicket: pendingIdentity)
            checks["availabilityTicketCannotTransferChangeToLivePeer"] =
                scoped.committed == old && scoped.pending?.ticket == pendingIdentity
                    && scoped.commit(pendingIdentity)?.reference == d.reference
                    && scoped.committed?.snapshot.entries == onlyPending.entries
                    && scoped.committed?.snapshot.sourceQuery == pendingInput.sourceQuery
        }

        var clock = WallpaperRotationDeadline()
        clock.configure(now: 0, interval: 10, eligible: true)
        checks["settingsCannotInventInitialSessionTimer"] = clock.deadline == nil && !clock.hasCommittedSession
        clock.commitSuccess(now: 0, interval: 10, eligible: true)
        let unchangedClock = clock
        clock.configure(now: 1.25, interval: 10, eligible: true)
        checks["unchangedSettingsPreserveExactScheduledDeadline"] = clock == unchangedClock
        clock.freezeForPreparation(now: 3)
        checks["prepareFreezesOldRemainingDisplayTime"] = clock.deadline == nil && clock.remaining == 7 && clock.isPreparing
        clock.setPause(effective: true, now: 4)
        clock.preparationFailed(now: 8)
        checks["failedPreparePreservesRemainingAndEffectivePause"] = clock.remaining == 7 && clock.deadline == nil && clock.isPaused
        clock.setPause(effective: false, now: 10)
        checks["resumeContinuesFrozenRemainingInsteadOfFullInterval"] = clock.deadline == 17
        checks["tickMustBeDueAndCanBeTakenOnlyOnce"] = !clock.takeDue(now: 16, scheduledDeadline: 17)
            && clock.takeDue(now: 17, scheduledDeadline: 17) && !clock.takeDue(now: 18, scheduledDeadline: 17)
        clock.commitSuccess(now: 30, interval: 10, eligible: true)
        checks["newSuccessStartsFullIntervalAfterAllPrepareTime"] = clock.deadline == 40 && clock.remaining == 10
        clock.setPause(effective: true, now: 35)
        clock.setPause(effective: false, now: 40)
        checks["oldScheduledDeadlineCannotFireAfterPauseResume"] = clock.deadline == 45 && !clock.takeDue(now: 45, scheduledDeadline: 40)
        checks["wakeDoesNotCatchUpMultipleMissedItems"] = clock.takeDue(now: 1000, scheduledDeadline: 45) && !clock.takeDue(now: 1000, scheduledDeadline: 45)
        clock.commitSuccess(now: 1001, interval: 10, eligible: true)
        checks["wakeSuccessStartsOneNewDisplayBudget"] = clock.deadline == 1011
        clock.stop()
        clock.setPause(effective: true, now: 1002)
        clock.setPause(effective: false, now: 1003)
        clock.configure(now: 1004, interval: 50, eligible: true)
        clock.preparationFailed(now: 1005)
        checks["stopCannotBeRevivedByResumeSettingsOrLateFailure"] = clock.deadline == nil && !clock.hasCommittedSession && clock.remaining == nil
        var adjusted = WallpaperRotationDeadline()
        adjusted.commitSuccess(now: 0, interval: 10, eligible: true)
        adjusted.configure(now: 2, interval: 20, eligible: true)
        checks["intervalChangePreservesElapsedRatherThanRestartingFullBudget"] = adjusted.remaining == 18 && adjusted.deadline == 20
        adjusted.setPause(effective: true, now: 4)
        adjusted.configure(now: 5, interval: 8, eligible: true)
        adjusted.setPause(effective: false, now: 10)
        checks["pausedIntervalChangePreservesElapsedAndPauseBudget"] = adjusted.remaining == 4 && adjusted.deadline == 14
        do {
            var countdown = WallpaperRotationDeadline()
            countdown.commitSuccess(now: 0, interval: 100, eligible: true)
            countdown.setPause(effective: true, now: 40)
            countdown.configure(now: 50, interval: 1, eligible: true)
            checks["shorterThanElapsedRemainsDueButPaused"] = countdown.remaining == 0 && countdown.deadline == nil
            countdown.configure(now: 60, interval: 100, eligible: true)
            countdown.setPause(effective: false, now: 70)
            checks["repeatedPausedIntervalChangesPreserveAllElapsedTime"] = countdown.remaining == 60 && countdown.deadline == 130
            countdown.configure(now: 71, interval: 100, eligible: true)
            checks["unchangedIntervalKeepsTheRestoredDeadline"] = countdown.deadline == 130
        }
        do {
            var preparing = WallpaperRotationDeadline()
            preparing.commitSuccess(now: 0, interval: 100, eligible: true)
            preparing.freezeForPreparation(now: 40)
            preparing.configure(now: 55, interval: 15, eligible: true)
            preparing.configure(now: 65, interval: 70, eligible: true)
            preparing.preparationFailed(now: 80)
            checks["failedPrepareReusesWholeElapsedBudgetAcrossShorterSettings"] = preparing.remaining == 30 && preparing.deadline == 110
            preparing.commitSuccess(now: 88, interval: 70, eligible: true)
            checks["realCommitAfterShorteningStillStartsFullBudget"] = preparing.remaining == 70 && preparing.deadline == 158
        }
        do {
            var live = WallpaperRotationDeadline()
            live.commitSuccess(now: 0, interval: 100, eligible: true)
            live.configure(now: 40, interval: 1, eligible: true)
            let immediate = live.deadline
            checks["shorterActiveIntervalBecomesImmediatelyDue"] = immediate == 40
            live.configure(now: 40, interval: 100, eligible: true)
            checks["lengtheningBeforeDueDeliveryRestoresOriginalDeadline"] = live.deadline == 100
                && !live.takeDue(now: 40, scheduledDeadline: immediate!)
            live.configure(now: 41, interval: 1, eligible: true)
            checks["shortenedDeadlineStillSpendsOnce"] = live.takeDue(now: 41, scheduledDeadline: 41)
                && !live.takeDue(now: 42, scheduledDeadline: 41)
            live.configure(now: 50, interval: 100, eligible: true)
            live.preparationFailed(now: 60)
            checks["alreadyDeliveredTickKeepsOriginalElapsedBudgetOnFailure"] = live.remaining == 59 && live.deadline == 119
        }
        do {
            var disabled = WallpaperRotationDeadline()
            disabled.commitSuccess(now: 0, interval: 100, eligible: true)
            disabled.configure(now: 40, interval: 1, eligible: false)
            disabled.configure(now: 50, interval: 100, eligible: false)
            disabled.configure(now: 60, interval: 100, eligible: true)
            checks["disabledIntervalEditsPreserveElapsedWithoutASecondClock"] = disabled.remaining == 60 && disabled.deadline == 120
            disabled.configure(now: 61, interval: 1, eligible: true)
            disabled.stop()
            disabled.configure(now: 90, interval: 100, eligible: true)
            checks["stopDiscardsPreservedElapsedLikeAnyPriorBudget"] = disabled.remaining == nil && disabled.deadline == nil
        }
        let beforeInvalidClock = adjusted
        adjusted.commitSuccess(now: .nan, interval: 1, eligible: true)
        adjusted.configure(now: 12, interval: 0, eligible: true)
        checks["invalidClockInputsDoNotCorruptExistingDeadline"] = adjusted == beforeInvalidClock
        adjusted.configure(now: 11, interval: 8, eligible: false)
        checks["loopOrDisabledAutoSwitchDisarmsWithoutInventedEnded"] = adjusted.deadline == nil
        do {
            var model = start()
            let old = model.committed!.ticket
            let selected = model.proposeSelection(b.reference, from: all)!
            model.updateSource(try snapshot([a, b, c], 2), reason: .sourceDeleted, targetTicket: ticket(.video))
            checks["ticket-specific-update-does-not-claim-an-unbound-proposal"] = model.pending == nil
                && model.rotationGeneration == selected.rotationGeneration && model.committed?.isDetached == false
            let active = ticket(.video)
            let staged = model.stage(selected, ticket: active)
            let accepted = model.pending
            model.updateSource(try snapshot([a, b, c], 3), reason: .explicitMembers, targetTicket: active)
            model.updateSource(try snapshot([a, b, c, d], 2), reason: .explicitMembers, targetTicket: active)
            model.updateSource(try snapshot([], 4), reason: .sourceDeleted, targetTicket: active)
            model.updateSource(try snapshot([a, d], 5), reason: .explicitMembers, targetTicket: active)
            let stillAccepted = model.pending == accepted
            let oldRecovery = model.commit(old, recovery: true)
            let finished = model.commit(active)
            checks["ready-prepare-keeps-the-original-pending-receipt-through-edits"] = staged && stillAccepted
                && oldRecovery?.isRecovery == true && finished?.ticket == active && model.pending == nil
            checks["detaching-a-preparing-ticket-keeps-its-latest-accepted-members"] = model.committed?.isDetached == true
                && model.committed?.snapshot.revision == 3 && model.committed?.snapshot.entries == [a, b, c]
            let reload = model.proposeSelection(b.reference, from: model.committed!.snapshot, cause: .settingsReload)!
            let next = commit(&model, reload)
            checks["settings-reload-inherits-only-the-current-detached-selection"] = next.cause == .settingsReload
                && model.committed?.isDetached == true && model.committed?.snapshot.revision == 3
            let fresh = model.proposeSelection(c.reference, from: all)!
            _ = commit(&model, fresh)
            checks["fresh-selection-does-not-inherit-stale-preparation-facts"] = model.committed?.isDetached == false
                && model.committed?.snapshot.revision == 1 && model.committed?.snapshot.entries == all.entries
        }
        print(String(data: try JSONEncoder().encode(checks), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }
}

// Exercise the queue's actual value projection without a window or table.
private enum WallpaperPlaybackQueuePanel {
    // PRODUCTION_QUEUE_ROWS

    static func verify(_ a: WallpaperReference, _ b: WallpaperReference, _ c: WallpaperReference) throws -> [String: Bool] {
        func ref(_ id: String) -> WallpaperReference { .init(provider: .videoLibrary, sourceID: id) }
        let same = ref("same"), captured = ref("captured"), bad = ref("bad")
        let resolver = try WallpaperLibraryQuery.Resolver(aliases: [
            .init(alias: same, canonical: a, proof: .publishedDownload),
            .init(alias: captured, canonical: b, proof: .publishedDownload),
            .init(alias: bad, canonical: bad, proof: .publishedDownload)
        ])
        let history = try [b, a, c].map(resolver.resolve)
        let past: [Row] = [.wallpaper(history[2], .history), .wallpaper(history[0], .history)]
        let (rows, count) = queueRows(history: history, references: [same, captured, b], current: a,
                                     pending: captured, mode: .random, resolver: resolver)
        let (failed, boundary) = queueRows(history: history, references: [b, bad], current: a,
                                          pending: nil, mode: .random, resolver: resolver)
        let empty = queueRows(history: [], references: [same], current: a, pending: nil, mode: .random, resolver: resolver)
        let loop = queueRows(history: [], references: [], current: a, pending: nil, mode: .loop, resolver: nil)
        return [
            "queueKeepsHistoryBoundaryAndOriginalPendingIdentity": count == 2 && rows == past + [
                .message(String(localized: "Shuffle Candidates")), .wallpaper(history[0], .upcoming(captured, preparing: true)),
                .wallpaper(history[0], .upcoming(b, preparing: false))],
            "queueDistinguishesSectionsAndCapturedAliases": rows.map(\.id) == [
                .history(c), .history(b), .message, .upcoming(captured), .upcoming(b)],
            "queueLateAliasFailureDiscardsWholeUpcomingSectionOnly": boundary == 2
                && failed == past + [.message(String(localized: "No Upcoming Wallpapers"))],
            "queueOmitsShuffleHeadingWhenAllCandidatesResolveToCurrent": empty.1 == 0
                && empty.0 == [.message(String(localized: "No Upcoming Wallpapers"))],
            "queueLoopWithoutResolverStillReportsRepeat": loop.1 == 0
                && loop.0 == [.message(String(localized: "Current Wallpaper Repeats"))]
        ]
    }
}
