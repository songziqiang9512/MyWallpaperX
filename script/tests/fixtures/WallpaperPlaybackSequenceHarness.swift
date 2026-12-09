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
        var availability = start()
        let beforeResourceGeneration = availability.rotationGeneration
        availability.updateSource(try snapshot([a, entry("b", playable: false), c, d, entry("foreign")], 4), reason: .availability)
        checks["resourceRefreshCannotAppendForeignMembers"] = availability.committed?.snapshot.entries.map(\.reference) == all.entries.map(\.reference)
            && availability.proposeAdvance(mode: .sequential, expectedGeneration: beforeResourceGeneration, chooseIndex: { _ in 0 }) == nil
            && availability.proposeAdvance(mode: .sequential, chooseIndex: { _ in 0 })?.entry == c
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
        let beforeInvalidClock = adjusted
        adjusted.commitSuccess(now: .nan, interval: 1, eligible: true)
        adjusted.configure(now: 12, interval: 0, eligible: true)
        checks["invalidClockInputsDoNotCorruptExistingDeadline"] = adjusted == beforeInvalidClock
        adjusted.configure(now: 11, interval: 8, eligible: false)
        checks["loopOrDisabledAutoSwitchDisarmsWithoutInventedEnded"] = adjusted.deadline == nil
        checks.merge(rotationDeadlineSeededChecks()) { _, new in new }
        checks.merge(try playbackSequenceSeededChecks()) { _, new in new }
        print(String(data: try JSONEncoder().encode(checks), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }
}

/// Seeded random operation sequences over the real rotation deadline. The
/// oracle re-derives each documented rule (guard equivalence, frozen remaining
/// time, elapsed preservation, stop finality) from the pre-step snapshot.
private func rotationDeadlineSeededChecks() -> [String: Bool] {
    var random = PlaybackSequenceSeededRandom(seed: 0x5EED_2026)
    var takeDueMismatch = 0
    var doubleTake = 0
    var negativeRemaining = 0
    var isRunningMismatch = 0
    var pauseMismatch = 0
    var prepareMismatch = 0
    var commitMismatch = 0
    var configureMismatch = 0
    var stopRevived = 0
    for _ in 0..<80 {
        var clock = WallpaperRotationDeadline()
        var now: TimeInterval = 0
        var stopped = false
        for _ in 0..<32 {
            now += Double(random.int(4)) / 4
            let before = clock
            switch random.int(10) {
            case 0:
                let interval = Double(1 + random.int(20)) / 2
                let eligible = random.int(2) == 0
                clock.commitSuccess(now: now, interval: interval, eligible: eligible)
                stopped = false
                if clock.remaining != interval { commitMismatch += 1 }
                let expected: TimeInterval? = eligible && !clock.isPaused && !clock.isPreparing ? now + interval : nil
                if clock.deadline != expected { commitMismatch += 1 }
            case 1:
                let interval = Double(1 + random.int(20)) / 2
                let eligible = random.int(2) == 0
                let changes = before.interval != interval || before.isEligible != eligible
                clock.configure(now: now, interval: interval, eligible: eligible)
                if changes {
                    if let deadline = before.deadline {
                        let elapsed = max(0, before.interval - max(0, deadline - now))
                        if clock.remaining != max(0, interval - elapsed) { configureMismatch += 1 }
                    } else if let remaining = before.remaining {
                        // A disarmed deadline keeps frozen remaining time; configure
                        // still rebases it onto the new interval from that value.
                        if clock.remaining != max(0, interval - max(0, before.interval - remaining)) {
                            configureMismatch += 1
                        }
                    } else if clock.remaining != nil {
                        configureMismatch += 1
                    }
                }
            case 2:
                clock.setPause(effective: true, now: now)
                if !before.isPaused {
                    if let deadline = before.deadline {
                        if clock.remaining != max(0, deadline - now) { pauseMismatch += 1 }
                    } else if clock.remaining != before.remaining {
                        pauseMismatch += 1
                    }
                    if clock.deadline != nil { pauseMismatch += 1 }
                }
            case 3:
                clock.setPause(effective: false, now: now)
                if before.isPaused {
                    if let remaining = clock.remaining, clock.hasCommittedSession, clock.isEligible, !clock.isPreparing {
                        if clock.deadline != now + remaining { pauseMismatch += 1 }
                    }
                }
            case 4:
                clock.freezeForPreparation(now: now)
                if !before.isPreparing {
                    if !clock.isPreparing || clock.deadline != nil { prepareMismatch += 1 }
                    if let deadline = before.deadline {
                        if clock.remaining != max(0, deadline - now) { prepareMismatch += 1 }
                    } else if clock.remaining != before.remaining {
                        prepareMismatch += 1
                    }
                }
            case 5:
                clock.preparationFailed(now: now)
                if before.isPreparing {
                    if clock.isPreparing { prepareMismatch += 1 }
                    if let remaining = clock.remaining, clock.hasCommittedSession, clock.isEligible, !clock.isPaused {
                        if clock.deadline != now + remaining { prepareMismatch += 1 }
                    }
                }
            case 6:
                if let scheduled = before.deadline {
                    let callNow = random.int(2) == 0 ? scheduled - 0.25 : max(now, scheduled)
                    let expected = before.hasCommittedSession && before.isEligible
                        && !before.isPaused && !before.isPreparing && callNow >= scheduled
                    let took = clock.takeDue(now: callNow, scheduledDeadline: scheduled)
                    if took != expected { takeDueMismatch += 1 }
                    if took {
                        if clock.remaining != 0 || clock.deadline != nil || !clock.isPreparing { takeDueMismatch += 1 }
                        if clock.takeDue(now: callNow, scheduledDeadline: scheduled) { doubleTake += 1 }
                    }
                }
            case 7:
                clock.stop()
                stopped = true
                if clock.hasCommittedSession || clock.deadline != nil || clock.remaining != nil { prepareMismatch += 1 }
            default:
                if let scheduled = before.deadline {
                    _ = clock.takeDue(now: now, scheduledDeadline: scheduled - 0.5)
                }
            }
            if let remaining = clock.remaining, remaining < 0 { negativeRemaining += 1 }
            if (clock.deadline != nil) != clock.isRunning { isRunningMismatch += 1 }
            if stopped && clock.hasCommittedSession { stopRevived += 1 }
        }
    }
    return [
        "seededDeadlineTakeDueMatchesGuard": takeDueMismatch == 0,
        "seededDeadlineTakesOnlyOnce": doubleTake == 0,
        "seededDeadlineRemainingStaysNonnegative": negativeRemaining == 0,
        "seededDeadlineIsRunningMirrorsDeadline": isRunningMismatch == 0,
        "seededDeadlinePausePreservesRemaining": pauseMismatch == 0,
        "seededDeadlinePreparationPreservesRemaining": prepareMismatch == 0,
        "seededDeadlineCommitResetsBudget": commitMismatch == 0,
        "seededDeadlineConfigurePreservesElapsed": configureMismatch == 0,
        "seededDeadlineStopIsNotRevived": stopRevived == 0,
    ]
}

private struct PlaybackSequenceSeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func int(_ bound: Int) -> Int {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        value ^= value >> 31
        return Int(value % UInt64(bound))
    }
}

/// Seeded random navigation sequences over the real playback model. The oracle
/// restates the documented transaction rules: a commit publishes exactly its
/// pending proposal, an unrelated ticket changes nothing, history stays bounded
/// and free of the current reference, the counter never decreases, and stop is
/// final.
private func playbackSequenceSeededChecks() throws -> [String: Bool] {
    let references = (0..<5).map { WallpaperReference(provider: .videoLibrary, sourceID: "seed-\($0)") }
    let entries = references.map { Sequence.Entry(reference: $0, runtime: .video, isPlayable: true) }
    let source: Sequence.Source = .page(.playlist(UUID()))
    let snapshot = try Sequence.Snapshot(source: source, revision: 1, entries: entries)
    let members = Set(entries.map(\.reference))
    var random = PlaybackSequenceSeededRandom(seed: 0xBEEF_2026)
    var commitMismatch = 0
    var wrongTicketChangedState = 0
    var stageMismatch = 0
    var failLeftPending = 0
    var historyMismatch = 0
    var generationMismatch = 0
    var stopMismatch = 0
    var sourceUpdateBreaks = 0
    var reorderBreaks = 0
    var retryBreaks = 0
    for _ in 0..<40 {
        var model = Sequence()
        var epoch: UInt64 = 0
        for _ in 0..<24 {
            let before = model
            switch random.int(10) {
            case 0, 1:
                let entry = entries[random.int(entries.count)]
                if let proposal = model.proposeSelection(entry.reference, from: snapshot) {
                    epoch += 1
                    let ticket = PlaybackSwitchTicket(epoch: epoch, id: UUID(), runtime: .video)
                    if model.stage(proposal, ticket: ticket), model.pending?.ticket != ticket {
                        stageMismatch += 1
                    }
                }
            case 2:
                let mode: Sequence.Mode = random.int(2) == 0 ? .sequential : .random
                if let proposal = model.proposeAdvance(mode: mode, chooseIndex: { _ in random.int(entries.count) }) {
                    epoch += 1
                    let ticket = PlaybackSwitchTicket(epoch: epoch, id: UUID(), runtime: .video)
                    _ = model.stage(proposal, ticket: ticket)
                }
            case 3:
                if let pending = model.pending {
                    let reference = pending.proposal.entry.reference
                    if let commit = model.commit(pending.ticket) {
                        if commit.reference != reference { commitMismatch += 1 }
                        if model.committed?.reference != reference || model.pending != nil { commitMismatch += 1 }
                    }
                }
            case 4:
                if let pending = model.pending, model.fail(pending.ticket), model.pending != nil {
                    failLeftPending += 1
                }
            case 5, 6:
                let revision = UInt64(random.int(6))
                let updated = try Sequence.Snapshot(source: source, revision: revision, entries: entries)
                let beforeReference = model.committed?.reference
                let reason: Sequence.SourceUpdateReason = random.int(2) == 0 ? .explicitMembers : .sourceDeleted
                model.updateSource(updated, reason: reason)
                if model.committed?.reference != beforeReference { sourceUpdateBreaks += 1 }
            case 7:
                let revision = UInt64(random.int(6))
                let updated = try Sequence.Snapshot(source: source, revision: revision, entries: entries)
                let beforeGeneration = model.rotationGeneration
                let beforeReference = model.committed?.reference
                model.updateSource(updated, reason: .recentSuccessReorder)
                if model.rotationGeneration != beforeGeneration || model.committed?.reference != beforeReference {
                    reorderBreaks += 1
                }
            case 8:
                if let pending = model.pending {
                    let beforeCommitted = model.committed?.reference
                    if let proposal = model.retryAfterFailure(pending.ticket, chooseIndex: { _ in random.int(entries.count) }),
                       !members.contains(proposal.entry.reference) {
                        retryBreaks += 1
                    }
                    if model.committed?.reference != beforeCommitted { retryBreaks += 1 }
                }
            default:
                epoch += 1
                let wrong = PlaybackSwitchTicket(epoch: epoch, id: UUID(), runtime: .video)
                if model.commit(wrong) != nil { wrongTicketChangedState += 1 }
                if model.committed != before.committed || model.pending != before.pending
                    || model.backHistory != before.backHistory || model.forwardHistory != before.forwardHistory
                    || model.rotationGeneration != before.rotationGeneration || model.isExhausted != before.isExhausted {
                    wrongTicketChangedState += 1
                }
            }
            if model.rotationGeneration < before.rotationGeneration { generationMismatch += 1 }
            if model.backHistory.count > Sequence.historyLimit || model.forwardHistory.count > Sequence.historyLimit {
                historyMismatch += 1
            }
            if !model.backHistory.allSatisfy(members.contains) || !model.forwardHistory.allSatisfy(members.contains) {
                historyMismatch += 1
            }
        }
        model.stop()
        if model.committed != nil || model.pending != nil
            || !model.backHistory.isEmpty || !model.forwardHistory.isEmpty {
            stopMismatch += 1
        }
    }
    return [
        "seededSequenceCommitPublishesItsProposal": commitMismatch == 0,
        "seededSequenceWrongTicketChangesNothing": wrongTicketChangedState == 0,
        "seededSequenceStageBindsItsTicket": stageMismatch == 0,
        "seededSequenceFailClearsPending": failLeftPending == 0,
        "seededSequenceHistoryStaysBounded": historyMismatch == 0,
        "seededSequenceGenerationIsMonotonic": generationMismatch == 0,
        "seededSequenceStopIsFinal": stopMismatch == 0,
        "seededSequenceSourceUpdateKeepsCommittedIdentity": sourceUpdateBreaks == 0,
        "seededSequenceRecentReorderChangesNothing": reorderBreaks == 0,
        "seededSequenceRetryStaysInSource": retryBreaks == 0,
    ]
}
