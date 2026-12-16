import Combine
import Foundation

/// Query, continuation and one author return context. Geometry/selection stay with the Shell grid.
@MainActor final class OnlineImageBrowserSession: ObservableObject {
    enum Query: Hashable {
        case wallhaven(WallhavenQuery), pixiv(PixivQuery)
        var search: String {
            switch self { case .wallhaven(let q): q.search; case .pixiv(let q): q.search }
        }
        var authorIdentifier: String? {
            switch self { case .wallhaven(let q): q.authorUsername; case .pixiv(let q): q.authorID }
        }
    }
    fileprivate enum FirstPage { case initial, refresh, revalidate }
    fileprivate struct Failure { var message: String; var firstPage: FirstPage? }

    struct State {
        var query: Query
        var items: [OnlineImageArtwork] = []
        var firstPageIDs: [String] = []
        var next: OnlineImagePageRequest?
        var seenCursors: Set<OnlineImagePageRequest> = []
        var total: Int?
        var notice: String?
        fileprivate var failure: Failure?
        var error: String? { failure?.message }
        var hasFirstPageFailure: Bool { failure?.firstPage != nil }
        var isLoading = false
        var hasLoaded = false
        var checkedAt: Date?
        var refreshToken = UUID()
        var author: OnlineImageAuthor? = nil
    }
    let source: OnlineImageSource
    @Published private(set) var state: State
    @Published private(set) var hasReturnContext = false
    private let library: OnlineImageLibrary
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var returnContext: State?
    private var scope: String
    var onBrowseContextChange: (() -> Void)?
    var onResetScroll: (() -> Void)?
    var onCaptureReturnScroll: (() -> Void)?
    var onRestoreReturnScroll: (() -> Void)?

    init(source: OnlineImageSource, library: OnlineImageLibrary) {
        self.source = source; self.library = library; scope = library.requestScope(source)
        state = .init(query: source == .wallhaven ? .wallhaven(.init()) : .pixiv(.init()))
    }

    func enter() {
        if scope != library.requestScope(source) { resetScope() }
        if !state.hasLoaded, !state.isLoading { fetch(request: .init(), firstPage: .initial) }
        else if let checked = state.checkedAt, Date().timeIntervalSince(checked) >= 300 { fetch(request: .init(), firstPage: .revalidate) }
    }

    func leave() { task?.cancel(); task = nil; generation = UUID(); state.isLoading = false }

    func resetScope() {
        leave(); scope = library.requestScope(source)
        returnContext = nil; hasReturnContext = false
        state = .init(query: state.query, author: state.author)
        onBrowseContextChange?()
        onResetScroll?()
    }

    func setQuery(_ query: Query) {
        guard query != state.query else { return }
        let keepsAuthorOrigin = state.query.authorIdentifier != nil
            && state.query.authorIdentifier == query.authorIdentifier
        let author = keepsAuthorOrigin ? state.author : nil
        leave()
        if !keepsAuthorOrigin { returnContext = nil; hasReturnContext = false }
        state = .init(query: query, author: author)
        onBrowseContextChange?()
        onResetScroll?(); enter()
    }

    func setSearch(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch state.query {
        case .wallhaven(var q): q.search = text; q.authorUsername = nil; setQuery(.wallhaven(q))
        case .pixiv(var q): q.search = text; q.authorID = nil; setQuery(.pixiv(q))
        }
    }

    func openAuthor(_ author: OnlineImageAuthor) {
        guard author.source == source else { return }
        if state.query.authorIdentifier == author.id {
            if author.name?.isEmpty == false || state.author == nil { state.author = author }
            enter()
            return
        }
        leave()
        if returnContext == nil { onCaptureReturnScroll?(); returnContext = state }
        let query: Query
        switch state.query {
        case .wallhaven(var value): value.authorUsername = author.id; value.search = ""; query = .wallhaven(value)
        case .pixiv(var value): value.authorID = author.id; value.search = ""; query = .pixiv(value)
        }
        state = .init(query: query, author: author); hasReturnContext = true
        onBrowseContextChange?()
        onResetScroll?(); enter()
    }

    func goBack() {
        guard scope == library.requestScope(source) else { resetScope(); return }
        guard let previous = returnContext else { return }
        leave(); returnContext = nil; state = previous; hasReturnContext = false
        onBrowseContextChange?()
        onRestoreReturnScroll?()
        enter()
    }

    func refresh() {
        state.refreshToken = UUID()
        fetch(request: .init(), firstPage: .refresh)
    }
    func retryFirstPage() {
        guard !state.isLoading, let firstPage = state.failure?.firstPage else { return }
        if firstPage == .refresh { refresh() }
        else { fetch(request: .init(), firstPage: firstPage) }
    }
    func loadMore() {
        guard let next = state.next, !state.isLoading else { return }
        guard !state.seenCursors.contains(next) else { state.next = nil; return }
        fetch(request: next)
    }

    private func fetch(request: OnlineImagePageRequest, firstPage: FirstPage? = nil) {
        let background = firstPage == .revalidate
        let reset = firstPage != nil && !background
        guard !state.isLoading || reset else { return }
        if reset, state.isLoading { leave() }
        let id = UUID(); generation = id
        let query = state.query, source = self.source
        var loading = state
        loading.isLoading = true; loading.failure = nil
        state = loading
        task = Task { [weak self, library] in
            var preparedScope: String?
            var requestFirstPage = firstPage
            do {
                let fetchPage: (OnlineImagePageRequest, Bool) async throws -> OnlineImagePage
                switch query {
                case .wallhaven(let value):
                    let client = await library.prepareWallhaven()
                    fetchPage = { request, _ in try await client.page(query: value, request: request) }
                case .pixiv(let value):
                    let client = await library.preparePixiv()
                    fetchPage = { request, refreshesSnapshot in
                        try await client.page(query: value, request: request,
                                              refreshAuthorSnapshot: refreshesSnapshot)
                    }
                }
                guard let self, !Task.isCancelled, generation == id, state.query == query else { return }
                let currentScope = library.requestScope(source)
                preparedScope = currentScope
                let replacesScope = scope != currentScope
                if replacesScope {
                    requestFirstPage = .initial
                    returnContext = nil; hasReturnContext = false
                    state = .init(query: query, author: state.author); state.isLoading = true
                    scope = currentScope
                    onBrowseContextChange?()
                    onResetScroll?()
                }
                let sentRequest = replacesScope ? OnlineImagePageRequest() : request
                let page = try await fetchPage(sentRequest, requestFirstPage == .refresh)
                guard !Task.isCancelled, generation == id, state.query == query else { return }
                guard library.requestScope(source) == currentScope else { resetScope(); return }
                var completed = state
                if reset || replacesScope {
                    completed.seenCursors = [sentRequest]
                } else {
                    completed.seenCursors.insert(sentRequest)
                }
                let next = page.next.flatMap { candidate in
                    candidate == sentRequest || completed.seenCursors.contains(candidate) ? nil : candidate
                }
                if background && !replacesScope {
                    if !page.items.isEmpty {
                        let byID = Dictionary(page.items.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
                        completed.items = completed.items.map { byID[$0.id] ?? $0 }
                    }
                    if completed.firstPageIDs != page.items.map(\.id) { completed.notice = String(localized: "New content available") }
                } else if reset || replacesScope {
                    completed.items = Self.unique(page.items)
                    completed.firstPageIDs = page.items.map(\.id)
                    completed.next = next; completed.notice = page.notice
                    // Scroll callbacks still receive the accepted rows before loading ends.
                    state = completed
                    onResetScroll?()
                    completed = state
                } else {
                    let previousCount = completed.items.count
                    if !page.items.isEmpty { completed.items = Self.merging(page.items, into: completed.items) }
                    completed.next = next; completed.notice = page.notice
                    if completed.items.count == previousCount, completed.query.authorIdentifier != nil {
                        completed.notice = page.notice ?? String(localized: "No more content yet")
                    }
                }
                scope = currentScope
                completed.total = page.total; completed.checkedAt = Date(); completed.hasLoaded = true
                completed.isLoading = false
                state = completed; task = nil
            } catch {
                guard let self, !Task.isCancelled, generation == id else { return }
                if let preparedScope, preparedScope != library.requestScope(source) { resetScope(); return }
                var failed = state
                failed.failure = .init(message: error.localizedDescription, firstPage: requestFirstPage)
                failed.isLoading = false
                state = failed; task = nil
            }
        }
    }

    private static func merging(_ page: [OnlineImageArtwork], into items: [OnlineImageArtwork]) -> [OnlineImageArtwork] {
        // Page zero identifies the artwork by source and artworkID. Index only the incoming page.
        var pending = Dictionary<OnlineImageAssetID, Int>(minimumCapacity: page.count)
        for index in page.indices { pending[page[index].firstAssetID] = index }

        // Consume each key once, keeping its first position but the last incoming value.
        var merged = items
        merged.reserveCapacity(items.count + page.count)
        for index in merged.indices {
            if let update = pending.removeValue(forKey: merged[index].firstAssetID) {
                merged[index] = page[update]
                if pending.isEmpty { return merged }
            }
        }
        for item in page {
            if let update = pending.removeValue(forKey: item.firstAssetID) { merged.append(page[update]) }
        }
        return merged
    }

    private static func unique(_ items: [OnlineImageArtwork]) -> [OnlineImageArtwork] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }
}
