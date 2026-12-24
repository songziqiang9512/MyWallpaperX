import Foundation
import WebKit

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responder: ((URLRequest) -> (Int, String, String))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var holdNext = false
    nonisolated(unsafe) static var held: FixtureProtocol?
    nonisolated(unsafe) static var onHold: ((FixtureProtocol) -> Void)?
    nonisolated(unsafe) static var stoppedURLs: [URL] = []
    nonisolated(unsafe) static var responseHeaders: [String: String] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        if Self.holdNext {
            Self.holdNext = false; Self.held = self
            let onHold = Self.onHold; Self.onHold = nil; onHold?(self)
            return
        }
        complete()
    }
    func complete() {
        let output = Self.responder?(request) ?? (500, "application/json", "{}")
        let response = HTTPURLResponse(url: request.url!, statusCode: output.0,
            httpVersion: "HTTP/1.1", headerFields: Self.responseHeaders.merging(["Content-Type": output.1], uniquingKeysWith: { _, new in new }))!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(output.2.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { if let url = request.url { Self.stoppedURLs.append(url) } }
}

@MainActor private final class AccountProjectionProbe {
    struct Library { let pixivSession: PixivSession? }
    let library: Library
    init(_ session: PixivSession) { library = .init(pixivSession: session) }
    // ACTUAL_PIXIV_ACCOUNT_STATUS
}

extension PixivClient {
    /// Fixture-only actor hop: it lets queued actor work observe the held
    /// transport without touching the author snapshot.
    func fixtureActorYield() {}
}

@main
private struct Checks {
    static func expect(_ value: @autoclosure () -> Bool, _ message: String) {
        if !value() { fatalError(message) }
    }
    static func item(_ id: String = "100", type: String = "0", extra: String = "") -> String {
        "{\"id\":\"\(id)\",\"title\":\"Fixture\",\"illustType\":\(type),\"url\":\"https://i.pximg.net/thumb.jpg\",\"userId\":\"200\",\"userName\":\"Author\"\(extra)}"
    }
    static func session() -> WallpaperNetworkSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        return WallpaperNetworkSession(URLSession(configuration: configuration))
    }

    static func checkQueuedCancellation(client: PixivClient) async throws {
        FixtureProtocol.responder = { request in
            (200, "application/json", "{\"error\":false,\"body\":\(item(request.url!.lastPathComponent))}")
        }
        let before = FixtureProtocol.requests.count
        var active: Task<OnlineImageArtwork, Error>?
        let held: FixtureProtocol = await withCheckedContinuation { continuation in
            FixtureProtocol.holdNext = true
            FixtureProtocol.onHold = { continuation.resume(returning: $0) }
            active = Task { try await client.detail(id: "801") }
        }
        expect(held.request.url?.lastPathComponent == "801", "slow A really holds the transport")

        var queued: Task<OnlineImageArtwork, Error>?
        await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
            queued = Task {
                entered.resume()
                return try await client.detail(id: "802")
            }
        }
        // Let the actor accept B's call while A remains held. This synchronous
        // actor operation does not release A or create another HTTP request.
        await client.fixtureActorYield()
        let cancellationDeadline = Task {
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            fatalError("queued B cancellation waited for slow A")
        }
        defer { cancellationDeadline.cancel() }
        queued!.cancel()
        do { _ = try await queued!.value; fatalError("queued canceled B succeeded") }
        catch is CancellationError {}
        catch let error as URLError { expect(error.code == .cancelled, "queued B returns cancellation") }
        cancellationDeadline.cancel()
        expect(FixtureProtocol.requests.count == before + 1, "canceled queued B never reaches HTTP")
        expect(FixtureProtocol.held === held && !FixtureProtocol.stoppedURLs.contains(held.request.url!),
            "B returns before A finishes without canceling A")

        var following: Task<OnlineImageArtwork, Error>?
        await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
            following = Task {
                entered.resume()
                return try await client.detail(id: "803")
            }
        }
        await client.fixtureActorYield()
        expect(FixtureProtocol.requests.count == before + 1, "C also waits for the single active transport")
        held.complete()
        FixtureProtocol.held = nil
        let first = try await active!.value
        let last = try await following!.value
        expect(first.artworkID == "801", "slow A succeeds after B cancellation")
        expect(last.artworkID == "803", "C succeeds after the canceled waiter")
        expect(FixtureProtocol.requests.dropFirst(before).map { $0.url!.lastPathComponent } == ["801", "803"],
            "queue sends only A then C")
    }

    static func checkNetworkCookieBridge() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        let isolated = PixivSession(websiteDataStore: .nonPersistent(), networkConfiguration: configuration)
        FixtureProtocol.responder = { _ in (200, "application/json", "{}") }
        FixtureProtocol.responseHeaders = ["Set-Cookie": "fixture_network=network-only; Domain=.pixiv.net; Path=/; Secure; HttpOnly"]
        defer { FixtureProtocol.responseHeaders = [:] }
        let handle = isolated.urlSession
        _ = try await handle.data(for: URLRequest(url: URL(string: "https://www.pixiv.net/fixture-network-cookie")!))
        if handle.configuration.httpCookieStorage?.cookies?.contains(where: { $0.name == "fixture_network" }) == true {
            var reachedWebKit = false
            for _ in 0..<100 {
                let values = await isolated.websiteDataStore.httpCookieStore.allCookies()
                if values.contains(where: { $0.name == "fixture_network" }) { reachedWebKit = true; break }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            expect(reachedWebKit, "real Foundation Set-Cookie completion bridges to the isolated WebKit store")
            print("Pixiv HTTP Set-Cookie to WebKit bridge passed")
        } else {
            print("Fixture limitation: URLProtocol did not install Set-Cookie in Foundation; automatic HTTP-to-WebKit bridge remains unverified")
        }
        let previousStorage = isolated.urlSession.configuration.httpCookieStorage
        await isolated.logout()
        expect(previousStorage !== isolated.urlSession.configuration.httpCookieStorage,
            "injected protocol configuration still creates a private cookie jar per epoch")
    }

    static func waitForControlledCookie(_ value: String?, in isolated: PixivSession) async throws {
        for _ in 0..<100 {
            let cookies = await isolated.websiteDataStore.httpCookieStore.allCookies()
            if cookies.first(where: { $0.name == "fixture_controlled" })?.value == value { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        fatalError("controlled cookie bridge did not reach WebKit")
    }

    static func checkControlledCookieBridge() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        let isolated = PixivSession(websiteDataStore: .nonPersistent(), networkConfiguration: configuration)
        let store = isolated.websiteDataStore.httpCookieStore
        let changes = CookieChangeProbe()
        store.add(changes)
        defer { store.remove(changes) }
        let cookie: (String) -> HTTPCookie = { value in
            HTTPCookie(properties: [.domain: ".pixiv.net", .path: "/", .name: "fixture_controlled", .value: value])!
        }
        FixtureProtocol.responseHeaders = [:]
        FixtureProtocol.responder = { _ in (200, "application/json", "{}") }
        // URLProtocol does not install Set-Cookie on this platform. Seed the
        // isolated jar explicitly, then let a real handle completion alone
        // trigger the bridge. This proves jar -> hook -> WK, not HTTP parsing.
        isolated.urlSession.configuration.httpCookieStorage?.setCookie(cookie("network-1"))
        _ = try await isolated.urlSession.data(for: URLRequest(url: URL(string: "https://www.pixiv.net/fixture-controlled-cookie")!))
        try await waitForControlledCookie("network-1", in: isolated)
        await isolated.synchronizeCookies()
        expect(isolated.state.phase == .unknown && isolated.sessionEpoch == 1,
            "first network cookie establishes one candidate scope without authentication")
        let scope = isolated.scopeID
        let epoch = isolated.sessionEpoch

        // The browser still holds network-1 when the jar rotates. Two callers
        // share one bridge; neither may replay that old browser value into it.
        isolated.urlSession.configuration.httpCookieStorage?.setCookie(cookie("network-2"))
        let first = Task { await isolated.synchronizeCookies() }
        let second = Task { await isolated.synchronizeCookies() }
        await first.value
        await second.value
        try await waitForControlledCookie("network-2", in: isolated)
        expect(isolated.urlSession.configuration.httpCookieStorage?.cookies?.first { $0.name == "fixture_controlled" }?.value == "network-2",
            "old WebKit snapshot does not overwrite a newer same-epoch jar cookie")

        await store.setCookie(cookie("browser-3"))
        await isolated.synchronizeCookies()
        expect(isolated.urlSession.configuration.httpCookieStorage?.cookies?.first { $0.name == "fixture_controlled" }?.value == "browser-3",
            "a browser-only delta still updates Foundation")
        await store.setCookie(cookie("browser-4"))
        isolated.urlSession.configuration.httpCookieStorage?.setCookie(cookie("network-5"))
        await isolated.synchronizeCookies()
        try await waitForControlledCookie("network-5", in: isolated)
        expect(isolated.urlSession.configuration.httpCookieStorage?.cookies?.first { $0.name == "fixture_controlled" }?.value == "network-5",
            "a concurrently newer jar value wins over the browser snapshot")
        expect(isolated.scopeID == scope && isolated.sessionEpoch == epoch,
            "ordinary rotations and the bridge's own observer echoes preserve the candidate scope")

        // Give observer delivery a bounded settling interval, then demonstrate
        // that repeated unchanged requests do not issue more WebKit writes.
        await isolated.synchronizeCookies()
        try await Task.sleep(nanoseconds: 30_000_000)
        let settledChanges = changes.count
        for _ in 0..<3 { await isolated.synchronizeCookies() }
        try await Task.sleep(nanoseconds: 30_000_000)
        expect(changes.count == settledChanges, "the bridge's observer echoes settle without unchanged writes")

        let storage = isolated.urlSession.configuration.httpCookieStorage
        for value in storage?.cookies ?? [] where value.name == "fixture_controlled" { storage?.deleteCookie(value) }
        _ = try await isolated.urlSession.data(for: URLRequest(url: URL(string: "https://www.pixiv.net/fixture-controlled-deletion")!))
        try await waitForControlledCookie(nil, in: isolated)
        await isolated.synchronizeCookies()
        expect(isolated.state.phase == .anonymous && isolated.sessionEpoch == epoch + 1,
            "network jar deletion reaches WebKit and revokes the candidate scope once")
        await isolated.logout()
        print("Controlled Pixiv jar -> actual completion hook -> WebKit checks passed; HTTP Set-Cookie remains a separate fixture limitation")
    }

    static func checkOfficialIdentityMetadata() async throws {
        let official = URL(string: "https://www.pixiv.net/en/")!
        let accountA = #"{"userData":{"id":"501","name":"账号 A"}}"#
        let accountB = #"{"userData":{"id":502,"name":"账号 B"}}"#
        expect(PixivOfficialMetadata.parse(raw: accountA, url: official) == .authenticated(userID: "501", displayName: "账号 A"),
            "current-user metadata decodes only its own typed identity")
        expect(PixivOfficialMetadata.parse(raw: #"{"userData":null}"#, url: official) == .anonymous,
            "explicit null confirms anonymous")
        let unknownPayloads: [String?] = [nil, "{}", "{broken", #"{"users":{"501":{"id":"501"}}}"#,
            #"{"userData":{"id":"0"}}"#, #"{"userData":{"id":"author-name"}}"#]
        for raw in unknownPayloads {
            expect(PixivOfficialMetadata.parse(raw: raw, url: official) == .unknown,
                "missing, malformed and author-only payloads cannot authenticate or confirm anonymous")
        }
        for url in ["https://evilpixiv.net/", "https://www.pixiv.net.evil.example/", "http://www.pixiv.net/", "https://accounts.pixiv.net/login"] {
            expect(PixivOfficialMetadata.parse(raw: accountA, url: URL(string: url)!) == .unknown,
                "only the HTTPS Pixiv main document can provide current-user metadata")
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        let isolated = PixivSession(websiteDataStore: .nonPersistent(), networkConfiguration: configuration)
        let cookie = HTTPCookie(properties: [.domain: ".pixiv.net", .path: "/", .name: "fixture_identity", .value: "candidate"])!
        FixtureProtocol.responseHeaders = [:]
        FixtureProtocol.responder = { _ in
            (200, "text/html", #"<!doctype html><html><head><meta content="{&quot;userData&quot;:{&quot;id&quot;:&quot;501&quot;,&quot;name&quot;:&quot;A &amp; &#x4E2D;&quot;}}" id="meta-global-data"></head></html>"#)
        }
        let beforeAnonymous = FixtureProtocol.requests.count
        await isolated.refresh()
        expect(FixtureProtocol.requests.count == beforeAnonymous, "anonymous preparation never fetches identity")
        await isolated.websiteDataStore.httpCookieStore.setCookie(cookie)
        FixtureProtocol.holdNext = true
        await isolated.refresh()
        // refresh has already returned while the optional identity request is
        // still held. Source browsing can use this prepared transport now.
        for _ in 0..<100 where FixtureProtocol.held == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        expect(FixtureProtocol.held?.request.url?.path == "/", "only one background homepage request is pending")
        let candidateScope = isolated.scopeID
        let candidateEpoch = isolated.sessionEpoch
        let held = FixtureProtocol.held!
        held.complete(); FixtureProtocol.held = nil
        for _ in 0..<100 where isolated.state.phase == .checking { try await Task.sleep(nanoseconds: 1_000_000) }
        expect(isolated.state.identity == PixivSession.Identity(userID: "501", displayName: "A & 中"),
            "background metadata decodes HTML entities without executing the page")
        expect(isolated.scopeID == candidateScope && isolated.sessionEpoch == candidateEpoch,
            "first candidate confirmation does not reload source requests or the grid")
        let beforeRepeatedEntry = FixtureProtocol.requests.count
        await isolated.refresh(); await isolated.refresh()
        expect(FixtureProtocol.requests.count == beforeRepeatedEntry, "identity display is checked once per candidate epoch")

        let beforeDocumentClose = FixtureProtocol.requests.count
        await isolated.refresh(afterExplicitAccountAction: true,
            officialMetadata: PixivOfficialMetadata.parse(raw: accountA, url: official))
        expect(isolated.scopeID != candidateScope && isolated.sessionEpoch > candidateEpoch
            && isolated.state.identity?.displayName == "账号 A",
            "closing the same known account still revokes scope and retains the current document identity")
        expect(FixtureProtocol.requests.count == beforeDocumentClose,
            "known document close does not send an additional homepage request")
        await isolated.refresh()
        expect(FixtureProtocol.requests.count == beforeDocumentClose,
            "ordinary entry after known document close does not repeat optional restoration")

        let refreshScope = isolated.scopeID, refreshEpoch = isolated.sessionEpoch
        let accountProjection = AccountProjectionProbe(isolated)
        for status in [503, 200] {
            FixtureProtocol.responder = { _ in (status, "text/html", "account metadata temporarily unavailable") }
            FixtureProtocol.holdNext = true
            await isolated.refreshAccountInformation(); await isolated.refreshAccountInformation()
            for _ in 0..<100 where FixtureProtocol.held == nil { try await Task.sleep(nanoseconds: 1_000_000) }
            expect(isolated.state.phase == .checking && isolated.state.identity?.displayName == "账号 A",
                "explicit account refresh keeps the trusted identity while one optional request runs")
            let refreshRequests = FixtureProtocol.requests.count
            FixtureProtocol.held!.complete(); FixtureProtocol.held = nil
            for _ in 0..<100 where isolated.state.phase == .checking { try await Task.sleep(nanoseconds: 1_000_000) }
            expect(isolated.state.phase == .unknown && isolated.state.identity?.displayName == "账号 A"
                && isolated.scopeID == refreshScope && isolated.sessionEpoch == refreshEpoch && FixtureProtocol.requests.count == refreshRequests,
                "account metadata failure neither logs out a trusted identity nor changes browsing scope")
            expect(accountProjection.pixivAccountStatus == "Signed in: 账号 A（501） · Profile unavailable",
                "the real account projection keeps the trusted name and reports optional metadata failure")
        }

        // A navigation with no current metadata passes unknown, never the prior
        // document's account. One optional restore may finish as a challenge.
        let beforeUnknownNavigation = isolated.sessionEpoch
        FixtureProtocol.responder = { _ in (200, "text/html", "<html>document without current-user metadata</html>") }
        FixtureProtocol.holdNext = true
        await isolated.refresh(afterExplicitAccountAction: true, officialMetadata: .unknown)
        for _ in 0..<100 where FixtureProtocol.held == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        expect(isolated.sessionEpoch > beforeUnknownNavigation && isolated.state.identity == nil,
            "unknown new navigation cannot inherit the previous document's account A")
        expect(FixtureProtocol.held != nil, "unknown document may start one optional homepage restore")
        FixtureProtocol.held!.complete(); FixtureProtocol.held = nil
        for _ in 0..<100 where isolated.state.phase == .checking { try await Task.sleep(nanoseconds: 1_000_000) }
        expect(isolated.state.phase == .unknown && isolated.state.identity == nil,
            "challenge or absent metadata stays unknown after navigation")

        let oldTransport = isolated.urlSession
        let beforeAccountB = isolated.sessionEpoch
        let beforeKnownBRequests = FixtureProtocol.requests.count
        FixtureProtocol.responder = { _ in (403, "text/html", "<html>homepage is unavailable</html>") }
        await isolated.refresh(afterExplicitAccountAction: true,
            officialMetadata: PixivOfficialMetadata.parse(raw: accountB, url: official))
        await isolated.refresh()
        expect(isolated.state.identity?.userID == "502" && isolated.sessionEpoch > beforeAccountB,
            "current document account B survives close in the new scope")
        expect(FixtureProtocol.requests.count == beforeKnownBRequests,
            "known account B does not depend on an unavailable homepage or cause a duplicate request")
        let beforeRetiredRequest = FixtureProtocol.requests.count
        do {
            _ = try await oldTransport.data(for: URLRequest(url: official))
            fatalError("old metadata scope transport created another task")
        } catch is CancellationError {}
        expect(FixtureProtocol.requests.count == beforeRetiredRequest, "retired metadata scope never reaches HTTP")
        await isolated.refresh(afterExplicitAccountAction: true, officialMetadata: .anonymous)
        await isolated.synchronizeCookies()
        expect(isolated.state.phase == .anonymous && isolated.state.identity == nil,
            "explicit anonymous metadata stays anonymous despite non-authentication cookies")

        // A new explicit action starts one more optional restoration. Logout
        // cancels it and revokes both background and loaded-page publication.
        FixtureProtocol.holdNext = true
        await isolated.refresh(afterExplicitAccountAction: true)
        for _ in 0..<100 where FixtureProtocol.held == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        expect(FixtureProtocol.held != nil, "late identity background request really started")
        await isolated.logout()
        FixtureProtocol.held = nil
        expect(isolated.state.phase == .anonymous && isolated.state.identity == nil,
            "pending optional identity restoration cannot undo logout")
    }

    static func checkAuthorRefreshSnapshot() async throws {
        func profile(_ ids: [Int]) -> (Int, String, String) {
            let values = ids.map { "\"\($0)\":null" }.joined(separator: ",")
            return (200, "application/json",
                "{\"error\":false,\"body\":{\"illusts\":{\(values)},\"manga\":null}}")
        }
        func works(_ ids: [String]) -> (Int, String, String) {
            let values = ids.map { "\"\($0)\":\(Checks.item($0, extra: ",\"xRestrict\":0,\"aiType\":1"))" }
                .joined(separator: ",")
            return (200, "application/json", "{\"error\":false,\"body\":{\"works\":{\(values)}}}")
        }
        func requestedIDs(_ request: URLRequest) -> [String] {
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                .filter { $0.name == "ids[]" }.compactMap(\.value)
        }

        let failureClient = PixivClient(session: session(), minimumRequestInterval: 0)
        var query = PixivQuery(authorID: "400"); query.content = .accountAllowed
        let oldIDs = Array(101...125)
        FixtureProtocol.responder = { request in
            if request.url!.path.hasSuffix("/all") { return profile(oldIDs) }
            return works(requestedIDs(request))
        }
        let old = try await failureClient.page(query: query)
        expect(old.items.count == 24 && old.next?.offset == 24, "author refresh fixture old first page")
        let newIDs = Array(101...124)
        FixtureProtocol.responder = { request in
            if request.url!.path.hasSuffix("/all") { return profile(newIDs) }
            return (500, "application/json", "{}")
        }
        do {
            _ = try await failureClient.page(query: query, refreshAuthorSnapshot: true)
            fatalError("failed author refresh should throw")
        } catch {}
        FixtureProtocol.responder = { request in works(requestedIDs(request)) }
        let oldContinuation = try await failureClient.page(query: query, request: old.next!)
        expect(oldContinuation.items.map(\.artworkID) == ["101"] && oldContinuation.next == nil,
            "failed author refresh keeps the old snapshot and offset")

        let successClient = PixivClient(session: session(), minimumRequestInterval: 0)
        var successQuery = PixivQuery(authorID: "401"); successQuery.content = .accountAllowed
        let successOldIDs = Array(101...130)
        FixtureProtocol.responder = { request in
            if request.url!.path.hasSuffix("/all") { return profile(successOldIDs) }
            return works(requestedIDs(request))
        }
        let successOld = try await successClient.page(query: successQuery)
        expect(successOld.items.count == 24 && successOld.next?.offset == 24,
            "author refresh fixture success old first page")
        let successNewIDs = Array(101...129)
        FixtureProtocol.responder = { request in
            if request.url!.path.hasSuffix("/all") { return profile(successNewIDs) }
            return works(requestedIDs(request))
        }
        let refreshed = try await successClient.page(query: successQuery, refreshAuthorSnapshot: true)
        expect(refreshed.items.count == 24 && refreshed.items.first?.artworkID == "129"
            && refreshed.next?.offset == 24, "successful author refresh commits the new first slice")
        let refreshedContinuation = try await successClient.page(query: successQuery, request: refreshed.next!)
        expect(refreshedContinuation.items.map(\.artworkID) == ["105", "104", "103", "102", "101"]
            && refreshedContinuation.next == nil, "author refresh continuation uses the new snapshot")

        // The browsing session may abandon the refresh after the client produced
        // a newer snapshot. Its accepted first page still owns the original IDs.
        guard let oldCursor = successOld.next, let snapshot = successOld.pixivAuthorSnapshot else {
            throw OnlineImageError.invalidResponse
        }
        let count = FixtureProtocol.requests.count
        let stillOld = try await successClient.page(query: successQuery, request: oldCursor, authorSnapshot: snapshot)
        expect(stillOld.items.map(\.artworkID) == ["106", "105", "104", "103", "102", "101"]
            && stillOld.next == nil && FixtureProtocol.requests.count == count + 1,
            "a previously accepted author's offset never follows a later warm snapshot")
        await successClient.replaceSession(session())
        do {
            _ = try await successClient.page(query: successQuery, request: oldCursor, authorSnapshot: snapshot)
            fatalError("an old author page reached a replaced transport")
        } catch is CancellationError {}
        expect(FixtureProtocol.requests.count == count + 1, "retired author snapshot never reaches HTTP")
    }

    static func checkMixedWireRows(client: PixivClient) async throws {
        let entries = [
            "null", "1", "[]", "{}", #"{"illustId":null,"id":"900"}"#,
            #"{"illustId":false,"illust_id":"901"}"#,
            #"{"id":"33","title":"first alias","illustTitle":null,"illust_type":0,"url":"https://i.pximg.net/thumb.jpg","urls":{"regular":null,"thumb":true,"original":"https://not-pximg.net/invalid.jpg"}}"#,
            #"{"illust_id":"34","title":"old title","illust_type":0,"urls":{"regular":"https://i.pximg.net/regular.jpg"},"tags":{"tags":[{"tag":"春"}]}}"#,
            #"{"illustId":33,"illustTitle":"duplicate","illustType":0,"tags":["重"]}"#
        ].joined(separator: ",")
        for search in [false, true] {
            var query = PixivQuery()
            query.search = search ? "fixture mixed wire rows" : ""
            FixtureProtocol.responder = { _ in
                let body = search
                    ? "{\"error\":false,\"body\":{\"illustManga\":{\"data\":[\(entries)],\"total\":9,\"lastPage\":2}}}"
                    : "{\"contents\":[\(entries)],\"next\":2,\"date\":\"20261025\",\"rank_total\":9}"
                return (200, "application/json", body)
            }
            let page = try await client.page(query: query)
            let notice = String(localized: "Info for \(6) items can’t be read right now.")
            expect(page.items.map(\.artworkID) == ["33", "34", "33"] && page.next?.page == 2 && page.total == 9,
                "single-pass listing preserves aliases, slot count, order, duplicates and source continuation")
            expect(page.items.first?.title == "Pixiv #33" && page.items.first?.thumbnailURL?.lastPathComponent == "thumb.jpg"
                && page.items.first?.previewURL?.lastPathComponent == "thumb.jpg" && page.items.first?.originalURL == nil,
                "explicit newer null masks the title alias, malformed URLs use original fallback and trust rules")
            expect(page.items[1].title == "old title" && page.items[1].previewURL?.lastPathComponent == "regular.jpg"
                && page.items[1].tags == ["春"] && page.items[2].tags == ["重"]
                && page.notice == notice && (search || page.next?.date == "20261025"),
                "both tag shapes and rejection count survive ranking and search envelopes")
        }
    }

    static func checkPageArtworkProjection(client: PixivClient) async throws {
        let validDate = "2026-10-25T17:00:00+09:00"
        let canonicalDate = "2026-10-25T08:00:00Z"
        let invalidDate = "2026-not-a-date"
        let works = [
            item("100", extra: ",\"aiType\":2,\"createDate\":\"\(validDate)\""),
            item("101", extra: ",\"aiType\":\"1\",\"createDate\":\"\(validDate)\""),
            item("102", extra: ",\"aiType\":1,\"createDate\":\"\(invalidDate)\""),
            item("103", type: "7", extra: ",\"aiType\":1,\"createDate\":\"\(canonicalDate)\""),
            item("104", extra: ",\"aiType\":\"unknown\",\"createDate\":\"\(canonicalDate)\""),
            item("105", type: "1", extra: ",\"aiType\":1,\"createDate\":\"\(canonicalDate)\"")
        ]
        // Ranking and search project the same native fixture data through two
        // separate response envelopes. Keep malformed dates and unknown type.
        let data = works.joined(separator: ",")
        var query = PixivQuery(); query.ai = .hide
        for search in [false, true] {
            query.search = search ? "fixture western hour" : ""
            FixtureProtocol.responder = { _ in
                let response = search
                    ? "{\"error\":false,\"body\":{\"illustManga\":{\"data\":[\(data)],\"total\":6,\"lastPage\":2}}}"
                    : "{\"contents\":[\(data)],\"next\":2,\"rank_total\":6}"
                return (200, "application/json", response)
            }
            let page = try await client.page(query: query)
            let expected: [Date?] = [ISO8601DateFormatter().date(from: canonicalDate), nil,
                                     ISO8601DateFormatter().date(from: canonicalDate)]
            expect(page.items.map(\.artworkID) == ["101", "102", "103"]
                && page.items.map(\.createdAt) == expected && page.items.last?.kind == .unknown
                && page.items.allSatisfy { $0.isAIGenerated == false } && page.next?.page == 2 && page.total == 6,
                "page projection preserves numeric/string AI, malformed dates, offset dates, unknown kind and original cursor")
        }
    }

    static func main() async throws {
        let transport = session()
        let client = PixivClient(session: transport, minimumRequestInterval: 0)
        var query = PixivQuery()
        FixtureProtocol.responder = { _ in (200, "application/json", "{\"contents\":[{\"illust_id\":100,\"illust_type\":\"0\",\"illust_page_count\":\"2\",\"title\":\"Fixture\",\"is_masked\":false}],\"next\":2,\"date\":\"20261025\",\"rank_total\":500}") }
        let ranking = try await client.page(query: query)
        expect(ranking.items.count == 1 && ranking.items[0].pageCount == 2, "ranking int/string schema")
        expect(ranking.next?.page == 2 && ranking.next?.date == "20261025", "ranking continuation freezes date")
        expect(ranking.items[0].originalURL == nil, "listing never invents original URL")
        FixtureProtocol.responder = { _ in (200, "application/json", "{\"contents\":[],\"next\":false,\"date\":\"20261025\",\"rank_total\":500}") }
        let end = try await client.page(query: query, request: ranking.next!)
        expect(end.next == nil, "false is terminal, including empty page")
        expect(URLComponents(url: FixtureProtocol.requests.last!.url!, resolvingAgainstBaseURL: false)?.queryItems?.contains(.init(name: "date", value: "20261025")) == true, "date carried to request")

        query.ai = .hide
        FixtureProtocol.responder = { _ in
            (200, "application/json", "{\"contents\":[\(item("113", extra: ",\"aiType\":2")),\(item("114", extra: ",\"aiType\":1")),\(item("115"))],\"next\":2,\"date\":\"20261025\"}")
        }
        let narrowedRanking = try await client.page(query: query)
        expect(narrowedRanking.items.map(\.artworkID) == ["114"] && narrowedRanking.next?.page == 2,
            "ranking narrowing preserves its source order and continuation")
        let rankedParameters = URLComponents(url: FixtureProtocol.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        expect(!rankedParameters.contains { ["order", "ai_type", "s_mode"].contains($0.name) },
            "search-only parameters are never appended to ranking requests")
        query.ai = .include

        query.search = "风景 / #100% OR 空"
        FixtureProtocol.responder = { _ in (200, "application/json", "{\"error\":false,\"body\":{\"illustManga\":{\"data\":[\(item(type: "1")),\(item("101", type: "7")),{\"title\":\"bad\"}],\"total\":999,\"lastPage\":2}}}") }
        let search = try await client.page(query: query)
        expect(search.items.count == 1 && search.items[0].kind == .unknown, "filter known other type; unknown is not image")
        expect(search.items[0].rating == .unknown && search.items[0].isMasked == nil, "missing rating and mask stay unknown")
        expect(search.next?.page == 2 && search.notice != nil, "source continuation survives local filtering and malformed row")
        let searchURL = FixtureProtocol.requests.last!.url!
        expect(searchURL.path.hasSuffix("风景 / #100% OR 空"), "word is one encoded path segment")
        expect(searchURL.absoluteString.contains("%2F") && searchURL.absoluteString.contains("%23"), "path metacharacters encoded")
        let decodedQuery = try JSONDecoder().decode(PixivQuery.self, from: JSONEncoder().encode(query))
        expect(decodedQuery == query, "typed query Codable round trip")

        query.order = .oldest; query.ai = .hide; query.content = .accountAllowed
        FixtureProtocol.responder = { _ in
            (200, "application/json", "{\"error\":false,\"body\":{\"illustManga\":{\"data\":[\(item("110", extra: ",\"aiType\":1")),\(item("111", extra: ",\"aiType\":2")),\(item("112"))],\"total\":999,\"lastPage\":2}}}")
        }
        let sourceFiltered = try await client.page(query: query)
        let parameters = URLComponents(url: FixtureProtocol.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        expect(parameters.contains(.init(name: "order", value: "date")) && parameters.contains(.init(name: "mode", value: "all"))
            && parameters.contains(.init(name: "ai_type", value: "1")), "typed source conditions are sent to the search endpoint")
        expect(sourceFiltered.items.map(\.artworkID) == ["110"] && sourceFiltered.next?.page == 2,
            "hide AI admits only explicit non-AI and retains the source continuation")
        let knownAI = try JSONDecoder().decode(PixivArtworkDTO.self, from: Data(item(extra: ",\"aiType\":2").utf8))
        let unknownAI = try JSONDecoder().decode(PixivArtworkDTO.self, from: Data(item(extra: ",\"aiType\":0").utf8))
        expect(knownAI.artwork().isAIGenerated == true && unknownAI.artwork().isAIGenerated == nil,
            "AI declarations preserve true and unknown rather than inventing non-AI")
        FixtureProtocol.responder = { _ in
            (200, "application/json", "{\"error\":false,\"body\":{\"illustManga\":{\"data\":[\(item("111", extra: ",\"aiType\":2")),\(item("112"))],\"lastPage\":3}}}")
        }
        let beforeEmptyFiltered = FixtureProtocol.requests.count
        let emptyFiltered = try await client.page(query: query, request: sourceFiltered.next!)
        expect(emptyFiltered.items.isEmpty && emptyFiltered.next?.page == 3
            && FixtureProtocol.requests.count == beforeEmptyFiltered + 1, "filtered empty search page never recursively fetches a replacement")
        let includeURL = try PixivRequestURL.search("test", type: .illustrations, page: 1)
        expect(URLComponents(url: includeURL, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "ai_type" } == false,
            "include AI does not invent an AI-only parameter")

        let detailJSON = "{\"error\":false,\"body\":\(item(extra: ",\"pageCount\":2,\"xRestrict\":0,\"sl\":2,\"locationMask\":false,\"urls\":{\"regular\":\"https://i.pximg.net/regular.png\",\"original\":\"https://i.pximg.net/original.png\"}"))}"
        FixtureProtocol.responder = { request in
            if request.url!.path.hasSuffix("/pages") {
                return (200, "application/json", "{\"error\":false,\"body\":[{\"urls\":{\"original\":\"https://i.pximg.net/first.png\",\"regular\":\"https://i.pximg.net/first-small.png\"},\"width\":640,\"height\":480},{\"urls\":{\"original\":\"https://i.pximg.net/second.jpg\",\"small\":null},\"width\":\"800\",\"height\":null}]}")
            }
            return (200, "application/json", detailJSON)
        }
        let detail = try await client.detail(id: "100")
        let assets = try await client.assets(for: detail)
        expect(assets.map { $0.id.reference.sourceID } == ["100:p0", "100:p1"], "actual page identity and zero base")
        expect(assets[1].originalURL.lastPathComponent == "second.jpg" && assets[1].width == 800, "page URLs and dimensions are authoritative")
        expect(detail.rating == .unknown && detail.isMasked == nil, "xRestrict zero does not invent sensitive classification")
        var restricted = detail; restricted.rating = .adult
        let restrictedPages = try await client.assets(for: restricted)
        expect(restrictedPages.count == 2 && restrictedPages.allSatisfy { $0.rating == .adult }, "official age restriction survives every downloaded page asset")
        var unsupported = detail; unsupported.kind = .animation
        do { _ = try await client.assets(for: unsupported); fatalError("ugoira treated as image") }
        catch OnlineImageError.unsupported {}
        var masked = detail; masked.isMasked = true
        do { _ = try await client.assets(for: masked); fatalError("masked original accepted") }
        catch OnlineImageError.forbidden {}

        FixtureProtocol.responder = { _ in (200, "application/json", detailJSON) }
        FixtureProtocol.holdNext = true
        let stale = Task { try await client.detail(id: "100") }
        for _ in 0..<100 where FixtureProtocol.held == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        expect(FixtureProtocol.held != nil, "old request really started")
        let replacement = session()
        await client.replaceSession(replacement)
        do { _ = try await stale.value; fatalError("old session result survived replacement") }
        catch is CancellationError {}
        catch let error as URLError { expect(error.code == .cancelled, "transport cancellation") }
        FixtureProtocol.held = nil
        _ = try await client.detail(id: "100")
        try await checkQueuedCancellation(client: client)

        query = PixivQuery(authorID: "200")
        FixtureProtocol.responder = { request in
            if request.url!.path.hasSuffix("/all") {
                let ids = (100...125).map { "\"\($0)\":null" }.joined(separator: ",")
                return (200, "application/json", "{\"error\":false,\"body\":{\"illusts\":{\(ids)},\"manga\":null}}")
            }
            let ids = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.filter { $0.name == "ids[]" }.compactMap(\.value)
            let works = ids.reversed().map { "\"\($0)\":\($0 == "102" ? "null" : item($0, extra: ",\"xRestrict\":0,\"aiType\":1"))" }.joined(separator: ",")
            return (200, "application/json", "{\"error\":false,\"body\":{\"works\":{\(works)}}}")
        }
        let beforeAuthor = FixtureProtocol.requests.count
        let author1 = try await client.page(query: query)
        let author2 = try await client.page(query: query, request: author1.next!)
        expect(author1.items.count == 23 && author1.items.first?.artworkID == "125" && author1.items.last?.artworkID == "103", "author restores ID slice order with a missing row")
        expect(author2.items.map(\.artworkID) == ["101", "100"] && author2.next == nil, "author cursor consumes snapshot")
        expect(FixtureProtocol.requests.count - beforeAuthor == 3, "author snapshot fetched once")

        query.order = .oldest; query.ai = .hide; query.content = .accountAllowed
        let beforeAuthorOrder = FixtureProtocol.requests.count
        let authorOldest = try await client.page(query: query)
        expect(authorOldest.items.first?.artworkID == "100" && authorOldest.items.last?.artworkID == "123"
            && authorOldest.next?.offset == 24, "author oldest ordering uses the same captured IDs and fixed slice")
        expect(FixtureProtocol.requests.count == beforeAuthorOrder + 1, "author local conditions reuse the ID snapshot")
        FixtureProtocol.responder = { _ in
            (200, "application/json", "{\"error\":false,\"body\":{\"works\":{\"100\":\(item(extra: ",\"xRestrict\":1,\"aiType\":1")),\"101\":\(item("101", extra: ",\"aiType\":1"))}}}")
        }
        query.content = .safe
        let emptyAuthor = try await client.page(query: query)
        expect(emptyAuthor.items.isEmpty && emptyAuthor.next?.offset == 24,
            "safe author narrowing excludes adult and unknown metadata without scanning the next slice")
        let mixedAuthorRows = [
            ("100", item("100", extra: ",\"xRestrict\":1,\"aiType\":1")),
            ("101", item("101", extra: ",\"aiType\":1")),
            ("102", item("102", extra: ",\"xRestrict\":0,\"aiType\":1")),
            ("103", item("103", type: "1", extra: ",\"xRestrict\":0,\"aiType\":1"))]
        let mixedWorks = mixedAuthorRows.reversed().map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",")
        let mixedList = mixedAuthorRows.map { $0.1 }.joined(separator: ",")
        FixtureProtocol.responder = { _ in
            (200, "application/json", "{\"error\":false,\"body\":{\"works\":{\(mixedWorks)}}}")
        }
        let beforeMixedAuthor = FixtureProtocol.requests.count
        let mixedSafe = try await client.page(query: query)
        expect(mixedSafe.items.map(\.artworkID) == ["102"] && mixedSafe.next?.offset == 24 && mixedSafe.total == 26
            && FixtureProtocol.requests.count == beforeMixedAuthor + 1,
            "safe author narrowing keeps explicit non-adult works and excludes adult, unknown and the other type without refill")
        query.content = .accountAllowed
        let mixedAllowed = try await client.page(query: query)
        expect(mixedAllowed.items.map(\.artworkID) == ["100", "101", "102"] && mixedAllowed.next?.offset == 24
            && FixtureProtocol.requests.count == beforeMixedAuthor + 2,
            "account-allowed author results retain adult and unknown works in captured ID order")
        query.content = .safe
        var nonAuthor = PixivQuery()
        FixtureProtocol.responder = { _ in
            (200, "application/json", "{\"contents\":[\(mixedList)],\"next\":2,\"date\":\"20261025\"}")
        }
        let mixedRanking = try await client.page(query: nonAuthor)
        expect(mixedRanking.items.map(\.artworkID) == ["100", "101", "102"] && mixedRanking.next?.page == 2,
            "ranking retains source-scoped adult and unknown results without the author-only narrowing")
        nonAuthor.search = "mixed source scope"
        FixtureProtocol.responder = { _ in
            (200, "application/json", "{\"error\":false,\"body\":{\"illustManga\":{\"data\":[\(mixedList)],\"lastPage\":2}}}")
        }
        let mixedSearch = try await client.page(query: nonAuthor)
        expect(mixedSearch.items.map(\.artworkID) == ["100", "101", "102"] && mixedSearch.next?.page == 2,
            "search retains source-scoped adult and unknown results without the author-only narrowing")
        FixtureProtocol.responder = { _ in (200, "application/json", #"{"error":false,"body":{"illusts":[],"manga":{}}}"#) }
        let emptyAuthorCategory = try await client.page(query: query, refreshAuthorSnapshot: true)
        expect(emptyAuthorCategory.items.isEmpty && emptyAuthorCategory.next == nil && emptyAuthorCategory.total == 0,
            "empty array author category is a valid empty snapshot")

        let bigAuthorID = "99999999999999999999999999999999"
        let opaqueNewest = [bigAuthorID, "0001"] + (100...125).reversed().map(String.init) + ["1"]
        FixtureProtocol.responder = { request in
            if request.url!.path.hasSuffix("/all") {
                let keys = (100...125).map { "\"\($0)\":null" } + [
                    #""125":null"#, #""\u0031\u0032\u0035":null"#, #""0001":null"#, #""1":null"#, "\"\(bigAuthorID)\":null"]
                return (200, "application/json", "{\"error\":false,\"body\":{\"illusts\":{\(keys.joined(separator: ","))},\"manga\":{}}}")
            }
            let ids = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.filter { $0.name == "ids[]" }.compactMap(\.value)
            let works = ids.reversed().map { "\"\($0)\":\(item($0, extra: ",\"xRestrict\":0,\"aiType\":1"))" }.joined(separator: ",")
            return (200, "application/json", "{\"error\":false,\"body\":{\"works\":{\(works)}}}")
        }
        let beforeOpaqueAuthor = FixtureProtocol.requests.count
        for order in [PixivOrder.newest, .oldest] {
            query.order = order
            let first = try await client.page(query: query, refreshAuthorSnapshot: order == .newest)
            let second = try await client.page(query: query, request: first.next!)
            let expected = order == .newest ? opaqueNewest : Array(opaqueNewest.reversed())
            expect(first.items.count == 24 && first.next?.offset == 24 && first.total == 29,
                "repeated and escaped JSON keys describe one author ID before slicing")
            expect((first.items + second.items).map(\.artworkID) == expected && second.next == nil && second.total == 29,
                "both author directions retain leading-zero and beyond-Int identities across pages")
        }
        expect(FixtureProtocol.requests.count - beforeOpaqueAuthor == 5,
            "opaque author ordering reuses one decoded profile snapshot for both directions")

        FixtureProtocol.responder = { _ in (200, "text/html", "<html>challenge</html>") }
        do { _ = try await client.detail(id: "100"); fatalError("HTML treated as JSON") }
        catch OnlineImageError.invalidResponse {}
        FixtureProtocol.responder = { _ in (403, "application/json", "{\"error\":true,\"body\":[]}") }
        do { _ = try await client.detail(id: "100"); fatalError("403 accepted") }
        catch OnlineImageError.forbidden {}
        FixtureProtocol.responder = { _ in (200, "application/json", "{\"error\":true,\"body\":[]}") }
        do { _ = try await client.detail(id: "100"); fatalError("error array decoded as success") }
        catch OnlineImageError.forbidden {}
        FixtureProtocol.responseHeaders = ["Retry-After": "60"]
        FixtureProtocol.responder = { _ in (429, "application/json", "{}") }
        do { _ = try await client.detail(id: "100"); fatalError("429 accepted") }
        catch OnlineImageError.rateLimited {}
        let afterRateLimit = FixtureProtocol.requests.count
        do { _ = try await client.detail(id: "100"); fatalError("Retry-After ignored") }
        catch OnlineImageError.rateLimited {}
        expect(FixtureProtocol.requests.count == afterRateLimit, "cooldown does not send an immediate retry")
        FixtureProtocol.responseHeaders = [:]

        let isolatedConfiguration = URLSessionConfiguration.ephemeral
        isolatedConfiguration.protocolClasses = [FixtureProtocol.self]
        FixtureProtocol.responder = { _ in (200, "text/html", "<html>anonymous document without identity metadata</html>") }
        let isolated = PixivSession(websiteDataStore: .nonPersistent(), networkConfiguration: isolatedConfiguration)
        await isolated.refresh()
        expect(isolated.state.phase == .anonymous, "empty isolated store is anonymous")
        expect(isolated.urlSession.configuration.httpCookieStorage !== HTTPCookieStorage.shared, "Foundation cookie store is private")
        let cookie = HTTPCookie(properties: [.domain: ".pixiv.net", .path: "/", .name: "PHPSESSID", .value: "fixture_only"])!
        let evil = HTTPCookie(properties: [.domain: "evilpixiv.net", .path: "/", .name: "unrelated", .value: "fixture_only"])!
        await isolated.websiteDataStore.httpCookieStore.setCookie(cookie)
        await isolated.websiteDataStore.httpCookieStore.setCookie(evil)
        await isolated.refresh()
        expect(isolated.state.phase == .unknown || isolated.state.phase == .checking, "cookie existence does not authenticate")
        expect(isolated.urlSession.configuration.httpCookieStorage?.cookies?.contains { $0.name == "PHPSESSID" } == true, "isolated cookie bridges")
        expect(isolated.urlSession.configuration.httpCookieStorage?.cookies?.contains { $0.name == "unrelated" } != true, "exact domain boundary")
        let cachedScope = isolated.originalCacheScope
        let restoredCacheSession = PixivSession(websiteDataStore: isolated.websiteDataStore, networkConfiguration: isolatedConfiguration)
        await restoredCacheSession.synchronizeCookies()
        expect(restoredCacheSession.originalCacheScope == cachedScope && !cachedScope.contains(cookie.value),
               "original cache namespace survives a restored owner without saving the session cookie")
        let candidateScope = isolated.scopeID
        let candidateEpoch = isolated.sessionEpoch
        let rotated = HTTPCookie(properties: [.domain: ".pixiv.net", .path: "/", .name: "PHPSESSID", .value: "fixture_rotated"])!
        await isolated.websiteDataStore.httpCookieStore.setCookie(rotated)
        await isolated.refresh()
        expect(isolated.scopeID == candidateScope && isolated.sessionEpoch == candidateEpoch, "ordinary unknown cookie rotation does not reset the grid")
        expect(isolated.originalCacheScope != cachedScope, "original cache namespace follows the current account session independently of request epochs")
        await isolated.refresh(afterExplicitAccountAction: true)
        expect(isolated.scopeID != candidateScope && isolated.sessionEpoch > candidateEpoch, "explicit login/settings action always revokes an unverified account scope")
        let beforeDelete = isolated.sessionEpoch
        await isolated.websiteDataStore.httpCookieStore.deleteCookie(rotated)
        await isolated.refresh()
        expect(isolated.state.phase == .anonymous && isolated.sessionEpoch > beforeDelete, "empty Pixiv cookie snapshot revokes the previous scope")
        await isolated.websiteDataStore.httpCookieStore.setCookie(cookie)
        await isolated.refresh()
        let oldEpoch = isolated.sessionEpoch
        let oldSession = isolated.urlSession
        await isolated.logout()
        expect(isolated.sessionEpoch > oldEpoch && isolated.state.phase == .anonymous && oldSession !== isolated.urlSession, "logout revokes scope and rotates transport")
        let clearedCookies = await isolated.websiteDataStore.httpCookieStore.allCookies()
        expect(clearedCookies.isEmpty, "isolated WebKit data cleared")
        expect(isolated.originalCacheScope == "pixiv-anonymous", "logout cannot reuse the previous account original cache")
        try await checkOfficialIdentityMetadata()
        try await checkNetworkCookieBridge()
        try await checkPageArtworkProjection(client: PixivClient(session: transport, minimumRequestInterval: 0))
        try await checkMixedWireRows(client: PixivClient(session: transport, minimumRequestInterval: 0))
        try await checkAuthorRefreshSnapshot()
        try await checkControlledCookieBridge()
        transport.retire()
        replacement.retire()
        print("Pixiv behavior checks passed")
    }
}

@MainActor
private final class CookieChangeProbe: NSObject, WKHTTPCookieStoreObserver {
    private(set) var count = 0
    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { count += 1 }
}
