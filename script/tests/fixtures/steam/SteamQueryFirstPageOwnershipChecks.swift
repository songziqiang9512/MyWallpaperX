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
}
