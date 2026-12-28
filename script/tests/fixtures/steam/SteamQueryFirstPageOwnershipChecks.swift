import Combine
import Foundation

@main struct SteamQueryFirstPageOwnershipChecks {
    @MainActor static func main() async throws {
        for source in [SteamWorkshopSource.featured, .mySubscriptions, .myFavorites] {
            for succeeds in [true, false] {
                let wire = QueryTransport()
                let client = SteamServiceClient(executablePath: "/fake", transportFactory: { _ in wire })
                var ticks: TimeInterval = 10
                let store = SteamKitBrowseStore(queryClient: SteamWorkshopQueryClient(client: client), now: { ticks })
                let ui = Projection(store)
                ui.source = source
                ui.drivesRequests = true
                ui.browserState = .idle
                var attemptFails = false
                wire.respond = { request in
                    let command = request["command"] as? String
                    if command == "shutdown" { return [:] }
                    let data = request["payload"] as? [String: Any]
                    let page = data?["page"] as? Int ?? 0
                    if attemptFails && page == 1 { return ["unavailable": true] }
                    let target = page == 0 ? (data?["ids"] as? [String])?.first ?? "" : "20000\(page)"
                    let item: [String: Any] = ["publishedfileid": target, "title": target, "consumerAppid": 431960, "dependencyIds": [] as [String], "tags": [] as [String]]
                    if command == "listFavorites" { return ["page": page, "ids": [target], "total": 90, "hasMore": page < 3] }
                    return ["page": page, "total": 90, "hasMore": page > 0 && page < 3,
                            "items": [item], "wrongAppDropped": 0]
                }
                func waitForWire() async {
                    for _ in 0..<30_000 {
                        if !wire.deferredResponses.isEmpty { return }
                        await Task.yield()
                    }
                    preconditionFailure("first-page response was not submitted")
                }
                func waitForContinuation() async {
                    for _ in 0..<30_000 {
                        if !ui.isLoadingMoreBrowserItems { return }
                        await Task.yield()
                    }
                    preconditionFailure("continuation did not settle")
                }
                ui.prepareForBrowserEntry()
                await ui.browserFetchTask?.value
                precondition(ui.browserItems.map(\.id) == ["200001"] && store.nextPage == 2)
                let acceptedKey = store.currentKey
                let sent = wire.sends
                ticks = 1_000 // stale enough to retry entry automatically if the first page failed
                attemptFails = !succeeds
                wire.holdsResponses = true

                // Same-row sort/source selection uses navigateToBrowse(), not pull-to-refresh.
                ui.navigateToBrowse()
                let firstPage = ui.browserFetchTask
                precondition(firstPage != nil && store.currentKey == acceptedKey && ui.browserState == .loaded
                    && ui.browserItems.map(\.id) == ["200001"] && !ui.isRefreshingBrowserFeed)
                await waitForWire()
                precondition(wire.sends == sent + 1)
                let generation = store.generation
                ui.loadMoreBrowserItemsIfNeeded()
                ui.retryLoadingMoreBrowserItems()
                let suppressed = store.generation == generation && !ui.isLoadingMoreBrowserItems && wire.sends == sent + 1
                // In the predecessor this starts another request. Let both actually settle.
                if !suppressed {
                    for _ in 0..<30_000 where wire.deferredResponses.count < 2 { await Task.yield() }
                    precondition(wire.deferredResponses.count == 2)
                }
                wire.holdsResponses = false
                wire.flushResponses()
                await firstPage?.value
                await waitForContinuation()
                let settled = ui.browserFetchTask == nil && store.nextPage == 2 && ui.browserItems.map(\.id) == ["200001"]
                    && (succeeds ? store.isFresh(maxAge: 120) : ui.statusMessage == "Loading failed. Try again later.")
                attemptFails = false
                ui.prepareForBrowserEntry()
                let retried = succeeds ? ui.browserFetchTask == nil : ui.browserFetchTask != nil
                await ui.browserFetchTask?.value
                // As soon as the first-page slot settles, ordinary continuation works.
                ui.loadMoreBrowserItemsIfNeeded()
                await waitForContinuation()
                let continued = ui.browserFetchTask == nil && store.nextPage == 3 && ui.browserItems.map(\.id) == ["200001", "200002"]
                await client.stop(shutdownTimeout: 0)
                print("FIRST PAGE OWNER \(source) success=\(succeeds): \(suppressed) \(settled) \(retried) \(continued)")
                precondition(suppressed && settled && retried && continued)
            }
        }
        try await checkFavoriteDetailOwnership()
        try await checkSavedPageValue()
        await checkSubscriptionPageReceiptOrder()
        await checkAlreadyOrderedNumericProjection()
    }

    private enum FavoritePage: CaseIterable {
        case current, detailFailed, leftBeforeDetails, leftDuringDetails
    }

    @MainActor private static func checkFavoriteDetailOwnership() async throws {
        for scenario in FavoritePage.allCases {
            let wire = QueryTransport()
            let client = SteamServiceClient(executablePath: "/fake", transportFactory: { _ in wire })
            let store = SteamKitBrowseStore(queryClient: SteamWorkshopQueryClient(client: client))
            let ui = Projection(store)
            ui.source = .myFavorites; ui.drivesRequests = true; ui.browserState = .idle
            var failsDetails = false
            func ids(for page: Int) -> [String] {
                (1...30).map { String(100_000 + page * 100 + $0) }
            }
            wire.respond = { request in
                let command = request["command"] as! String
                guard command != "shutdown" else { return [:] }
                let body = request["payload"] as! [String: Any]
                if command == "listFavorites" {
                    let page = body["page"] as! Int
                    return ["page": page, "total": 60, "hasMore": page < 2, "ids": ids(for: page)]
                }
                precondition(command == "queryDetails")
                if failsDetails { return ["badDetails": true] }
                let ids = body["ids"] as! [String]
                let rows = ids.dropLast().map { id in
                    ["publishedfileid": id, "title": id, "consumerAppid": 431960,
                     "dependencyIds": [] as [String], "tags": [] as [String]] as [String: Any]
                }
                return ["page": 0, "total": ids.count, "hasMore": false, "items": rows, "wrongAppDropped": 0,
                        "partial": [["publishedfileid": ids.last!, "code": "unsupportedContent"]]]
            }
            func waitForWire() async {
                for _ in 0..<30_000 {
                    if !wire.deferredResponses.isEmpty { return }
                    await Task.yield()
                }
                preconditionFailure("Favorite page did not reach the held wire")
            }
            ui.prepareForBrowserEntry()
            await ui.browserFetchTask?.value
            let firstPage = ui.browserItems.map(\.id)
            precondition(firstPage == Array(ids(for: 1).dropLast()) && store.nextPage == 2)

            if scenario == .detailFailed {
                failsDetails = true
                ui.loadMoreBrowserItemsIfNeeded()
                for _ in 0..<30_000 where ui.isLoadingMoreBrowserItems { await Task.yield() }
                precondition(!ui.isLoadingMoreBrowserItems && ui.hasMoreBrowserItems
                    && ui.browserItems.map(\.id) == firstPage && store.nextPage == 2
                    && ui.browserLoadMoreFailureMessage != nil)
                failsDetails = false
                ui.retryLoadingMoreBrowserItems()
                for _ in 0..<30_000 where ui.isLoadingMoreBrowserItems { await Task.yield() }
                precondition(!ui.isLoadingMoreBrowserItems && !ui.hasMoreBrowserItems
                    && ui.browserItems.map(\.id) == firstPage + Array(ids(for: 2).dropLast())
                    && ui.browserLoadMoreFailureMessage == nil)
                await client.stop(shutdownTimeout: 0)
                print("FAVORITE DETAIL OWNER detailFailed retried the same page")
                continue
            }
            let sent = wire.sends
            let generation = store.bumpGeneration()
            wire.holdsResponses = true
            // A test-owned task lets this fixture await the real producer's terminal
            // result without adding a handle to the service's continuation path.
            let task = Task { try await store.fetchPersonal(page: 2, generation: generation) }
            await waitForWire()
            precondition(wire.sends == sent + 1)
            if scenario == .leftBeforeDetails { ui.enterBrowseSection(.discovery, loadIfNeeded: false) }
            if scenario == .leftDuringDetails {
                wire.flushResponses()
                await waitForWire()
                ui.enterBrowseSection(.discovery, loadIfNeeded: false)
            }
            wire.holdsResponses = false
            wire.flushResponses()
            let receipt = await task.result
            let commands = wire.requests.dropFirst(sent).compactMap { $0["command"] as? String }
            let expected = scenario == .leftBeforeDetails ? ["listFavorites"] : ["listFavorites", "queryDetails"]
            precondition(commands == expected, "A retired page must not start another detail request")
            if scenario == .current {
                let merged = try receipt.get()
                precondition(merged.items.map(\.publishedFileId) == firstPage + Array(ids(for: 2).dropLast()))
                precondition(!merged.hasMore && store.nextPage == 3 && store.partialErrors.count == 2)
            } else {
                _ = try receipt.get() // Retired completions do not become page errors.
                precondition(!ui.source.isPersonal && store.rawItems.isEmpty && store.nextPage == 1
                    && ui.browserItems.isEmpty && ui.browserLoadMoreFailureMessage == nil)
                ui.enterBrowseSection(.personal, loadIfNeeded: false)
                precondition(ui.browserItems.map(\.id) == firstPage && store.nextPage == 2)
                ui.loadMoreBrowserItemsIfNeeded()
                for _ in 0..<30_000 where ui.isLoadingMoreBrowserItems { await Task.yield() }
                precondition(!ui.isLoadingMoreBrowserItems && !ui.hasMoreBrowserItems
                    && ui.browserItems.map(\.id) == firstPage + Array(ids(for: 2).dropLast())
                    && ui.browserLoadMoreFailureMessage == nil)
            }
            await client.stop(shutdownTimeout: 0)
            print("FAVORITE DETAIL OWNER \(scenario) wire=\(commands)")
        }
    }

    // Restoring page facts must not restore the identity of the old request.
    @MainActor private static func checkSavedPageValue() async throws {
        let wire = QueryTransport()
        let client = SteamServiceClient(executablePath: "/fake", transportFactory: { _ in wire })
        var tick: TimeInterval = 50
        let store = SteamKitBrowseStore(queryClient: SteamWorkshopQueryClient(client: client), now: { tick })
        let personal = store.makePersonalKey(source: .mySubscriptions, accountSteamID: "a", contentMode: .all,
            filters: .none, search: "", window: .allTime, personalSort: .fileSize)
        let author = store.makeAuthorKey(creatorSteamID: "76561198000000000")
        func row(_ id: String, _ size: Int) -> [String: Any] {
            ["publishedfileid": id, "title": id, "consumerAppid": 431960, "fileSize": size,
             "dependencyIds": [] as [String], "tags": [] as [String]]
        }
        wire.respond = { request in
            if request["command"] as? String == "shutdown" { return [:] }
            let page = ((request["payload"] as? [String: Any])?["page"] as? Int) ?? 1
            let items = page == 1 ? [row("111", 10), row("112", 20)] : [row("112", 21), row("113", 30)]
            let partial = page == 1 ? ["publishedfileid": "114", "code": "unsupportedContent"]
                                    : ["publishedfileid": "115", "code": "unsupportedContent"]
            return ["page": page, "total": 91, "hasMore": page < 2, "items": items,
                    "wrongAppDropped": 0, "partial": [partial]]
        }
        store.resetFor(key: personal)
        _ = try await store.fetchPersonal(page: 1, generation: store.bumpGeneration(), replacingLoadedItems: true)
        let saved = store.snapshot()
        var expired = saved
        expired.invalidateFreshness()
        precondition(store.isFresh(maxAge: 120) && saved.refreshedAt == 50 && expired.refreshedAt == nil)

        wire.holdsResponses = true
        let old = store.bumpGeneration()
        let previous = Task { try await store.fetchPersonal(page: 2, generation: old) }
        for _ in 0..<30_000 where wire.deferredResponses.isEmpty { await Task.yield() }
        precondition(wire.deferredResponses.count == 1)
        store.resetFor(key: author)
        precondition(store.currentKey == author && store.nextPage == 1 && store.hasMore
            && store.rawItems.isEmpty && store.partialErrors.isEmpty && !store.isFresh(maxAge: 120))
        store.restore(expired)
        precondition(store.currentKey == personal && store.generation == old + 1
            && store.nextPage == 2 && store.hasMore && !store.isFresh(maxAge: 120))
        wire.holdsResponses = false
        wire.flushResponses()
        let stale = try await previous.value
        precondition(stale.observedSubscribedIDs.isEmpty && store.nextPage == 2
            && store.rawItems.map(\.publishedFileId) == ["111", "112"]
            && store.partialErrors.map(\.publishedFileId) == ["114"])

        tick = 90
        let merged = try await store.fetchPersonal(page: store.nextPage, generation: store.bumpGeneration())
        precondition(merged.observedSubscribedIDs == ["112", "113"] && !merged.hasMore
            && merged.items.map(\.publishedFileId) == ["111", "112", "113"] && merged.items[1].fileSize == 21)
        let current = store.snapshot()
        precondition(current.firstPageIDs == ["111", "112"] && current.nextPage == 3 && current.remoteTotal == 91
            && current.partialErrors.map(\.publishedFileId) == ["114", "115"] && current.refreshedAt == nil)
        precondition(saved.rawItems.map(\.publishedFileId) == ["111", "112"]
            && saved.rawItems[1].fileSize == 20 && saved.partialErrors.map(\.publishedFileId) == ["114"]
            && saved.firstPageIDs == ["111", "112"] && saved.nextPage == 2 && saved.hasMore)
        let generation = store.generation
        store.clear()
        let cleared = store.snapshot()
        precondition(store.generation == generation + 1 && cleared.key == nil && cleared.nextPage == 1
            && !cleared.hasMore && cleared.rawItems.isEmpty && cleared.partialErrors.isEmpty
            && cleared.firstPageIDs.isEmpty && cleared.remoteTotal == 0 && cleared.refreshedAt == nil)
        store.restore(saved)
        precondition(store.generation == generation + 2 && store.currentKey == personal
            && store.nextPage == 2 && store.isFresh(maxAge: 120) && store.rawItems[1].fileSize == 20)
        await client.stop(shutdownTimeout: 0)
        print("SAVED PAGE OWNER old same-key receipt retired; current overlap and freshness, saved rows and clear verified")
    }
    // A confirmed negative is the only state that needs an item watermark.
    @MainActor private static func checkSubscriptionPageReceiptOrder() async {
        let membership = SteamWorkshopSubscriptionStore(identity: { 1 }, read: { _ in false }, write: { _, _ in })
        let early = membership.beginMembershipObservation()
        membership.observeSubscribedIDs(["101", "101", "102"], observation: early)
        let seeded = membership.beginMembershipObservation()
        precondition(seeded.revision == early.revision + 3 && membership.states.count == 2,
                     "Duplicate positive wire receipts must keep their original revision order")
        membership.refresh("101")
        for _ in 0..<30_000 where membership.state(for: "101") != .known(false) { await Task.yield() }
        let accepted = membership.beginMembershipObservation()
        precondition(accepted.revision == seeded.revision + 1)
        membership.observeSubscribedIDs(["101"], observation: early)
        precondition(membership.state(for: "101") == .known(false),
                     "The older personal response must not hide the new negative")
        var echoCount = 0
        var sawPreviousState = false
        let echo = membership.$states.dropFirst().sink { value in
            echoCount += 1
            if echoCount == 1 {
                sawPreviousState = membership.states["101"] == .known(false) && value["101"] == .known(true)
                membership.observeSubscribedIDs(["101"], observation: accepted)
            }
        }
        membership.observeSubscribedIDs(["101", "101"], observation: accepted)
        echo.cancel()
        precondition(sawPreviousState && echoCount == 1 && membership.state(for: "101") == .known(true)
                     && membership.beginMembershipObservation().revision == accepted.revision + 1,
                     "Promoting the negative advances its watermark before delivering the new positive")
        print("MEMBERSHIP RECEIPT ORDER duplicate positives, current negative and same-stack earlier page")
    }

    @MainActor private static func checkAlreadyOrderedNumericProjection() async {
        let wire = QueryTransport()
        let client = SteamServiceClient(executablePath: "/fake", transportFactory: { _ in wire })
        let store = SteamKitBrowseStore(queryClient: SteamWorkshopQueryClient(client: client))
        let projection = Projection(store)
        func row(_ id: String, _ amount: Int?, tags: [String]) -> SteamWorkshopQueryItem {
            let links = SteamWorkshopQueryItem.Links(publishedFileId: id, creatorSteamId: nil,
                previewUrl: nil, creatorAvatarUrl: nil)
            return .init(links: links, title: id, description: nil, fileSize: amount, timeUpdated: amount,
                timeCreated: nil, timeSubscribed: amount, consumerAppId: 431960, visibility: nil,
                banned: nil, banReason: nil, subscriptions: nil, favorited: nil, lifetimeSubscriptions: nil,
                lifetimeFavorited: nil, views: nil, dependencyIds: [], tags: tags)
        }
        let ordered = [row("990", Int.max, tags: ["Web"]), row("991", 2, tags: ["Scene"]),
            row("992", 2, tags: ["Web"]), row("993", nil, tags: ["Scene"]),
            row("994", 0, tags: ["Web"]), row("995", Int.min, tags: ["Scene"])]
        let reversed = Array(ordered.reversed())
        let reversedStable = [ordered[0], ordered[2], ordered[1], ordered[4], ordered[3], ordered[5]]
        for sort in [SteamWorkshopPersonalSort.subscriptionDate, .lastUpdated, .fileSize] {
            projection.personalSort = sort
            store.resetFor(key: store.makePersonalKey(source: .myFavorites, accountSteamID: "a",
                contentMode: .all, filters: .none, search: "", window: .allTime, personalSort: sort))
            precondition(projection.steamKitPersonalPostProcess(ordered) == ordered,
                "All displayed rows already in the requested numeric order keep exactly their source ties")
            precondition(projection.steamKitPersonalPostProcess(reversed) == reversedStable,
                "A disordered reply still applies the existing stable numeric sort, including absent-versus-zero ties")
            store.resetFor(key: store.makePersonalKey(source: .myFavorites, accountSteamID: "a",
                contentMode: .web, filters: .none, search: "", window: .allTime, personalSort: sort))
            precondition(projection.steamKitPersonalPostProcess(ordered) == [ordered[0], ordered[2], ordered[4]],
                "Ordered numeric rows still go through the original requested content type filter")
        }
        await client.stop(shutdownTimeout: 0)
        print("PERSONAL NUMERIC ORDER pre-sorted, reverse ties, optional extrema and existing filter")
    }

}
