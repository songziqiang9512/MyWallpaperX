import Combine
import Foundation

/// Responses deliberately ignore task cancellation. The real Session must
/// reject an obsolete response even when a transport completes after cancel.
@MainActor final class ControlledBrowseClient {
    struct Request {
        let query: OnlineImageBrowserSession.Query
        let page: OnlineImagePageRequest
        let scope: String
        let refreshAuthorSnapshot: Bool
        let authorSnapshot: PixivAuthorPageSnapshot?
    }
    var scope = "pixiv-anonymous"
    private(set) var requests: [Request] = []
    private(set) var completed = Set<Int>()
    private var pending: [Int: CheckedContinuation<OnlineImagePage, Error>] = [:]

    func page(query: WallhavenQuery, request: OnlineImagePageRequest) async throws -> OnlineImagePage {
        try await fetch(.wallhaven(query), page: request, refreshAuthorSnapshot: false, authorSnapshot: nil)
    }
    func page(query: PixivQuery, request: OnlineImagePageRequest,
              refreshAuthorSnapshot: Bool, authorSnapshot: PixivAuthorPageSnapshot? = nil) async throws -> OnlineImagePage {
        try await fetch(.pixiv(query), page: request, refreshAuthorSnapshot: refreshAuthorSnapshot, authorSnapshot: authorSnapshot)
    }
    private func fetch(_ query: OnlineImageBrowserSession.Query, page: OnlineImagePageRequest,
                       refreshAuthorSnapshot: Bool, authorSnapshot: PixivAuthorPageSnapshot?) async throws -> OnlineImagePage {
        let index = requests.count
        requests.append(.init(query: query, page: page, scope: scope,
                              refreshAuthorSnapshot: refreshAuthorSnapshot, authorSnapshot: authorSnapshot))
        defer { completed.insert(index) }
        return try await withCheckedThrowingContinuation { pending[index] = $0 }
    }
    func respond(_ index: Int, _ result: Result<OnlineImagePage, Error>) {
        guard let continuation = pending.removeValue(forKey: index) else {
            preconditionFailure("Response must target one outstanding request")
        }
        continuation.resume(with: result)
    }
}

/// Only the Session's acquisition leaf is replaced; there is no second cache,
/// query owner, cancellation policy or local library projection in this stub.
@MainActor final class OnlineImageLibrary {
    let client = ControlledBrowseClient()
    var pixivScope = "pixiv-anonymous"
    var wallhavenScope = "wallhaven-key-0"
    var pixivScopeAfterPreparation: String?
    var wallhavenScopeAfterPreparation: String?
    func requestScope(_ source: OnlineImageSource) -> String { source == .pixiv ? pixivScope : wallhavenScope }
    func prepareWallhaven() async -> ControlledBrowseClient {
        if let wallhavenScopeAfterPreparation {
            wallhavenScope = wallhavenScopeAfterPreparation; self.wallhavenScopeAfterPreparation = nil
        }
        client.scope = wallhavenScope
        return client
    }
    func preparePixiv() async -> ControlledBrowseClient {
        if let pixivScopeAfterPreparation {
            pixivScope = pixivScopeAfterPreparation; self.pixivScopeAfterPreparation = nil
        }
        client.scope = pixivScope
        return client
    }
}

private struct BrowseFixtureFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor private func waitFor(_ message: String, _ condition: () -> Bool) async throws {
    for _ in 0..<1000 {
        if condition() { return }
        try await Task.sleep(nanoseconds: 1_000_000)
    }
    throw BrowseFixtureFailure(message: "Timed out: " + message)
}

@MainActor private func request(_ library: OnlineImageLibrary, count: Int) async throws -> Int {
    try await waitFor("request \(count)") { library.client.requests.count >= count }
    return count - 1
}

@MainActor private func respond(_ library: OnlineImageLibrary, index: Int,
                               result: Result<OnlineImagePage, Error>) async throws {
    library.client.respond(index, result)
    try await waitFor("delivery \(index)") { library.client.completed.contains(index) }
    // The controlled leaf has returned; let the real Session consume its value.
    await Task.yield()
}

@MainActor private func artwork(_ source: OnlineImageSource, _ id: String, _ title: String? = nil) -> OnlineImageArtwork {
    .init(source: source, artworkID: id, title: title ?? id,
          sourceURL: URL(string: "https://example.invalid/artwork/" + id)!, kind: .image)
}

@MainActor private func cacheAndPagination(_ checks: inout [String: Bool], source: OnlineImageSource) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: source, library: library)
    func isCompleteTerminal(_ values: [OnlineImageBrowserSession.State], before: OnlineImageBrowserSession.State,
                            final: OnlineImageBrowserSession.State) -> Bool {
        let changed = values.filter {
            $0.total != before.total || $0.checkedAt != before.checkedAt
                || $0.hasLoaded != before.hasLoaded || $0.isLoading != before.isLoading
        }
        guard changed.count == 1 else { return false }
        let value = changed[0]
        return value.total == final.total && value.checkedAt != nil && value.checkedAt == final.checkedAt
            && value.hasLoaded == final.hasLoaded && value.isLoading == final.isLoading
            && value.hasLoaded && !value.isLoading
    }
    var resetStates: [OnlineImageBrowserSession.State] = []
    session.onResetScroll = { [weak session] in
        if let session { resetStates.append(session.state) }
    }
    let prefix = source.rawValue + ":"
    let second = OnlineImagePageRequest(page: 2, seed: "fixed-seed", date: "20261025", offset: 24)
    let third = OnlineImagePageRequest(page: 3, seed: "fixed-seed", date: "20261025", offset: 48)
    session.enter()
    let initial = try await request(library, count: 1)
    session.enter(); session.enter(); await Task.yield()
    checks[prefix + "repeated-entry-coalesces-the-inflight-initial-page"] = library.client.requests.count == 1
    let first = [artwork(source, "11", "first"), artwork(source, "11", "duplicate"), artwork(source, "12")]
    var resetPublications: [OnlineImageBrowserSession.State] = []
    let resetObservation = session.$state.dropFirst().sink { resetPublications.append($0) }
    try await respond(library, index: initial, result: .success(.init(items: first, next: second, total: 72)))
    try await waitFor("initial page") { !session.state.isLoading }
    resetObservation.cancel()
    checks[prefix + "accepted-reset-receipts-keep-only-rows-before-scroll-and-one-terminal"] =
        resetPublications.count == 2 && resetPublications[0].items == session.state.items
        && resetPublications[0].isLoading && !resetPublications[1].isLoading
    checks[prefix + "initial-page-deduplicates-in-first-occurrence-order"] = session.state.items.map(\.artworkID) == ["11", "12"]
        && session.state.items.first?.title == "first"
    checks[prefix + "reset-callback-keeps-items-before-terminal-status-publication"] = resetStates.count == 1
        && resetStates[0].items == session.state.items && resetStates[0].firstPageIDs == first.map(\.id)
        && resetStates[0].next == second && resetStates[0].isLoading && !resetStates[0].hasLoaded
        && resetStates[0].checkedAt == nil && resetStates[0].total == nil
        && session.state.total == 72 && session.state.checkedAt != nil && session.state.hasLoaded && !session.state.isLoading
    session.leave(); session.enter(); session.enter(); session.setQuery(session.state.query)
    await Task.yield()
    checks[prefix + "same-query-reentry-within-five-minutes-does-not-request"] = library.client.requests.count == 1
        && session.state.items.map(\.artworkID) == ["11", "12"] && !session.state.isLoading
    session.loadMore()
    let continuation = try await request(library, count: 2)
    checks[prefix + "pagination-preserves-source-continuation-facts"] = library.client.requests[continuation].page == second
    var continuationItems: [[OnlineImageArtwork]] = []
    let continuationObservation = session.$state.map(\.items).removeDuplicates().dropFirst().sink { continuationItems.append($0) }
    var continuationStates: [OnlineImageBrowserSession.State] = []
    let continuationBefore = session.state
    let terminalObservation = session.$state.dropFirst().sink { continuationStates.append($0) }
    try await respond(library, index: continuation, result: .success(.init(items: [
        artwork(source, "12", "updated-12"), artwork(source, "13", "old-13"),
        artwork(source, "13", "updated-13"), artwork(source, "11", "updated-11"), artwork(source, "14")
    ], next: third, total: 73)))
    try await waitFor("second page") { !session.state.isLoading }
    checks[prefix + "append-deduplicates-updates-existing-values-and-keeps-first-position"] = session.state.items.map(\.artworkID) == ["11", "12", "13", "14"]
        && session.state.items.map(\.title) == ["updated-11", "updated-12", "updated-13", "14"]
    checks[prefix + "continuation-publishes-one-merged-items-change"] = continuationItems.count == 1
    checks[prefix + "continuation-never-publishes-partially-merged-items"] = !continuationItems.isEmpty
        && continuationItems.allSatisfy { $0 == session.state.items }
    continuationObservation.cancel()
    checks[prefix + "accepted-continuation-has-no-intermediate-publication"] =
        continuationStates.count == 1 && continuationStates[0].next == third
    checks[prefix + "continuation-publishes-one-complete-terminal-state"] = session.state.total == 73
        && isCompleteTerminal(continuationStates, before: continuationBefore, final: session.state)
    terminalObservation.cancel()

    session.fixtureExpireCache(); session.enter()
    let background = try await request(library, count: 3)
    checks[prefix + "stale-reentry-keeps-all-cached-pages-visible-before-response"] = session.state.items.map(\.artworkID) == ["11", "12", "13", "14"]
        && session.state.next == third && library.client.requests[background].page == .init()
    let sameIDs = [artwork(source, "11", "fresh-11"), artwork(source, "11", "fresh-duplicate"), artwork(source, "12", "fresh-12")]
    var backgroundStates: [OnlineImageBrowserSession.State] = []
    let backgroundBefore = session.state
    let backgroundObservation = session.$state.dropFirst().sink { backgroundStates.append($0) }
    try await respond(library, index: background, result: .success(.init(items: sameIDs, next: second, total: nil)))
    try await waitFor("unchanged background page") { !session.state.isLoading }
    checks[prefix + "background-home-refresh-keeps-multipage-order-and-continuation"] = session.state.items.map(\.artworkID) == ["11", "12", "13", "14"]
        && session.state.next == third && session.state.items[1].title == "fresh-12"
    checks[prefix + "same-home-identities-do-not-create-new-content-notice"] = session.state.notice == nil
    checks[prefix + "background-publishes-one-complete-terminal-state-and-clears-total"] = session.state.total == nil
        && isCompleteTerminal(backgroundStates, before: backgroundBefore, final: session.state)
    checks[prefix + "accepted-background-refresh-is-one-complete-publication"] = backgroundStates.count == 1
    backgroundObservation.cancel()
    session.fixtureExpireCache(); session.enter()
    let rawChange = try await request(library, count: 4)
    let changedDuplicates = [first[0], first[2], first[1]]
    try await respond(library, index: rawChange, result: .success(.init(items: changedDuplicates, next: second)))
    try await waitFor("only raw duplicate order changed") { !session.state.isLoading }
    checks[prefix + "raw-duplicate-order-change-is-compared-and-first-page-identities-survive"] =
        session.state.notice != nil && session.state.firstPageIDs == first.map(\.id)
        && session.state.items.map(\.artworkID) == ["11", "12", "13", "14"] && session.state.next == third
    session.fixtureExpireCache(); session.enter()
    let changed = try await request(library, count: 5)
    try await respond(library, index: changed, result: .success(.init(items: [
        artwork(source, "15"), artwork(source, "11", "changed-11"), artwork(source, "12"),
        artwork(source, "14", "old-tail"), artwork(source, "14", "fresh-tail")
    ], next: second, total: 73)))
    try await waitFor("changed background page") { !session.state.isLoading }
    checks[prefix + "changed-home-creates-notice-without-inserting-or-reordering-cached-rows"] = session.state.notice != nil
        && session.state.items.map(\.artworkID) == ["11", "12", "13", "14"] && session.state.next == third
    checks[prefix + "background-refresh-updates-loaded-tail-without-touching-origin-snapshot"] =
        session.state.items.last?.title == "fresh-tail" && session.state.firstPageIDs == first.map(\.id)
    session.loadMore()
    let afterRefresh = try await request(library, count: 6)
    try await respond(library, index: afterRefresh, result: .success(.init(items: [
        artwork(source, "15", "added"), artwork(source, "14", "continued"), artwork(source, "15", "last")
    ], next: nil)))
    try await waitFor("continuation after changed background page") { !session.state.isLoading }
    checks[prefix + "continuation-alone-appends-unseen-home-items-at-their-first-position"] =
        library.client.requests[afterRefresh].page == third && session.state.next == nil
        && session.state.items.map(\.artworkID) == ["11", "12", "13", "14", "15"]
        && session.state.items.suffix(2).map(\.title) == ["continued", "last"]
    session.leave()
}

@MainActor private func queryAndCancellation(_ checks: inout [String: Bool]) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: .wallhaven, library: library)
    session.setSearch("old query")
    let old = try await request(library, count: 1)
    session.setSearch("  new query  ")
    let current = try await request(library, count: 2)
    checks["query-change-resets-items-and-trims-search-before-new-request"] = session.state.query.search == "new query"
        && library.client.requests[current].query.search == "new query" && session.state.items.isEmpty
    try await respond(library, index: old, result: .success(.init(items: [artwork(.wallhaven, "21")], next: nil)))
    checks["late-old-query-cannot-publish-or-clear-current-loading"] = session.state.items.isEmpty
        && session.state.query.search == "new query" && session.state.isLoading && session.state.error == nil
    let continuation = OnlineImagePageRequest(page: 2, seed: "query-seed")
    try await respond(library, index: current, result: .success(.init(items: [artwork(.wallhaven, "22")], next: continuation)))
    try await waitFor("new query") { !session.state.isLoading }
    session.loadMore()
    let oldMore = try await request(library, count: 3)
    session.setSearch("third query")
    let third = try await request(library, count: 4)
    try await respond(library, index: oldMore, result: .failure(CancellationError()))
    checks["cancelled-old-page-cannot-clear-new-page-loading-or-publish-an-error"] = session.state.query.search == "third query"
        && session.state.isLoading && session.state.error == nil && session.state.items.isEmpty
    try await respond(library, index: third, result: .success(.init(items: [artwork(.wallhaven, "23")], next: nil)))
    try await waitFor("third query") { !session.state.isLoading }
    checks["only-current-query-result-is-published"] = session.state.items.map(\.artworkID) == ["23"]
    session.leave()
}

@MainActor private func refreshFailure(_ checks: inout [String: Bool]) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: .wallhaven, library: library)
    var replacements = 0
    session.onBrowseContextChange = { replacements += 1 }
    let next = OnlineImagePageRequest(page: 2, seed: "refresh-seed")
    session.enter()
    let first = try await request(library, count: 1)
    try await respond(library, index: first, result: .success(.init(items: [artwork(.wallhaven, "31")], next: next)))
    try await waitFor("refresh initial") { !session.state.isLoading }
    session.loadMore()
    let more = try await request(library, count: 2)
    let third = OnlineImagePageRequest(page: 3, seed: "refresh-seed")
    try await respond(library, index: more, result: .success(.init(items: [artwork(.wallhaven, "32")], next: third)))
    try await waitFor("refresh second page") { !session.state.isLoading }
    let old = session.state
    session.refresh()
    let failed = try await request(library, count: 3)
    checks["explicit-refresh-displays-old-pages-until-success"] = session.state.items == old.items
        && session.state.next == old.next && session.state.isLoading && session.state.refreshToken != old.refreshToken
    try await respond(library, index: failed, result: .failure(OnlineImageError.message("controlled refresh failure")))
    try await waitFor("refresh failure") { !session.state.isLoading }
    checks["failed-explicit-refresh-retains-old-pages-and-continuation"] = session.state.items == old.items
        && session.state.next == old.next && session.state.hasLoaded && session.state.error == "controlled refresh failure"
    checks["failed-explicit-refresh-classifies-retry-with-old-continuation"] = session.state.hasFirstPageFailure
    session.retryFirstPage()
    let retry = try await request(library, count: 4)
    checks["failed-explicit-refresh-can-be-retried-at-home-page"] = library.client.requests[retry].page == .init()
        && session.state.error == nil && session.state.items == old.items
    try await respond(library, index: retry, result: .success(.init(items: [artwork(.wallhaven, "33")], next: next)))
    try await waitFor("refresh retry") { !session.state.isLoading }
    checks["successful-explicit-refresh-replaces-old-pages-once"] = session.state.items.map(\.artworkID) == ["33"]
        && session.state.next == next && session.state.error == nil
    checks["pagination-and-same-query-refresh-keep-the-selection-scope"] = replacements == 0
    session.leave()
}

@MainActor private func refreshFailureRetainsCursors(_ checks: inout [String: Bool]) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: .wallhaven, library: library)
    session.enter()
    let first = try await request(library, count: 1)
    let second = OnlineImagePageRequest(page: 2, seed: "refresh-cursor-seed")
    try await respond(library, index: first, result: .success(.init(items: [artwork(.wallhaven, "71")], next: second)))
    try await waitFor("refresh cursor initial") { !session.state.isLoading }
    session.loadMore()
    let more = try await request(library, count: 2)
    let third = OnlineImagePageRequest(page: 3, seed: "refresh-cursor-seed")
    try await respond(library, index: more, result: .success(.init(items: [artwork(.wallhaven, "72")], next: third)))
    try await waitFor("refresh cursor second page") { !session.state.isLoading }
    let oldItems = session.state.items
    session.refresh()
    let failed = try await request(library, count: 3)
    try await respond(library, index: failed, result: .failure(OnlineImageError.message("controlled refresh failure")))
    try await waitFor("refresh cursor failure") { !session.state.isLoading }
    checks["failed-manual-refresh-retains-old-pages-and-next"] =
        session.state.items == oldItems && session.state.next == third
    session.loadMore()
    let thirdPage = try await request(library, count: 4)
    try await respond(library, index: thirdPage,
        result: .success(.init(items: [artwork(.wallhaven, "73")], next: .init())))
    try await waitFor("refresh cursor third page") { !session.state.isLoading }
    checks["failed-manual-refresh-keeps-old-cursor-dedupe"] =
        session.state.next == nil && session.state.items.map(\.artworkID) == ["71", "72", "73"]
    session.leave()
}

@MainActor private func revalidationFailure(_ checks: inout [String: Bool], source: OnlineImageSource) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: source, library: library)
    let next = OnlineImagePageRequest(page: 2, offset: 24)
    let third = OnlineImagePageRequest(page: 3, offset: 48)
    var resets = 0
    session.onResetScroll = { resets += 1 }
    session.openAuthor(.init(source: source, id: "75"))
    let first = try await request(library, count: 1)
    try await respond(library, index: first, result: .success(.init(items: [artwork(source, "71")], next: next)))
    try await waitFor("author initial") { !session.state.isLoading }
    session.loadMore()
    let second = try await request(library, count: 2)
    try await respond(library, index: second, result: .success(.init(items: [artwork(source, "72")], next: third)))
    try await waitFor("author loaded continuation") { !session.state.isLoading }
    let token = session.state.refreshToken, beforeReset = resets
    session.fixtureExpireCache(); let checkedBeforeFailure = session.state.checkedAt
    session.enter()
    let stale = try await request(library, count: 3)
    try await respond(library, index: stale, result: .failure(OnlineImageError.rateLimited))
    try await waitFor("author background failure") { !session.state.isLoading }
    checks[source.rawValue + ":stale-author-failure-keeps-rows-and-old-continuation"] =
        session.state.hasFirstPageFailure && session.state.next == third
        && session.state.items.map(\.artworkID) == ["71", "72"] && session.state.checkedAt == checkedBeforeFailure
    session.retryFirstPage()
    let retry = try await request(library, count: 4)
    checks[source.rawValue + ":retry-revalidates-home-without-replacing-author-snapshot"] =
        library.client.requests[retry].page == .init() && !library.client.requests[retry].refreshAuthorSnapshot
        && session.state.refreshToken == token && resets == beforeReset
    try await respond(library, index: retry, result: .success(.init(items: [artwork(source, "71", "updated")], next: nil)))
    try await waitFor("author background retry") { !session.state.isLoading }
    checks[source.rawValue + ":home-retry-keeps-old-pagination-and-anchor"] =
        !session.state.hasFirstPageFailure && session.state.items.map(\.title) == ["updated", "72"]
        && session.state.next == third && resets == beforeReset && session.state.checkedAt != checkedBeforeFailure
    session.refresh()
    let refresh = try await request(library, count: 5)
    try await respond(library, index: refresh, result: .failure(OnlineImageError.rateLimited))
    try await waitFor("author explicit failure") { !session.state.isLoading }
    session.retryFirstPage()
    let secondRetry = try await request(library, count: 6)
    checks[source.rawValue + ":retry-explicit-author-refresh-keeps-explicit-intent"] =
        library.client.requests[secondRetry].page == .init()
        && library.client.requests[secondRetry].refreshAuthorSnapshot == (source == .pixiv)
        && session.state.refreshToken != token
    try await respond(library, index: secondRetry, result: .success(.init(items: [artwork(source, "73")], next: nil)))
    try await waitFor("author explicit retry") { !session.state.isLoading }
    checks[source.rawValue + ":explicit-author-retry-replaces-old-pagination"] =
        session.state.items.map(\.artworkID) == ["73"] && session.state.next == nil && resets == beforeReset + 1
}

@MainActor private func emptyFilteredPages(_ checks: inout [String: Bool]) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: .pixiv, library: library)
    let query = PixivQuery(search: "filtered", ranking: .weekly, workType: .manga)
    session.setQuery(.pixiv(query))
    let first = try await request(library, count: 1)
    let next = OnlineImagePageRequest(page: 2, date: "20261025", offset: 12)
    try await respond(library, index: first, result: .success(.init(items: [], next: next, total: 25)))
    try await waitFor("empty filtered home") { !session.state.isLoading }
    checks["filtered-empty-home-keeps-server-continuation"] = session.state.hasLoaded && session.state.items.isEmpty && session.state.next == next
    session.loadMore()
    let second = try await request(library, count: 2)
    let third = OnlineImagePageRequest(page: 3, date: "20261025", offset: 24)
    try await respond(library, index: second, result: .success(.init(items: [], next: third, total: 25)))
    try await waitFor("second empty filtered page") { !session.state.isLoading }
    session.loadMore()
    let last = try await request(library, count: 3)
    checks["consecutive-filtered-empty-pages-can-continue-with-exact-query-and-offset"] = library.client.requests[second].page == next
        && library.client.requests[last].page == third && library.client.requests[last].query == .pixiv(query)
    try await respond(library, index: last, result: .success(.init(items: [artwork(.pixiv, "41")], next: nil, total: 25)))
    try await waitFor("filtered final page") { !session.state.isLoading }
    checks["filtered-empty-pages-do-not-hide-later-visible-work"] = session.state.items.map(\.artworkID) == ["41"] && session.state.next == nil
    session.leave()
}

@MainActor private func authorReturn(_ checks: inout [String: Bool], source: OnlineImageSource) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: source, library: library)
    let prefix = source.rawValue + ":"
    var captures = 0, restores = 0
    session.onCaptureReturnScroll = { captures += 1 }
    session.onRestoreReturnScroll = { restores += 1 }
    let query: OnlineImageBrowserSession.Query = source == .pixiv
        ? .pixiv(PixivQuery(search: "origin search", ranking: .monthly, workType: .illustrations))
        : .wallhaven(WallhavenQuery(search: "origin search", sorting: .favorites, purity: "110", ratios: ["16x9"]))
    let second = OnlineImagePageRequest(page: 2, date: "20261024", offset: 24)
    session.setQuery(query)
    let first = try await request(library, count: 1)
    try await respond(library, index: first, result: .success(.init(items: [artwork(source, "51")], next: second, total: 100)))
    try await waitFor("origin first page") { !session.state.isLoading }
    session.loadMore()
    let more = try await request(library, count: 2)
    let third = OnlineImagePageRequest(page: 3, date: "20261024", offset: 48)
    try await respond(library, index: more, result: .success(.init(items: [artwork(source, "52")], next: third, total: 100)))
    try await waitFor("origin second page") { !session.state.isLoading }
    let origin = session.state
    session.openAuthor(.init(source: source == .pixiv ? .wallhaven : .pixiv, id: "77", name: "Wrong source"))
    checks[prefix + "author-from-another-source-cannot-change-the-query"] = session.state.query == origin.query && !session.hasReturnContext
    let authorIdentity = OnlineImageAuthor(source: source, id: "77", name: "作者名字")
    session.openAuthor(authorIdentity)
    let author = try await request(library, count: 3)
    let authorQuery: OnlineImageBrowserSession.Query
    switch query {
    case .pixiv(var value): value.search = ""; value.authorID = "77"; authorQuery = .pixiv(value)
    case .wallhaven(var value): value.search = ""; value.authorUsername = "77"; authorQuery = .wallhaven(value)
    }
    checks[prefix + "author-entry-captures-one-origin-and-clears-only-source-search"] = captures == 1 && session.hasReturnContext
        && library.client.requests[author].query == authorQuery && !library.client.requests[author].refreshAuthorSnapshot
        && session.state.author == authorIdentity && session.state.query.authorIdentifier == authorIdentity.id
    try await respond(library, index: author, result: .success(.init(items: [artwork(source, "53")], next: .init(page: 2))))
    try await waitFor("author page") { !session.state.isLoading }
    let filteredQuery: OnlineImageBrowserSession.Query
    switch authorQuery {
    case .pixiv(var value): value.workType = .manga; value.ai = .hide; filteredQuery = .pixiv(value)
    case .wallhaven(var value): value.categories = "010"; value.order = .asc; filteredQuery = .wallhaven(value)
    }
    session.setQuery(filteredQuery)
    let filtered = try await request(library, count: 4)
    checks[prefix + "author-filter-preserves-label-snapshot-and-original-return-context"] = session.hasReturnContext && captures == 1
        && library.client.requests[filtered].query == filteredQuery && !library.client.requests[filtered].refreshAuthorSnapshot
        && session.state.author == authorIdentity
    try await respond(library, index: filtered, result: .success(.init(items: [artwork(source, "54")], next: nil)))
    try await waitFor("author filtered page") { !session.state.isLoading }
    session.openAuthor(.init(source: source, id: "77"))
    await Task.yield()
    checks[prefix + "same-author-entry-reuses-the-current-context-and-known-name"] = library.client.requests.count == 4
        && session.state.author == authorIdentity && session.state.query == filteredQuery && captures == 1
    session.openAuthor(.init(source: source, id: "88", name: "另一位作者"))
    let laterAuthor = try await request(library, count: 5)
    if session.restoreReturnContext() { session.enter() }
    checks[prefix + "author-back-restores-original-query-pages-and-continuation"] = session.state.query == origin.query
        && session.state.items == origin.items && session.state.next == origin.next && session.state.firstPageIDs == origin.firstPageIDs
        && session.state.total == origin.total && session.state.checkedAt == origin.checkedAt && session.state.refreshToken == origin.refreshToken
        && !session.hasReturnContext && captures == 1 && restores == 1 && !session.state.isLoading && session.state.author == nil
    try await respond(library, index: laterAuthor, result: .success(.init(items: [artwork(source, "55")], next: nil)))
    checks[prefix + "author-response-after-back-cannot-overwrite-restored-origin"] = session.state.query == origin.query
        && session.state.items == origin.items && session.state.next == origin.next && session.state.error == nil
    session.enter(); await Task.yield()
    checks[prefix + "fresh-restored-origin-reentry-does-not-refetch"] = library.client.requests.count == 5
    session.openAuthor(authorIdentity)
    let revisit = try await request(library, count: 6)
    try await respond(library, index: revisit, result: .success(.init(items: [artwork(source, "56")], next: nil)))
    try await waitFor("author revisited") { !session.state.isLoading }
    session.setSearch(" new search ")
    let search = try await request(library, count: 7)
    checks[prefix + "editing-search-exits-author-mode-and-clears-its-return-context"] = session.state.query.authorIdentifier == nil
        && session.state.query.search == "new search" && session.state.author == nil && !session.hasReturnContext
        && library.client.requests[search].query == session.state.query
    try await respond(library, index: search, result: .success(.init(items: [], next: nil)))
    try await waitFor("new search") { !session.state.isLoading }
    session.leave()
}

@MainActor private func authorReturnToUnloadedOrigin(_ checks: inout [String: Bool], source: OnlineImageSource) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: source, library: library)
    session.setSearch("origin still loading")
    let origin = try await request(library, count: 1)
    let query = session.state.query
    session.openAuthor(.init(source: source, id: "77", name: "作者"))
    let author = try await request(library, count: 2)
    let recovered = session.restoreReturnContext()
    checks[source.rawValue + ":restoring-unloaded-search-without-entry-stays-idle"] = recovered
        && session.state.query == query && !session.state.isLoading && library.client.requests.count == 2
    session.enter()
    let restored = try await request(library, count: 3)
    checks[source.rawValue + ":author-back-restarts-an-unloaded-origin"] = session.state.query == query
        && library.client.requests[restored].query == query && session.state.isLoading && !session.state.hasLoaded
        && !session.hasReturnContext && session.state.author == nil
    var latePublications = 0
    let lateObservation = session.$state.dropFirst().sink { _ in latePublications += 1 }
    try await respond(library, index: origin, result: .success(.init(items: [artwork(source, "old-origin")], next: nil)))
    try await respond(library, index: author, result: .success(.init(items: [artwork(source, "old-author")], next: nil)))
    checks[source.rawValue + ":late-origin-and-author-do-not-overwrite-restarted-origin"] = session.state.items.isEmpty && session.state.isLoading
    checks[source.rawValue + ":late-origin-and-author-produce-no-state-publication"] = latePublications == 0
    lateObservation.cancel()
    try await respond(library, index: restored, result: .success(.init(items: [artwork(source, "current-origin")], next: nil)))
    try await waitFor("restored unloaded origin") { !session.state.isLoading }
    checks[source.rawValue + ":unloaded-origin-eventually-publishes-current-request"] = session.state.hasLoaded
        && session.state.items.map(\.artworkID) == ["current-origin"]
    session.fixtureExpireCache()
    let stale = session.state
    session.openAuthor(.init(source: source, id: "88"))
    let pending = try await request(library, count: 4)
    var leaving: [OnlineImageBrowserSession.State] = []
    let observation = session.$state.dropFirst().sink { leaving.append($0) }
    let returned = session.restoreReturnContext()
    session.leave()
    try await respond(library, index: pending, result: .success(.init(items: [], next: nil)))
    observation.cancel()
    checks[source.rawValue + ":cancel-publishes-author-idle-then-restored-query-but-hide-stays-quiet"] =
        leaving.count == 2 && !leaving[0].isLoading && leaving[0].query.authorIdentifier == "88"
        && !leaving[1].isLoading && leaving[1].query == query
    checks[source.rawValue + ":restoring-expired-origin-defers-refresh-until-entry"] = returned && !session.state.isLoading
        && session.state.query == query && session.state.items == stale.items && session.state.checkedAt == stale.checkedAt
        && library.client.requests.count == 4
    session.enter(); session.enter()
    let validate = try await request(library, count: 5)
    checks[source.rawValue + ":reentering-expired-origin-revalidates-once"] = library.client.requests.count == 5
        && library.client.requests[validate].query == query && library.client.requests[validate].page == .init()
    try await respond(library, index: validate, result: .success(.init(items: stale.items, next: nil)))
    try await waitFor("revalidated restored origin") { !session.state.isLoading }
    session.leave()
}

@MainActor private func scopeChanges(_ checks: inout [String: Bool]) async throws {
    let library = OnlineImageLibrary()
    library.pixivScope = "account-a"
    let session = OnlineImageBrowserSession(source: .pixiv, library: library)
    var replacements = 0
    session.onBrowseContextChange = { replacements += 1 }
    session.enter()
    let old = try await request(library, count: 1)
    library.pixivScope = "account-b"; session.enter()
    let current = try await request(library, count: 2)
    checks["scope-change-on-enter-invalidates-old-cache-and-starts-current-scope"] = library.client.requests[old].scope == "account-a"
        && library.client.requests[current].scope == "account-b" && session.state.items.isEmpty && !session.state.hasLoaded
    try await respond(library, index: old, result: .success(.init(items: [artwork(.pixiv, "61")], next: nil)))
    checks["old-scope-late-response-cannot-publish-or-clear-current-loading"] = session.state.items.isEmpty && session.state.isLoading
    try await respond(library, index: current, result: .success(.init(items: [artwork(.pixiv, "62")], next: nil)))
    try await waitFor("current scope") { !session.state.isLoading }
    session.openAuthor(.init(source: .pixiv, id: "77", name: "作者"))
    let author = try await request(library, count: 3)
    library.pixivScope = "account-c"; session.resetScope()
    checks["explicit-scope-reset-clears-author-origin-and-visible-account-state"] = !session.hasReturnContext
        && session.state.items.isEmpty && session.state.next == nil && !session.state.hasLoaded && !session.state.isLoading
    checks["scope-reset-preserves-only-the-explicit-author-query-label"] = session.state.author == .init(source: .pixiv, id: "77", name: "作者")
        && session.state.query.authorIdentifier == "77"
    session.enter()
    let latest = try await request(library, count: 4)
    try await respond(library, index: author, result: .failure(OnlineImageError.message("obsolete account failure")))
    checks["old-scope-error-cannot-clear-new-scope-loading"] = session.state.isLoading && session.state.error == nil
    try await respond(library, index: latest, result: .success(.init(items: [artwork(.pixiv, "63")], next: nil)))
    try await waitFor("latest scope") { !session.state.isLoading }
    checks["only-current-scope-work-remains-visible"] = session.state.items.map(\.artworkID) == ["63"]
    checks["account-scope-change-and-author-navigation-replace-the-selection-scope"] = replacements == 3
    session.leave()
}

@MainActor private func preparedCookieScope(_ checks: inout [String: Bool]) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: .pixiv, library: library)
    library.pixivScopeAfterPreparation = "restored-cookie-scope"
    session.enter()
    let first = try await request(library, count: 1)
    session.enter(); await Task.yield()
    checks["prepared-cookie-scope-does-not-cancel-an-already-current-held-home-page"] = library.client.requests.count == 1
        && session.state.isLoading
    let next = OnlineImagePageRequest(page: 2, date: "20261025", offset: 24)
    try await respond(library, index: first, result: .success(.init(items: [artwork(.pixiv, "81")], next: next)))
    try await waitFor("prepared cookie home") { !session.state.isLoading }
    session.loadMore()
    let second = try await request(library, count: 2)
    let third = OnlineImagePageRequest(page: 3, date: "20261025", offset: 48)
    try await respond(library, index: second, result: .success(.init(items: [artwork(.pixiv, "82")], next: third)))
    try await waitFor("prepared cookie continuation") { !session.state.isLoading }
    checks["first-cookie-preparation-binds-the-actual-restored-scope"] = library.client.requests[first].scope == "restored-cookie-scope"
        && library.client.requests[second].page == next && session.state.items.map(\.artworkID) == ["81", "82"]
    session.leave(); session.enter(); await Task.yield()
    checks["first-cookie-restoration-keeps-five-minute-multipage-cache-without-refetch"] = library.client.requests.count == 2
        && session.state.items.map(\.artworkID) == ["81", "82"] && session.state.next == third && !session.state.isLoading
    session.leave()
}

@MainActor private func sourceScopeConsumption(_ checks: inout [String: Bool], source: OnlineImageSource) async throws {
    let library = OnlineImageLibrary()
    func changeScope(_ value: String) {
        if source == .pixiv { library.pixivScope = value } else { library.wallhavenScope = value }
    }
    func changeScopeDuringPreparation(_ value: String) {
        if source == .pixiv { library.pixivScopeAfterPreparation = value } else { library.wallhavenScopeAfterPreparation = value }
    }
    let prefix = source.rawValue + ":"
    changeScope("scope-a")
    let session = OnlineImageBrowserSession(source: source, library: library)
    session.enter()
    let first = try await request(library, count: 1)
    let oldNext = OnlineImagePageRequest(page: 2, seed: "old-scope-seed", date: "20261024", offset: 24)
    try await respond(library, index: first, result: .success(.init(items: [artwork(source, "91")], next: oldNext)))
    try await waitFor("scope a home") { !session.state.isLoading }
    session.loadMore()
    let staleSuccess = try await request(library, count: 2)
    changeScope("scope-b") // No App callback, enter, or explicit reset accompanies this change.
    try await respond(library, index: staleSuccess, result: .success(.init(items: [artwork(source, "92")], next: .init(page: 3))))
    checks[prefix + "late-old-scope-success-revokes-cache-and-finishes-loading-without-ui-reset"] = !session.state.isLoading
        && !session.state.hasLoaded && session.state.items.isEmpty && session.state.next == nil && session.state.error == nil
        && library.client.requests.count == 2
    session.enter()
    let current = try await request(library, count: 3)
    let nextB = OnlineImagePageRequest(page: 2, seed: "scope-b-seed", offset: 24)
    checks[prefix + "scope-revocation-can-restart-at-home-without-hidden-network-loop"] = library.client.requests[current].page == .init()
        && library.client.requests[current].scope == "scope-b"
    try await respond(library, index: current, result: .success(.init(items: [artwork(source, "93")], next: nextB)))
    try await waitFor("scope b home") { !session.state.isLoading }
    session.loadMore()
    let staleFailure = try await request(library, count: 4)
    changeScope("scope-c")
    try await respond(library, index: staleFailure, result: .failure(OnlineImageError.message("old scope failure")))
    checks[prefix + "late-old-scope-failure-does-not-leave-loading-or-account-error"] = !session.state.isLoading
        && session.state.items.isEmpty && session.state.error == nil && !session.state.hasLoaded && library.client.requests.count == 4
    session.enter()
    let nextHome = try await request(library, count: 5)
    let nextC = OnlineImagePageRequest(page: 2, seed: "shared-scope-page-2", offset: 24)
    try await respond(library, index: nextHome, result: .success(.init(items: [artwork(source, "94")], next: nextC)))
    try await waitFor("scope c home") { !session.state.isLoading }
    changeScopeDuringPreparation("scope-d")
    session.loadMore()
    let rebuilt = try await request(library, count: 6)
    checks[prefix + "scope-change-during-load-more-preparation-replaces-old-continuation-with-home"] = library.client.requests[rebuilt].page == .init()
        && library.client.requests[rebuilt].scope == "scope-d" && session.state.isLoading && session.state.items.isEmpty && session.state.next == nil
    let nextD = nextC
    try await respond(library, index: rebuilt, result: .success(.init(items: [artwork(source, "95")], next: nextD)))
    try await waitFor("scope d rebuilt home") { !session.state.isLoading }
    session.leave(); session.enter(); await Task.yield()
    checks[prefix + "rebuilt-scope-home-publishes-alone-and-retains-fresh-cache"] = session.state.items.map(\.artworkID) == ["95"]
        && session.state.next == nextD && library.client.requests.count == 6 && !session.state.isLoading
    session.loadMore()
    let continuedD = try await request(library, count: 7)
    checks[prefix + "new-scope-continues-with-same-old-page-2-cursor"] =
        library.client.requests[continuedD].page == nextD
        && library.client.requests[continuedD].scope == "scope-d"
    try await respond(library, index: continuedD,
        result: .success(.init(items: [artwork(source, "96")], next: nil)))
    try await waitFor("scope d continued") { !session.state.isLoading }
    session.openAuthor(.init(source: source, id: "77", name: "作者"))
    let author = try await request(library, count: 8)
    try await respond(library, index: author, result: .success(.init(items: [artwork(source, "96")], next: nil)))
    try await waitFor("scope d author") { !session.state.isLoading }
    changeScope("scope-e"); let restored = session.restoreReturnContext()
    checks[prefix + "author-back-cannot-restore-previous-account-cache-without-ui-reset"] = !restored && !session.hasReturnContext
        && session.state.items.isEmpty && !session.state.isLoading && library.client.requests.count == 8
    session.leave()
}

@MainActor private func authorBackgroundContinuation(_ checks: inout [String: Bool]) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: .pixiv, library: library)
    session.openAuthor(.init(source: .pixiv, id: "77", name: "作者"))
    let first = try await request(library, count: 1)
    let next = OnlineImagePageRequest(page: 2, offset: 24)
    let snapshot = PixivAuthorPageSnapshot(generation: UUID(), author: "77", workType: "illust", ids: ["101", "102"])
    try await respond(library, index: first, result: .success(.init(items: [artwork(.pixiv, "101")], next: next, pixivAuthorSnapshot: snapshot)))
    try await waitFor("author initial snapshot") { !session.state.isLoading }
    session.fixtureExpireCache(); session.enter()
    let background = try await request(library, count: 2)
    checks["author-background-check-does-not-replace-id-snapshot-under-saved-offset"] =
        !library.client.requests[background].refreshAuthorSnapshot && library.client.requests[background].authorSnapshot == nil
    try await respond(library, index: background, result: .success(.init(items: [artwork(.pixiv, "101")], next: next)))
    try await waitFor("author background snapshot") { !session.state.isLoading }
    session.loadMore()
    let more = try await request(library, count: 3)
    checks["author-background-check-keeps-exact-continuation-and-snapshot"] = library.client.requests[more].page == next
        && !library.client.requests[more].refreshAuthorSnapshot && library.client.requests[more].authorSnapshot?.ids == snapshot.ids
    try await respond(library, index: more, result: .success(.init(items: [artwork(.pixiv, "102")], next: nil)))
    try await waitFor("author continuation") { !session.state.isLoading }
    session.refresh()
    let refresh = try await request(library, count: 4)
    checks["author-explicit-refresh-starts-new-id-snapshot-at-first-page"] =
        library.client.requests[refresh].refreshAuthorSnapshot && library.client.requests[refresh].page == .init() && library.client.requests[refresh].authorSnapshot == nil
    try await respond(library, index: refresh, result: .success(.init(items: [artwork(.pixiv, "103")], next: nil)))
    try await waitFor("author explicit refresh") { !session.state.isLoading }
    session.leave()
}

@MainActor private func cursorDeduplication(_ checks: inout [String: Bool]) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: .wallhaven, library: library)
    session.enter()
    let first = try await request(library, count: 1)
    let second = OnlineImagePageRequest(page: 2, seed: "cursor-seed")
    try await respond(library, index: first, result: .success(.init(items: [artwork(.wallhaven, "61")], next: second)))
    try await waitFor("cursor initial") { !session.state.isLoading }
    session.loadMore(); let duplicatePage = try await request(library, count: 2)
    let third = OnlineImagePageRequest(page: 3, seed: "cursor-seed")
    try await respond(library, index: duplicatePage, result: .success(.init(items: [
        artwork(.wallhaven, "61", "earlier"), artwork(.wallhaven, "61", "latest")
    ], next: third)))
    try await waitFor("cursor duplicate page") { !session.state.isLoading }
    checks["duplicate-page-with-new-cursor-keeps-continuation"] =
        session.state.items.map(\.artworkID) == ["61"] && session.state.next == third
    checks["duplicate-only-page-keeps-the-last-update"] = session.state.items.first?.title == "latest"
    session.loadMore(); let repeatedPage = try await request(library, count: 3)
    try await respond(library, index: repeatedPage, result: .success(.init(items: [artwork(.wallhaven, "61")], next: third)))
    try await waitFor("cursor repeated page") { !session.state.isLoading }
    checks["repeated-next-cursor-is-rejected"] = session.state.next == nil
        && session.state.items.map(\.artworkID) == ["61"]
    session.loadMore()
    await Task.yield()
    checks["rejected-next-cursor-does-not-issue-another-request"] = library.client.requests.count == 3
    session.leave()
}

@MainActor private func authorEmptyContinuation(_ checks: inout [String: Bool], source: OnlineImageSource) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: source, library: library)
    session.openAuthor(.init(source: source, id: "77", name: "作者"))
    let initial = try await request(library, count: 1)
    let second = OnlineImagePageRequest(page: 2), third = OnlineImagePageRequest(page: 3)
    try await respond(library, index: initial, result: .success(.init(items: [artwork(source, "103")], next: second)))
    try await waitFor("author initial") { !session.state.isLoading }
    session.loadMore(); let empty = try await request(library, count: 2)
    let beforeEmptyItems = session.state.items
    var emptyItems: [[OnlineImageArtwork]] = []
    let emptyObservation = session.$state.map(\.items).removeDuplicates().dropFirst().sink { emptyItems.append($0) }
    try await respond(library, index: empty, result: .success(.init(items: [], next: third)))
    try await waitFor("author empty continuation") { !session.state.isLoading }
    checks[source.rawValue + "-author-empty-page-reports-status-without-dropping-items-or-next"] =
        session.state.notice == String(localized: "No more content yet") && session.state.next == third
        && session.state.items.map(\.artworkID) == ["103"]
    checks[source.rawValue + "-author-empty-page-produces-no-items-change"] = emptyItems.isEmpty
    checks[source.rawValue + "-author-empty-page-retains-complete-original-items"] = session.state.items == beforeEmptyItems
    emptyObservation.cancel()
    session.loadMore(); let continued = try await request(library, count: 3)
    try await respond(library, index: continued, result: .success(.init(items: [artwork(source, "104")], next: nil)))
    try await waitFor("author resumes after empty page") { !session.state.isLoading }
    checks[source.rawValue + "-author-later-page-clears-empty-notice-and-retains-order"] =
        session.state.notice == nil && session.state.next == nil && session.state.items.map(\.artworkID) == ["103", "104"]
    session.leave()
}

@MainActor private func refreshedIdentity(_ checks: inout [String: Bool], source: OnlineImageSource) async throws {
    let library = OnlineImageLibrary(), session = OnlineImageBrowserSession(source: source, library: library)
    let prior = artwork(source, "Cafe\u{0301}", "Original")
    let continued = OnlineImagePageRequest(page: 2)
    session.enter()
    let initial = try await request(library, count: 1)
    try await respond(library, index: initial,
        result: .success(.init(items: [prior, artwork(source, "held")], next: continued)))
    try await waitFor("Unicode home page") { !session.state.isLoading }
    session.fixtureExpireCache(); session.enter()
    let first = artwork(source, prior.artworkID, "Earlier")
    let last = artwork(source, "Café", "Fresh bytes")
    let foreign = artwork(source == .pixiv ? .wallhaven : .pixiv, last.artworkID, "Other source")
    let refresh = try await request(library, count: 2)
    try await respond(library, index: refresh, result: .success(.init(items: [first, last, foreign], next: nil)))
    try await waitFor("Unicode refreshed home page") { !session.state.isLoading }
    checks[source.rawValue + ":background-match-keeps-incoming-bytes-and-source-boundary"] =
        session.state.items.map(\.title) == [last.title, "held"]
        && session.state.items[0].artworkID.utf8.elementsEqual(last.artworkID.utf8)
        && session.state.items[0].source == source && session.state.next == continued
    let preserved = session.state.items
    session.fixtureExpireCache(); session.enter()
    let empty = try await request(library, count: 3)
    try await respond(library, index: empty, result: .success(.init(items: [], next: nil)))
    try await waitFor("empty refreshed home page") { !session.state.isLoading }
    checks[source.rawValue + ":empty-background-refresh-keeps-origin-items-and-continuation"] =
        session.state.items == preserved && session.state.next == continued && session.state.total == nil
        && session.state.notice == String(localized: "New content available")
    session.leave()
}

@MainActor private final class BrowseRenderProbe {
    let session: OnlineImageBrowserSession
    private var subscriptions = Set<AnyCancellable>()
    private var browseRenderPending = false
    var autoLoadRequestInFlight = false
    var scrollNumber = 0
    var scrollReceipt: Int?
    var scrollSawAcceptedRows = false
    var notifications = 0
    var reenter: (() -> Void)?
    var onStateChange: (() -> Void)?
    struct Render {
        let items: [String]
        let author: String?
        let loading: Bool
        let error: String?
        let scroll: Int?
        let autoLoadRequestInFlight: Bool
    }
    var renders: [Render] = []

    init(_ session: OnlineImageBrowserSession) {
        self.session = session
        onStateChange = { [weak self] in self?.notifications += 1 }
        session.onResetScroll = { [weak self] in
            guard let self else { return }
            scrollNumber += 1
            scrollReceipt = scrollNumber
            scrollSawAcceptedRows = self.session.state.isLoading && !self.session.state.items.isEmpty
        }
        session.onRestoreReturnScroll = { [weak self] in self?.scrollReceipt = -1 }
        observeBrowseState()
    }
    // PRODUCTION_BROWSE_OBSERVER
    // PRODUCTION_BROWSE_SCHEDULER
    private func render() {
        let state = session.state
        renders.append(.init(items: state.items.map(\.artworkID), author: state.query.authorIdentifier,
                             loading: state.isLoading, error: state.error, scroll: scrollReceipt,
                             autoLoadRequestInFlight: autoLoadRequestInFlight))
        scrollReceipt = nil
        if let action = reenter { reenter = nil; action() }
    }
    func clear() { renders.removeAll(); notifications = 0 }
}

@MainActor private func drainBrowseRenders() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

@MainActor private func browseRenderDelivery(_ checks: inout [String: Bool], source: OnlineImageSource) async throws {
    let library = OnlineImageLibrary()
    let session = OnlineImageBrowserSession(source: source, library: library)
    let probe = BrowseRenderProbe(session)
    let prefix = source.rawValue + ":render:"
    let next = OnlineImagePageRequest(page: 2, seed: "fresh")
    let initialIDs = (0..<120).map(String.init)
    session.enter()
    let initial = try await request(library, count: 1)
    await drainBrowseRenders(); probe.clear()
    try await respond(library, index: initial,
        result: .success(.init(items: initialIDs.map { artwork(source, $0) }, next: next, total: 157)))
    await drainBrowseRenders()
    checks[prefix + "first-page-accepted-reset-then-one-terminal-grid-and-toolbar-delivery"] =
        probe.scrollSawAcceptedRows && probe.renders.count == 1 && probe.notifications == 1
        && probe.renders[0].items == initialIDs && probe.renders[0].scroll == probe.scrollNumber
        && !probe.renders[0].loading && probe.renders[0].error == nil

    probe.clear()
    probe.autoLoadRequestInFlight = true
    session.loadMore()
    let continuation = try await request(library, count: 2)
    await drainBrowseRenders()
    checks[prefix + "inflight-pagination-remains-visible-and-keeps-gesture-owner"] =
        probe.renders.count == 1 && probe.notifications == 1 && probe.renders[0].loading
        && probe.renders[0].autoLoadRequestInFlight && probe.renders[0].scroll == nil
    probe.clear()
    try await respond(library, index: continuation, result: .failure(BrowseFixtureFailure(message: "page-turn-failed")))
    await drainBrowseRenders()
    checks[prefix + "separate-turn-failure-still-renders-once-and-releases-gesture-owner"] =
        probe.renders.count == 1 && probe.notifications == 1 && !probe.renders[0].loading
        && !probe.renders[0].autoLoadRequestInFlight && probe.renders[0].error == "page-turn-failed"
        && probe.renders[0].items == initialIDs && probe.renders[0].scroll == nil

    probe.clear()
    session.openAuthor(.init(source: source, id: "42", name: "author"))
    let author = try await request(library, count: 3)
    await drainBrowseRenders()
    checks[prefix + "author-move-delivers-current-loading-and-reset-not-superseded-empty"] =
        probe.renders.count == 1 && probe.notifications == 1 && probe.renders[0].loading
        && probe.renders[0].author == "42" && probe.renders[0].items.isEmpty
        && probe.renders[0].scroll == probe.scrollNumber
    probe.clear()
    let restored = session.restoreReturnContext()
    await drainBrowseRenders()
    checks[prefix + "back-delivers-origin-scroll-and-rows-once"] =
        restored && probe.renders.count == 1 && probe.notifications == 1
        && probe.renders[0].author == nil && probe.renders[0].items == initialIDs
        && probe.renders[0].scroll == -1 && !probe.renders[0].loading
    probe.clear()
    try await respond(library, index: author,
        result: .success(.init(items: [artwork(source, "obsolete-author")], next: nil)))
    await drainBrowseRenders()
    checks[prefix + "late-author-result-still-does-not-update-grid"] =
        probe.renders.isEmpty && probe.notifications == 0 && session.state.items.map(\.artworkID) == initialIDs

    session.refresh()
    let refresh = try await request(library, count: 4)
    await drainBrowseRenders()
    probe.clear()
    probe.reenter = { session.loadMore() }
    try await respond(library, index: refresh,
        result: .success(.init(items: [artwork(source, "manual-refreshed")], next: next)))
    let reentrant = try await request(library, count: 5)
    await drainBrowseRenders()
    checks[prefix + "reentrant-render-demand-reschedules-distinct-loading-state"] =
        probe.renders.count >= 2 && probe.notifications == probe.renders.count
        && probe.renders.first?.loading == false && probe.renders.first?.scroll != nil
        && probe.renders.last?.loading == true && probe.renders.last?.items == ["manual-refreshed"]
    probe.clear()

    if source == .wallhaven { library.wallhavenScope = "new-key" }
    else { library.pixivScope = "new-account" }
    session.resetScope()
    let role = session.hasReturnContext
    session.enter()
    let activeScope = try await request(library, count: 6)
    await drainBrowseRenders()
    checks[prefix + "scope-replacement-delivers-only-current-loading-rows-and-owns-own-reset"] =
        !role && probe.renders.count == 1 && probe.notifications == 1
        && probe.renders[0].items.isEmpty && probe.renders[0].loading && probe.renders[0].scroll == probe.scrollNumber
    probe.clear()
    try await respond(library, index: reentrant,
        result: .success(.init(items: [artwork(source, "obsolete-account")], next: nil)))
    await drainBrowseRenders()
    checks[prefix + "canceled-scope-cannot-render-old-rows"] = probe.renders.isEmpty && probe.notifications == 0
    try await respond(library, index: activeScope,
        result: .success(.init(items: [artwork(source, "current-account")], next: nil)))
    await drainBrowseRenders()
    checks[prefix + "new-scope-ends-loading-with-fresh-rows-and-terminal-receipt"] =
        !probe.renders.isEmpty && probe.renders.allSatisfy { $0.items == ["current-account"] && !$0.loading }
        && probe.renders[0].scroll == probe.scrollNumber
    session.leave()
}

/// The real browser value projection receives locally published partitions
/// before the next queued render; no AppKit geometry or network is needed.
@MainActor private final class BrowseProjectionProbe {
    struct Library {
        var snapshot = OnlineImageLocalSnapshot()
    }
    struct Session {
        let source: OnlineImageSource
        var state: OnlineImageBrowserSession.State
    }
    var library = Library()
    var session: Session
    var projectedArtworks: [OnlineImageArtwork] = []
    var projectedItems: [WallpaperContentItem] = []
    var artworkPositions: [WallpaperReference: Int] = [:]
    var contentPositions: [WallpaperReference: Int] = [:]
    // PRODUCTION_LOCAL_FACTS
    var probes = 0
    init(_ source: OnlineImageSource) {
        session = .init(source: source, state: OnlineImageBrowserSession(source: source, library: OnlineImageLibrary()).state)
    }
    func localBrowserContent(for artwork: OnlineImageArtwork) -> WallpaperContentItem? {
        probes += 1
        let id = artwork.firstAssetID
        guard let record = library.snapshot.recordSets[id.source]?[id] else { return nil }
        return OnlineImageContentProjection.local(record, path: record.relativePath, available: !library.snapshot.unavailable.contains(id))
    }
    // PRODUCTION_PROJECTED_ARTWORKS
    // PRODUCTION_BROWSER_VALUES
}

@MainActor private func browseProjectionInvalidation(_ checks: inout [String: Bool], source: OnlineImageSource) {
    let peer: OnlineImageSource = source == .wallhaven ? .pixiv : .wallhaven
    let fixture = BrowseProjectionProbe(source)
    let same = artwork(source, "Café", "real"), other = artwork(peer, "Café", "other source")
    func record(_ item: OnlineImageArtwork, _ name: String) -> OnlineImageLocalRecord {
        .init(assetID: item.firstAssetID, title: name, sourceURL: item.sourceURL, author: nil, authorID: nil, tags: [],
            relativePath: "/fixtures/" + name + ".png", pixelWidth: 1, pixelHeight: 2, fileSizeBytes: 8,
            firstDownloadedAt: .distantPast, revision: UUID())
    }
    let key = source.rawValue + ":"
    let rows = [same] + (1...128).map { artwork(source, "id-\($0)") }
    let size = rows.count
    fixture.session.state.items = rows
    let initial = fixture.values()
    fixture.library.snapshot.replaceRecords([record(other, "other")], in: peer)
    fixture.library.snapshot.unavailable = [other.firstAssetID]
    fixture.library.snapshot.revision += 1
    checks[key + "other-source-scan-does-not-rebuild-long-grid"] = fixture.values() == initial && fixture.probes == size
    fixture.library.snapshot.replaceRecords([record(same, "current")], in: source)
    fixture.library.snapshot.revision += 1
    checks[key + "new-local-file-reprojects-only-current-browser-input"] =
        fixture.values()[0].publishedAvailability == .available && fixture.probes == size*2
    fixture.library.snapshot.unavailable.insert(same.firstAssetID)
    fixture.library.snapshot.revision += 1
    checks[key + "same-source-unavailable-revokes-play-and-quicklook"] =
        fixture.values()[0].publishedAvailability == .unavailable
        && fixture.projectedItems[0].capabilities.intersection([.play, .quickLook]).isEmpty && fixture.probes == size*3
    fixture.session.state.items.append(other)
    checks[key + "mixed-controlled-response-still-receives-both-sources"] = fixture.values().count == size+1 && fixture.probes == size*4+1
    fixture.library.snapshot.unavailable.remove(other.firstAssetID)
    fixture.library.snapshot.revision += 1
    checks[key + "mixed-view-local-file-recovery-updates-only-peer-fact"] =
        fixture.values().first?.publishedAvailability == .unavailable
        && fixture.projectedItems.last?.publishedAvailability == .available && fixture.probes == size*5+2
}

@main private struct OnlineImageBrowseHarness {
    @MainActor static func main() async throws {
        var checks: [String: Bool] = [:]
        browseProjectionInvalidation(&checks, source: .wallhaven)
        browseProjectionInvalidation(&checks, source: .pixiv)
        try await cacheAndPagination(&checks, source: .wallhaven)
        try await cacheAndPagination(&checks, source: .pixiv)
        try await queryAndCancellation(&checks)
        try await refreshFailure(&checks)
        try await refreshFailureRetainsCursors(&checks)
        try await revalidationFailure(&checks, source: .wallhaven)
        try await revalidationFailure(&checks, source: .pixiv)
        try await emptyFilteredPages(&checks)
        try await cursorDeduplication(&checks)
        try await authorReturn(&checks, source: .wallhaven)
        try await authorReturn(&checks, source: .pixiv)
        try await authorReturnToUnloadedOrigin(&checks, source: .wallhaven)
        try await authorReturnToUnloadedOrigin(&checks, source: .pixiv)
        try await authorBackgroundContinuation(&checks)
        try await authorEmptyContinuation(&checks, source: .wallhaven)
        try await authorEmptyContinuation(&checks, source: .pixiv)
        try await refreshedIdentity(&checks, source: .wallhaven)
        try await refreshedIdentity(&checks, source: .pixiv)
        try await scopeChanges(&checks)
        try await preparedCookieScope(&checks)
        try await sourceScopeConsumption(&checks, source: .wallhaven)
        try await sourceScopeConsumption(&checks, source: .pixiv)
        try await browseRenderDelivery(&checks, source: .wallhaven)
        try await browseRenderDelivery(&checks, source: .pixiv)
        let data = try JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
