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
    }
}
