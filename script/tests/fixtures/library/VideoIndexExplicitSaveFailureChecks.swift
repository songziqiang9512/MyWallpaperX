import Foundation

extension VideoIndexOrderedSaveChecks {
    @MainActor static func explicitSaveFailure(_ mode: String, manager: WallpaperManager, store: WallpaperIndexStore,
        a: VideoWallpaper, b: VideoWallpaper, c: VideoWallpaper, checks: inout [String: Bool]) throws {
        switch mode {
        case "explicit-current-recovered", "explicit-current-locked-write",
             "explicit-replacement-recovered", "explicit-replacement-locked-write",
             "explicit-in-flight-recovered", "explicit-in-flight-locked-write",
             "explicit-failed-clean", "explicit-success":
            let index = manager.videoLibrary
            try store.saveWallpapers([a])
            index.initialIndexInternalPublication = true
            index.wallpapers = [a]
            index.initialIndexInternalPublication = false
            store.clearAudit()
            let success = mode == "explicit-success"
            let clean = mode == "explicit-failed-clean"
            let replacement = mode.hasPrefix("explicit-replacement")
            let inFlight = mode.hasPrefix("explicit-in-flight")
            let staysLocked = mode.hasSuffix("-locked-write")
            if inFlight {
                // Both successful and failed older writers can have a MainActor
                // receipt queued behind the caller's synchronous turn.
                if staysLocked { try store.setReadOnlyForAudit(true) }
                index.saveWallpapers()
                _ = try store.loadWallpapers()
            }
            if !clean { index.append([b]) }
            if inFlight {
                // Advance only the queued debounce deterministically. Its
                // real body clears the timer before submitting the pending save.
                let debounce = index.wallpapersAutoSaveWorkItem!
                debounce.perform()
                debounce.cancel()
            }
            if !success { try store.setReadOnlyForAudit(true) }
            do {
                if replacement || success || clean { try index.persistReplacement([c]) }
                else { try index.persistCurrentIndex() }
                checks["explicitBarrierPreservesOriginalSuccessOrError"] = success
            } catch {
                checks["explicitBarrierPreservesOriginalSuccessOrError"] = !success
            }
            let atReturn = try store.loadWallpapers()
            let expected = success ? [c] : (clean ? [a] : [a,b])
            checks["failedReplacementNeverAdoptsUncommittedInputOrLosesAcceptedRows"] =
                index.wallpapers == expected && atReturn == (success ? [c] : [a])
            checks["neitherOperationInventsFallbackOrAdoptsARejectedProfile"] = manager.fallback == nil
            if !success && !staysLocked { try store.setReadOnlyForAudit(false) }
            if inFlight {
                wait("prior owner never reached ordinary accepted rows") { manager.idle && index.wallpapersAutoSaveWorkItem == nil }
            } else {
                manager.flushPersistentState()
            }
            let afterFlush = try store.loadWallpapers()
            checks["acceptedRowsSurviveExplicitSaveFailureInDurableIndexOrExitFallback"] =
                staysLocked ? afterFlush == [a] && manager.fallback == expected : afterFlush == expected && manager.fallback == nil
            if staysLocked { manager.defaults.synchronize() }
            pump()
            // A clean failure or successful replacement owes no retry. Just
            // existing accepted work may recover through the original queue.
            let initialAttempts = (inFlight ? [[a.id]] : []) + [replacement || success || clean ? [c.id] : [a.id, b.id]]
            checks["sqliteAttemptsKeepPreviousOrderingAndRetryOnlyAlreadyAcceptedRows"] =
                store.savedIDsForAudit() == initialAttempts + (clean || success ? [] : [[a.id,b.id]])
            let afterOld = try store.loadWallpapers()
            checks["lateOldCompletionCannotReplaceAcceptedRowsOrRecreateRejectedTarget"] =
                staysLocked ? afterOld == [a] && manager.fallback == expected : afterOld == expected && manager.fallback == nil

        case "explicit-failed-save-reboot-read":
            let expected = [a,b]
            checks["restartReadsOnlyAlreadyAcceptedFallbackRows"] = manager.fallback == expected
            manager.startInitialLoad()
            wait("explicit retry did not settle") { manager.idle && manager.videoLibrary.didFinishInitialIndexLoad }
            checks["restartMakesAcceptedRowsDurableBeforeClearingFallback"] =
                try store.loadWallpapers() == expected && manager.fallback == nil && manager.videoLibrary.wallpapers == expected
        default: fatalError("unknown explicit save scenario")
        }
    }
}
