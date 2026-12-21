import Foundation

final class QueryTransport: SteamServiceTransporting {
    var isRunning = false
    var onOutput: ((Data) -> Void)?
    var onError: ((String) -> Void)?
    var onTermination: ((Int32) -> Void)?
    var respond: ([String: Any]) -> [String: Any] = { _ in [:] }
    var advertisedCapabilities = [SteamServiceProtocol.trendDaysCapability]
    var sends = 0
    var requests: [[String: Any]] = []
    var holdsResponses = false
    var deferredResponses: [[String: Any]] = []
    func flushResponses() {
        let responses = deferredResponses
        deferredResponses = []
        responses.forEach(emit)
    }
    func start() throws {
        isRunning = true
        emit(["v": 1, "type": "ready", "protocol": 1, "helperVersion": "0.1.0",
              "capabilities": advertisedCapabilities])
    }
    func emit(_ value: [String: Any]) {
        var data = try! JSONSerialization.data(withJSONObject: value); data.append(10); onOutput?(data)
    }
    func send(_ data: Data) -> Bool {
        let request = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        sends += 1
        requests.append(request)
        var result: [String: Any] = ["v": 1, "type": "result", "requestId": request["requestId"]!,
                                    "ok": true, "data": respond(request)]
        if let epoch = request["accountEpoch"] { result["accountEpoch"] = epoch }
        if holdsResponses { deferredResponses.append(result) } else { emit(result) }
        return true
    }
    func closeInput() {}
    func terminate() { isRunning = false }
    func scheduleForcedTermination(after delay: TimeInterval) {}
}

@main struct SteamQueryHarness {
    @MainActor static func main() async throws {
        let authorContext = SteamWorkshopBrowseContext.authorWorkshop(authorName: "Creator",
            workshopURL: URL(string: "https://steamcommunity.com/profiles/76561198000000000/myworkshopfiles/")!)
        let parserCases: [(String, String?)] = [
            (" 00123456\n", "00123456"), ("https://steamcommunity.com/sharedfiles/filedetails/?id=123456789", "123456789"),
            ("https://example.test/?x=1&ID=123456789&other=2", "123456789"), ("prefix\nID=123456", "123456"),
            ("id=١٢٣٤٥٦", "١٢٣٤٥٦"), ("١٢٣٤٥٦", nil), ("12345", nil), ("id=12345", nil),
            ("grid=123456", nil), ("/id=123456", nil), ("id=123456suffix", nil), ("   ", nil)
        ]
        for (input, expected) in parserCases {
            precondition(WallpaperProvider.workshopItemIDSearchID(from: input) == expected,
                         "shared ID search normalization changed: \(input)")
            let serviceID = expected.flatMap { UInt64($0) }.map { String($0) }
            precondition(Projection.workshopItemIDSearchID(from: input) == serviceID,
                         "Workshop detail lookup takes only canonical UInt64 IDs: \(input)")
        }
        precondition(Projection.workshopItemIDSearchID(from: "18446744073709551616") == nil)
        let wire = QueryTransport()
        let client = SteamServiceClient(executablePath: "/fake", transportFactory: { _ in wire })
        let query = SteamWorkshopQueryClient(client: client)
        func item(_ id: String, _ size: Int, created: Int? = nil) -> [String: Any] {
            var value: [String: Any] = ["publishedfileid": id, "creatorSteamId": "76561198000000000", "title": id,
             "description": "detail-\(id)", "consumerAppid": 431960, "fileSize": size,
             "visibility": 0, "banned": false, "subscriptions": 12, "favorited": 3,
             "lifetimeSubscriptions": 20, "lifetimeFavorited": 4, "views": 50,
             "dependencyIds": ["20", "21"],
             "tags": ["1", "2", "3", "4", "5", "6", "7", "8", "Video"]]
            if let created { value["timeCreated"] = created }
            return value
        }
        func page(_ number: Int, _ items: [[String: Any]]) -> [String: Any] {
            ["page": number, "items": items, "total": 3, "hasMore": number < 3, "wrongAppDropped": 0]
        }
        var payload = page(1, [item("1", 10)])
        wire.respond = { _ in payload }
        let first = try await query.browse(sort: .newest, page: 1)
        precondition(first.items[0].tags.count == 9)
        precondition(first.items[0].creatorSteamId == "76561198000000000")
        precondition(first.items[0].description == "detail-1")
        precondition(first.items[0].subscriptions == 12 && first.items[0].views == 50)
        precondition(first.items[0].dependencyIds == ["20", "21"])
        let frame = try SteamServiceFrameDecoder.decode(
            #"{"v":1,"type":"event","event":"probe","data":[["01","标签","01"],["1",1,true,1.25,null,{"flag":false}],[]]}"#
        ).get()
        precondition(frame.root["data"] == .array([
            .array([.string("01"), .string("标签"), .string("01")]),
            .array([.string("1"), .int(1), .bool(true), .double(1.25), .null, .object(["flag": .bool(false)])]),
            .array([])
        ]), "string arrays must preserve duplicates and mixed values must keep their wire types")
        let counts = ["fileSize", "timeUpdated", "timeCreated", "timeSubscribed", "visibility",
                      "subscriptions", "favorited", "lifetimeSubscriptions", "lifetimeFavorited", "views"]
        let texts = ["previewUrl", "description", "banReason", "creatorSteamId", "creatorName", "creatorAvatarUrl"]
        var invalid: [(String, Any)] = [("tags", ["Video", 1]), ("dependencyIds", ["20", true]),
                                        ("banned", 0), ("fileSize", true), ("views", 1.25)]
        for key in counts { invalid.append((key, -1)); invalid.append((key, "0")) }
        for key in texts { invalid.append((key, 0)) }
        var sparse = item("1", 10)
        for key in counts + texts + ["banned"] { sparse[key] = nil }
        payload = page(1, [sparse])
        let missing = try await query.browse(sort: .newest, page: 1)
        for key in counts + texts + ["banned"] { sparse[key] = NSNull() }
        payload = page(1, [sparse])
        let nulls = try await query.browse(sort: .newest, page: 1)
        precondition(missing == nulls && nulls.items[0].fileSize == nil && nulls.items[0].creatorSteamId == nil)
        for (offset, key) in counts.enumerated() { sparse[key] = offset }
        payload = page(1, [sparse])
        let row = try await query.browse(sort: .newest, page: 1).items[0]
        let decoded = [row.fileSize, row.timeUpdated, row.timeCreated, row.timeSubscribed, row.visibility,
                       row.subscriptions, row.favorited, row.lifetimeSubscriptions, row.lifetimeFavorited, row.views]
        precondition(decoded == counts.indices.map { Optional($0) })
        for (key, value) in invalid {
            var bad = item("1", 10)
            bad[key] = value
            payload = page(1, [bad])
            do { _ = try await query.browse(sort: .newest, page: 1); fatalError("wrong type accepted: \(key)") }
            catch SteamServiceClient.RequestError.helperError(let code, _) { precondition(code == "protocolMismatch") }
        }
        var legacyColumns = item("1", 10)
        legacyColumns["fileType"] = 0; legacyColumns["hcontentFile"] = "123456789"
        payload = page(1, [legacyColumns])
        let legacyColumnsPage = try await query.browse(sort: .newest, page: 1)
        precondition(legacyColumnsPage == first, "unused legacy columns do not change the actual decoded page")
        for key in ["items", "page", "total", "hasMore", "wrongAppDropped"] {
            payload = page(1, [item("1", 10)]); payload.removeValue(forKey: key)
            do { _ = try await query.browse(sort: .newest, page: 1); fatalError("missing field accepted: \(key)") }
            catch SteamServiceClient.RequestError.helperError(let code, _) { precondition(code == "protocolMismatch") }
        }
        for bad in [["publishedfileid": "1"], item("", 1), item("abc", 1), item("18446744073709551616", 1)] {
            payload = page(1, [bad])
            do { _ = try await query.browse(sort: .newest, page: 1); fatalError("bad item accepted") } catch { }
        }
        var named = item("1", 1); named["creatorName"] = "海岸作者"
        payload = page(1, [named])
        let namedPage = try await query.browse(sort: .newest, page: 1)
        precondition(namedPage.items.first?.creatorName == "海岸作者")
        named["creatorName"] = 123
        payload = page(1, [named])
        do { _ = try await query.browse(sort: .newest, page: 1); fatalError("bad creator name accepted") } catch { }
        var badCreator = item("1", 1); badCreator["creatorSteamId"] = "vanity-name"
        payload = page(1, [badCreator])
        do { _ = try await query.browse(sort: .newest, page: 1); fatalError("bad creator accepted") } catch { }
        var badBanned = item("1", 1); badBanned["banned"] = "false"
        payload = page(1, [badBanned])
        do { _ = try await query.browse(sort: .newest, page: 1); fatalError("bad moderation accepted") } catch { }
        var badDependency = item("1", 1); badDependency["dependencyIds"] = ["not-an-id"]
        payload = page(1, [badDependency])
        do { _ = try await query.browse(sort: .newest, page: 1); fatalError("bad dependency accepted") } catch { }
        payload = ["states": ["1": "false"]]
        do { _ = try await query.subscriptionStates(ids: ["1"]); fatalError("invalid bool accepted") } catch { }
        payload = ["states": [:]]
        do { _ = try await query.subscriptionStates(ids: ["1"]); fatalError("missing state treated false") } catch { }
        payload = ["ids": ["1", 2], "page": 1, "total": 2, "hasMore": false]
        do { _ = try await query.favoriteIds(page: 1); fatalError("invalid ID dropped") } catch { }
        payload = page(0, []); payload["partial"] = [["publishedfileid": "7", "code": "unsupportedContent"]]
        let partial = try await query.details(ids: ["7"])
        precondition(partial.partialErrors.first?.publishedFileId == "7")

        let browse = SteamKitBrowseStore(queryClient: query)
        let searchProjection = Projection(browse)
        searchProjection.browseContext = authorContext
        searchProjection.browserItems = [.init(id: "123456789"), .init(id: "987654321")]
        searchProjection.browserQuery = "https://steamcommunity.com/sharedfiles/filedetails/?ID=123456789"
        searchProjection.updateDisplayedBrowserItems()
        precondition(searchProjection.displayedBrowserItems.map(\.id) == ["123456789"],
                     "the real browser projection must consume the shared URL parser")
        let longTag = String(repeating: "前", count: 26) + " Long-Tag 🌗"
        let authorRows = (0..<108).map { index -> Projection.MembershipItem in
            var row = Projection.MembershipItem(id: String(100_000_000 + index))
            row.title = index == 5 ? "Φῶς" : "Works"
            row.author = index % 11 == 0 ? "I\u{307} Creator" : "İ Creator"
            row.summary = index % 3 == 0 ? "" : "café e\u{301}"
            row.descriptionText = index == 7 ? "description-only 🌙" : row.summary
            row.tags = index < 20 ? ["unique-\(index)"] : ["MÉDIA", "ME\u{301}DIA", "Scene", longTag]
            return row
        }
        searchProjection.browserItems = authorRows
        let fetchedBeforeFilter = wire.requests.count
        let searches = ["MÉDIA", "i", "I\u{307}", "Creator", "café", "e\u{301}", "Φῶς", "Long-Tag", "description-only",
                        "not found", " \n ", " 0000100000007 ", "unique-11",
                        "https://steamcommunity.com/sharedfiles/filedetails/?id=100000007", "MÉDIA"]
        for query in searches {
            let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let folded = search.localizedLowercase
            let workID = Projection.workshopItemIDSearchID(from: search)?.localizedLowercase ?? folded
            let expected = search.isEmpty ? authorRows : authorRows.filter {
                $0.title.localizedLowercase.contains(folded) || $0.author.localizedLowercase.contains(folded)
                    || $0.summary.localizedLowercase.contains(folded) || $0.descriptionText.localizedLowercase.contains(folded)
                    || $0.tags.contains { $0.localizedLowercase.contains(folded) } || $0.id.localizedLowercase.contains(workID)
            }
            searchProjection.browserQuery = query
            searchProjection.updateDisplayedBrowserItems()
            precondition(searchProjection.displayedBrowserItems.map(\.id) == expected.map(\.id),
                         "Author search must preserve order and fresh language/field/ID matching: \(query)")
        }
        precondition(wire.requests.count == fetchedBeforeFilter, "Author local search must not fetch later pages")
        let key = browse.makePersonalKey(source: .mySubscriptions, accountSteamID: "a", contentMode: .all,
            filters: .none, search: "", window: .allTime, personalSort: .fileSize)
        browse.resetFor(key: key)
        payload = page(1, [item("1", 10)])
        _ = try await browse.fetchPersonal(page: 1, generation: browse.bumpGeneration())
        payload = page(2, [item("2", 100), item("1", 20)])
        let loaded = try await browse.fetchPersonal(page: 2, generation: browse.bumpGeneration())
        precondition(loaded.items.count == 2 && browse.rawItems.count == 2)
        precondition(Projection(browse).steamKitPersonalPostProcess(loaded.items).map(\.publishedFileId) == ["2", "1"], "sort whole loaded set, not page append")
        payload = [:]
        do { _ = try await browse.fetchPersonal(page: 3, generation: browse.bumpGeneration()); fatalError("bad page accepted") } catch { }
        precondition(browse.nextPage == 3 && browse.rawItems.count == 2, "failure preserves raw pages and next page")
        payload = page(3, [item("3", 30)])
        _ = try await browse.fetchPersonal(page: 3, generation: browse.generation - 1)
        precondition(browse.nextPage == 3 && browse.rawItems.count == 2, "stale page cannot commit")
        precondition(SteamKitBrowseStore.sort(for: .updated) == .updated)
        let discoverySnapshot = browse.snapshot()

        let searchKey = browse.makeKey(source: .featured, contentMode: .all, filters: .none,
            search: "城市 Night", window: .month)
        precondition(searchKey.sort == .relevance && searchKey.trendDays == nil)
        browse.resetFor(key: searchKey)
        let searchGeneration = browse.bumpGeneration()
        let firstRequest = wire.requests.count
        for (number, ids) in [[33, 12], [12, 25], [33, 4]].enumerated() {
            payload = page(number + 1, ids.map { item(String($0), 10) })
            _ = try await browse.fetch(page: number + 1, generation: searchGeneration)
        }
        let searchRequests = wire.requests.dropFirst(firstRequest).compactMap { $0["payload"] as? [String: Any] }
        precondition(searchRequests.count == 3 && searchRequests.enumerated().allSatisfy { index, request in
            request["sort"] as? String == "relevance" && request["page"] as? Int == index + 1
                && request["search"] as? String == "城市 Night" && request["days"] == nil
        })
        precondition(browse.rawItems.map(\.publishedFileId) == ["33", "12", "25", "4"])
        let trendSearchOrder = SteamWorkshopSearchOrder(source: .featured, trendingWindow: .week)
        let trendSearchKey = browse.makeKey(source: .featured, contentMode: .all, filters: .none,
            search: "城市 Night", window: .month, searchOrder: trendSearchOrder)
        let clearedKey = browse.makeKey(source: .featured, contentMode: .all, filters: .none,
            search: "", window: .month, searchOrder: trendSearchOrder)
        precondition(trendSearchKey.sort == .trend && trendSearchKey.trendDays == 7 && clearedKey.trendDays == 30)

        // 分面筛选：discovery 键把面选择编译为服务端 taggroups（面内 OR、
        // 跨面 AND），content mode 仍是 AND requiredtag；updated 排序放行。
        let facetKey = browse.makeKey(source: .updated, contentMode: .video,
            filters: SteamWorkshopBrowseFacetFilters(themes: [.anime], ageRating: .everyone,
                resolutions: [.uhd4k]),
            search: "", window: .allTime)
        browse.resetFor(key: facetKey)
        payload = page(1, [item("21", 10)])
        var seenTagGroups: [[String]] = []
        var seenTags: [String] = []
        var seenSort = ""
        var seenTrendDays: Int?
        wire.respond = { request in
            precondition(request["command"] as? String == "queryBrowse")
            let requestPayload = request["payload"] as! [String: Any]
            seenSort = requestPayload["sort"] as! String
            seenTags = requestPayload["tags"] as? [String] ?? []
            seenTagGroups = requestPayload["tagGroups"] as? [[String]] ?? []
            seenTrendDays = requestPayload["days"] as? Int
            return payload
        }
        let facet = try await browse.fetch(page: 1, generation: browse.bumpGeneration())
        precondition(seenSort == "updated", "updated sort reaches helper")
        precondition(seenTags == ["Video"], "content mode stays AND tag")
        precondition(seenTagGroups.count == 3 && seenTagGroups[0] == ["Anime"]
            && seenTagGroups[1] == ["Everyone"] && seenTagGroups[2] == ["3840 x 2160"],
            "facet groups: in-facet OR, cross-facet AND")
        precondition(facet.items.count == 1)
        precondition(SteamWorkshopTrendingWindow.today.rankingDays == 1
            && SteamWorkshopTrendingWindow.week.rankingDays == 7
            && SteamWorkshopTrendingWindow.month.rankingDays == 30
            && SteamWorkshopTrendingWindow.quarter.rankingDays == 90
            && SteamWorkshopTrendingWindow.halfYear.rankingDays == 180
            && SteamWorkshopTrendingWindow.year.rankingDays == 365
            && SteamWorkshopTrendingWindow.allTime.rankingDays == nil,
            "trend windows must map to the supported remote ranking interval")

        // A trend window defines the remote ranking interval. It is not a
        // publication-date filter: an older item returned by Steam must keep
        // its server order and remain visible.
        let trendKey = browse.makeKey(source: .featured, contentMode: .video,
            filters: .none, search: "", window: .week)
        browse.resetFor(key: trendKey)
        payload = page(1, [item("22", 10, created: 1)])
        let trend = try await browse.fetch(page: 1, generation: browse.bumpGeneration())
        let trendProjection = Projection(browse)
        trendProjection.source = .featured
        trendProjection.trendingWindow = .week
        precondition(trendProjection.steamKitPostProcess(trend.items)
            .map(\.publishedFileId) == ["22"],
            "trend days rank the remote result and cannot delete older publications")
        precondition(seenTrendDays == 7 && trendKey.trendDays == 7,
            "the frozen query key must carry the week ranking interval to the helper")

        // Freeze capability negotiation at the actual browse business entry.
        // An old helper may still serve all-time trend results, but a week
        // window must fail before any request reaches its wire.
        let oldWire = QueryTransport()
        oldWire.advertisedCapabilities = []
        oldWire.respond = { _ in page(1, [item("77", 10, created: 1)]) }
        let oldClient = SteamServiceClient(executablePath: "/old-helper", transportFactory: { _ in oldWire })
        let oldQuery = SteamWorkshopQueryClient(client: oldClient)
        let oldBrowse = SteamKitBrowseStore(queryClient: oldQuery)
        let allTimeKey = oldBrowse.makeKey(source: .featured, contentMode: .video,
            filters: .none, search: "", window: .allTime)
        oldBrowse.resetFor(key: allTimeKey)
        let oldAllTime = try await oldBrowse.fetch(page: 1, generation: oldBrowse.bumpGeneration())
        precondition(oldAllTime.items.map(\.publishedFileId) == ["77"] && oldWire.sends == 1,
            "an old helper must remain compatible with an all-time trend query")
        let allTimePayload = oldWire.requests.last?["payload"] as? [String: Any]
        precondition(allTimePayload?["days"] == nil, "all-time must not send trend days")
        let oldWeekKey = oldBrowse.makeKey(source: .featured, contentMode: .video,
            filters: .none, search: "", window: .week)
        oldBrowse.resetFor(key: oldWeekKey)
        do {
            _ = try await oldBrowse.fetch(page: 1, generation: oldBrowse.bumpGeneration())
            fatalError("old helper accepted a windowed trend query")
        } catch SteamServiceClient.RequestError.incompatibleProtocol {
            precondition(oldWire.sends == 1,
                "a missing trend capability must reject before the windowed wire send")
        }

        let multi = SteamWorkshopBrowseFacetFilters(themes: [.anime, .nature],
            ageRating: .everyone, resolutions: [.uhd4k, .fhd])
        precondition(multi.tagGroups == [["Anime", "Nature"], ["Everyone"], ["3840 x 2160", "1920 x 1080"]])
        guard let accepts = multi.personalTagFilter() else { fatalError("Active selections must filter") }
        precondition(accepts(["Nature", "Everyone", "1920 x 1080"]))
        precondition(accepts(["anime", "Everyone", "3840 x 2160"]))
        precondition(!accepts(["City", "Everyone", "1920 x 1080"]))
        precondition(!accepts(["Anime", "Everyone", "2560 x 1440"]))
        precondition(!accepts(["Anime", "Mature", "3840 x 2160"]))

        let unknown = SteamWorkshopBrowseFacetFilters(resolutions: [.other])
        precondition(unknown.personalTagFilter()?(["Other"]) == false)
        precondition(accepts(["Mature", "Anime", "EVERYONE", "1920 x 1080"]), "rating precedence is not tag order")

        let folded = SteamWorkshopBrowseFacetFilters(themes: [.scifi], ageRating: .everyone,
            resolutions: [.fhd]).personalTagFilter()!
        precondition(folded(["sci-FI", "everyone", "1920 X 1080"]))
        precondition(!folded(["Sci-Fi ", "Everyone", "1920 x 1080"]))
        precondition(!folded(["Sci-Fi", "Everyone", "1920x1080"]))
        let mode = SteamWorkshopBrowserContentMode.scene
        for tag in ["ſcene", "ſCENE", "Sce\u{301}ne", "Scene\n", "Scene\u{0}", "Scene 🌙", "", "scene"] {
            precondition(mode.allows(tags: [tag]) == (tag.caseInsensitiveCompare("Scene") == .orderedSame))
        }
        for tag in ["Sci-ﬁ", "Ｓci-Fi", "Sci-Fi\u{200B}", "SCI-FI", "Sci-Fi and more tags"] {
            precondition(folded([tag, "Everyone", "1920 x 1080"]) ==
                ("Sci-Fi".caseInsensitiveCompare(tag) == .orderedSame))
        }

        var activeFacets = SteamWorkshopBrowseFacetFilters(themes: [.scifi, .anime, .nature],
            resolutions: [.other, .fhd, .uhd4k])
        let selectedFacets = activeFacets.personalTagFilter()!
        for tag in ["", "ſci-Fi", "Sci-ﬁ", "Sci-Fi\u{0}", "Nature\n", "Anime ", "Ｓci-Fi", "Sci-Fi",
                    "NATURE", "aNiMe", "City", "0123456789abcdef", "0123456789abcdefg"] {
            let expected = ["Sci-Fi", "Anime", "Nature"].contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
            precondition(selectedFacets([tag, tag, "1920 X 1080"]) == expected)
        }
        precondition(!selectedFacets([]) && !selectedFacets(["Anime", "1920x1080"]))
        activeFacets.themes = [.city]
        precondition(!activeFacets.personalTagFilter()!(["Anime", "3840 x 2160"]))
        precondition(selectedFacets(["Anime", "3840 x 2160"]))
        activeFacets = .none
        precondition(activeFacets.personalTagFilter() == nil)

        var categories: SteamWorkshopBrowserContentMode = .all
        categories.toggle(.video)
        categories.toggle(.scene)
        precondition(categories == [.video, .scene])
        precondition(categories.queryTags == ["Video", "Scene"])
        precondition(categories.allows(tags: ["Scene"]) && categories.allows(tags: ["video"]))
        precondition(!categories.allows(tags: ["Web"]))
        let combinedKey = browse.makeKey(source: .updated, contentMode: categories,
            filters: multi, search: "", window: .allTime)
        precondition(combinedKey != facetKey, "category combinations must invalidate the query")
        precondition(combinedKey == browse.makeKey(source: .updated, contentMode: [.scene, .video],
            filters: multi, search: "", window: .allTime), "click order must not change key")
        browse.resetFor(key: combinedKey)
        _ = try await browse.fetch(page: 1, generation: browse.bumpGeneration())
        precondition(seenTags.isEmpty, "multiple categories cannot be AND required tags")
        precondition(seenTagGroups == [["Video", "Scene"]] + multi.tagGroups)
        var videoItem = item("31", 30)
        videoItem["tags"] = ["Video", "Anime", "Everyone", "3840 x 2160"]
        var sceneItem = item("32", 20)
        sceneItem["tags"] = ["Scene", "Nature", "Everyone", "1920 x 1080"]
        var webItem = item("33", 10)
        webItem["tags"] = ["Web", "Anime", "Everyone", "3840 x 2160"]
        payload = page(1, [videoItem, sceneItem, webItem])
        let mixed = try await browse.fetch(page: 1, generation: browse.bumpGeneration())
        let visibleIDs = Set(Projection(browse).steamKitPersonalPostProcess(mixed.items).map(\.publishedFileId))
        precondition(visibleIDs == ["31", "32"], "grid projection must keep Video/Scene and reject Web")
        let reversedPair = [mixed.items[1], mixed.items[0]]
        browse.resetFor(key: browse.makePersonalKey(source: .myFavorites, accountSteamID: "a",
            contentMode: categories, filters: multi, search: "3", window: .allTime, personalSort: .fileSize))
        let personal = Projection(browse)
        precondition(personal.steamKitPersonalPostProcess(reversedPair).map(\.publishedFileId) == ["31", "32"],
            "same count does not imply the same order")
        personal.personalSort = .subscriptionDate
        precondition(personal.steamKitPersonalPostProcess(reversedPair) == reversedPair, "ties retain source order")
        browse.resetFor(key: browse.makePersonalKey(source: .myFavorites, accountSteamID: "a",
            contentMode: .all, filters: .none, search: "31", window: .allTime, personalSort: .subscriptionDate))
        precondition(personal.steamKitPersonalPostProcess(reversedPair) == [mixed.items[0]], "search alone restricts rows")
        categories.toggle(.scene)
        precondition(categories == .video)
        categories.toggle(.video)
        precondition(categories == .all && categories.queryTags.isEmpty)

        let authorKey = browse.makeAuthorKey(creatorSteamID: "76561198000000000")
        browse.resetFor(key: authorKey)
        payload = page(1, [item("10", 10)])
        wire.respond = { request in
            precondition(request["command"] as? String == "queryAuthor")
            let requestPayload = request["payload"] as! [String: Any]
            precondition(requestPayload["creatorSteamId"] as? String == "76561198000000000")
            return payload
        }
        let author = try await browse.fetch(page: 1, generation: browse.bumpGeneration())
        precondition(author.items.map(\.publishedFileId) == ["10"])
        precondition(authorKey.contentTypeTags.isEmpty && authorKey.filters.isEmpty,
            "author requests cannot inherit hidden discovery filters")
        let authorProjection = Projection(browse)
        authorProjection.browserContentMode = .video
        authorProjection.facetFilters = multi
        precondition(authorProjection.steamKitPostProcess(mixed.items).map(\.publishedFileId)
            == ["31", "32", "33"], "all author content types survive discovery filters")

        let detailsKey = browse.makeDetailsKey(itemID: "11")
        browse.resetFor(key: detailsKey)
        payload = page(0, [item("11", 11)])
        wire.respond = { request in
            if request["command"] as? String != "queryDetails" { return [:] }
            return payload
        }
        let details = try await browse.fetch(page: 1, generation: browse.bumpGeneration())
        precondition(details.items.map(\.publishedFileId) == ["11"] && !details.hasMore)
        let detailGeneration = browse.generation
        browse.restore(discoverySnapshot)
        precondition(browse.generation == detailGeneration + 1)
        precondition(browse.currentKey == key && browse.nextPage == 3 && browse.hasMore)
        precondition(browse.rawItems.map(\.publishedFileId) == ["1", "2"])

        // A removal edits the loaded feed in place. Offset pages overlap on the
        // next continuation; even replaying page one must keep later survivors.
        let membership = SteamKitBrowseStore(queryClient: query)
        membership.resetFor(key: key)
        wire.respond = { _ in payload }
        payload = page(1, [item("101", 10), item("102", 10)])
        _ = try await membership.fetchPersonal(page: 1, generation: membership.bumpGeneration(), replacingLoadedItems: true)
        payload = page(2, [item("103", 10), item("104", 10)])
        _ = try await membership.fetchPersonal(page: 2, generation: membership.bumpGeneration())
        let membershipProjection = Projection(membership)
        membershipProjection.browserItems = membership.rawItems.map { .init(id: $0.publishedFileId) }
        let beforeRemoval = membership.generation
        membershipProjection.reconcileSubscriptionWrite(itemID: "102", isSubscribed: false)
        precondition(membershipProjection.browserItems.map(\.id) == ["101", "103", "104"])
        precondition(membership.rawItems.map(\.publishedFileId) == ["101", "103", "104"])
        precondition(membershipProjection.refreshes == 0 && membership.nextPage == 2)
        payload = page(3, [item("102", 10), item("999", 10)])
        _ = try await membership.fetchPersonal(page: 3, generation: beforeRemoval)
        precondition(membership.rawItems.map(\.publishedFileId) == ["101", "103", "104"], "old page cannot resurrect removed membership")
        payload = page(2, [item("104", 10), item("105", 10)])
        _ = try await membership.fetchPersonal(page: membership.nextPage, generation: membership.bumpGeneration())
        precondition(membership.rawItems.map(\.publishedFileId) == ["101", "103", "104", "105"], "overlap includes the remote page boundary item")
        membershipProjection.reconcileSubscriptionWrite(itemID: "101", isSubscribed: false)
        precondition(membership.nextPage == 2)
        membershipProjection.reconcileSubscriptionWrite(itemID: "103", isSubscribed: false)
        precondition(membership.nextPage == 1)
        payload = page(1, [item("104", 10), item("106", 10)])
        _ = try await membership.fetchPersonal(page: 1, generation: membership.bumpGeneration())
        precondition(membership.rawItems.map(\.publishedFileId) == ["104", "105", "106"], "page-one continuation preserves later loaded survivors")
        let oldPageObservation = membershipProjection.steamSubscriptions.beginMembershipObservation()
        membershipProjection.steamSubscriptions.refresh("104")
        for _ in 0..<1000 {
            if membershipProjection.steamSubscriptions.state(for: "104") == .known(false) { break }
            await Task.yield()
        }
        precondition(membershipProjection.steamKitPersonalPostProcess(membership.rawItems).map(\.publishedFileId) == ["105", "106"], "confirmed negatives stay out of future and restored personal projections")
        membershipProjection.browserItems = membership.rawItems.map { .init(id: $0.publishedFileId) }
        precondition(membershipProjection.displayedBrowserItems.map(\.id) == ["105", "106"], "restored browser snapshots honor current membership")
        membershipProjection.browseContext = authorContext
        membershipProjection.updateDisplayedBrowserItems()
        precondition(membershipProjection.displayedBrowserItems.map(\.id) == ["104", "105", "106"], "an author's page is independent of subscription membership")
        membershipProjection.browseContext = .discovery
        membershipProjection.steamSubscriptions.observeSubscribedIDs(["104"], observation: oldPageObservation)
        precondition(membershipProjection.steamSubscriptions.state(for: "104") == .known(false), "a page started before readback cannot resurrect a removed subscription")
        let newPageObservation = membershipProjection.steamSubscriptions.beginMembershipObservation()
        membershipProjection.steamSubscriptions.observeSubscribedIDs(["104"], observation: newPageObservation)
        precondition(membershipProjection.steamSubscriptions.state(for: "104") == .known(true), "a fresh page can discover a subscription restored externally")
        membershipProjection.reconcileSubscriptionWrite(itemID: "104", isSubscribed: true)
        precondition(membershipProjection.refreshes == 0, "a rejected unsubscribe leaves existing membership alone")
        membershipProjection.source = .myFavorites
        membershipProjection.updateDisplayedBrowserItems()
        precondition(membershipProjection.displayedBrowserItems.map(\.id) == ["104", "105", "106"], "favorite membership is independent of subscription membership")
        membershipProjection.reconcileSubscriptionWrite(itemID: "104", isSubscribed: false)
        precondition(membership.rawItems.map(\.publishedFileId) == ["104", "105", "106"], "subscription actions cannot remove favorite cards")
        membershipProjection.source = .mySubscriptions
        membershipProjection.browseContext = authorContext
        membershipProjection.reconcileSubscriptionWrite(itemID: "104", isSubscribed: false)
        precondition(membership.rawItems.count == 3, "an author view keeps the author's work")

        // The actual write/readback hook must re-project a details-route card
        // whose cached content survived an unsubscribe.
        let detailStore = SteamKitBrowseStore(queryClient: query)
        detailStore.resetFor(key: detailStore.makeDetailsKey(itemID: "401"))
        let detailProjection = Projection(detailStore)
        detailProjection.browserItems = [.init(id: "401")]
        detailProjection.steamSubscriptions.refresh("401")
        for _ in 0..<1000 {
            if detailProjection.steamSubscriptions.state(for: "401") == .known(false) { break }
            await Task.yield()
        }
        detailProjection.reconcileSubscriptionWrite(itemID: "401", isSubscribed: false)
        precondition(detailProjection.displayedBrowserItems.isEmpty)
        detailProjection.steamSubscriptions.toggle("401")
        for _ in 0..<1000 {
            if detailProjection.steamSubscriptions.state(for: "401") == .known(true) { break }
            await Task.yield()
        }
        precondition(detailProjection.displayedBrowserItems.map(\.id) == ["401"], "subscribe hook restores the hidden cached card")
        let restoredStore = SteamKitBrowseStore(queryClient: query)
        restoredStore.resetFor(key: key)
        payload = page(1, [item("501", 10), item("502", 10)])
        _ = try await restoredStore.fetchPersonal(page: 1, generation: restoredStore.bumpGeneration(), replacingLoadedItems: true)
        let restored = Projection(restoredStore)
        restored.browserItems = restoredStore.rawItems.map { .init(id: $0.publishedFileId) }
        let saved = restored.makeDiscoveryBrowseSnapshot()
        restoredStore.resetFor(key: authorKey)
        restored.browseContext = authorContext
        restored.steamSubscriptions.observeSubscribedIDs(["501"])
        restored.steamSubscriptions.toggle("501")
        for _ in 0..<1000 {
            if restored.steamSubscriptions.state(for: "501") == .known(false) { break }
            await Task.yield()
        }
        restored.browseContext = .discovery
        restored.restoreDiscoveryBrowseSnapshot(saved)
        precondition(restored.navigations == 0 && restoredStore.nextPage == 1,
            "author-page unsubscribe rewinds the saved personal page boundary")
        precondition(restored.browserItems.map(\.id) == ["502"])
        // Restoring subscriptions reconciles the union, not just visible or successful rows.
        let unionStore = SteamKitBrowseStore(queryClient: query)
        unionStore.restore(.init(key: key, nextPage: 7, hasMore: true, rawItems: saved.steamKitBrowseSnapshot.rawItems,
            partialErrors: [.init(publishedFileId: "501", code: "overlap"),
                            .init(publishedFileId: "700", code: "keep"),
                            .init(publishedFileId: "801", code: "errorOnly")],
            refreshedAt: 1, firstPageIDs: ["501", "502", "801"], remoteTotal: 210))
        let savedUnion = unionStore.snapshot()
        precondition(unionStore.removeSubscribedItem("501"))
        payload = page(6, [item("502", 21), item("903", 12)])
        let continued = try await unionStore.fetchPersonal(page: unionStore.nextPage, generation: unionStore.bumpGeneration())
        precondition(continued.items.map(\.publishedFileId) == ["502", "903"])
        precondition(continued.items.first?.fileSize == 21)
        unionStore.restore(savedUnion)
        payload = page(7, [item("501", 11), item("904", 12)])
        let reopened = try await unionStore.fetchPersonal(page: unionStore.nextPage, generation: unionStore.bumpGeneration())
        precondition(reopened.items.map(\.publishedFileId) == ["501", "502", "904"])
        // Three overlapping replies admit 61 surviving rows before Back.
        for (offset, ids) in [1000..<1030, 1030..<1060, 1060..<1061].enumerated() {
            payload = page(8 + offset, ids.map { item(String($0), 10) })
            _ = try await unionStore.fetchPersonal(page: 8 + offset, generation: unionStore.bumpGeneration())
        }
        let tailRows = unionStore.rawItems.suffix(61)
        unionStore.restore(.init(key: key, nextPage: 7, hasMore: true, rawItems: savedUnion.rawItems + continued.items.suffix(1) + tailRows,
            partialErrors: savedUnion.partialErrors, refreshedAt: savedUnion.refreshedAt,
            firstPageIDs: savedUnion.firstPageIDs, remoteTotal: savedUnion.remoteTotal))
        let union = Projection(unionStore)
        union.browserItems = [.init(id: "501"), .init(id: "702"), .init(id: "803"), .init(id: "701")]
        let unionSnapshot = union.makeDiscoveryBrowseSnapshot()
        let removed = ["501", "502", "801", "803"] // overlap, raw-only, error-only, card-only
        for id in removed { union.steamSubscriptions.refresh(id) }
        for _ in 0..<1000 {
            if removed.allSatisfy({ union.steamSubscriptions.state(for: $0) == .known(false) }) { break }
            await Task.yield()
        }
        precondition(removed.allSatisfy { union.steamSubscriptions.state(for: $0) == .known(false) })
        union.updateDisplayedBrowserItems()
        precondition(union.displayedBrowserItems.map(\.id) == ["702", "701"], "only known negatives hide cards")
        let generationBeforeRestore = unionStore.generation
        union.restoreDiscoveryBrowseSnapshot(unionSnapshot)
        let reconciled = unionStore.snapshot()
        precondition(unionStore.generation == generationBeforeRestore + 1 + removed.count && reconciled.nextPage == 3,
            "restore rewinds once per unique removed ID across all three sources")
        precondition(reconciled.rawItems.map(\.publishedFileId) == ["903"] + tailRows.map(\.publishedFileId) && reconciled.firstPageIDs.isEmpty)
        precondition(reconciled.partialErrors.map(\.publishedFileId) == ["700"])
        precondition(reconciled.hasMore && reconciled.remoteTotal == 210 && reconciled.refreshedAt == nil)
        precondition(union.browserItems.map(\.id) == ["702", "701"] && union.displayedBrowserItems.map(\.id) == ["702", "701"])
        payload = page(3, [item("903", 33), item("905", 10)])
        let overlap = try await unionStore.fetchPersonal(page: 3, generation: unionStore.bumpGeneration()) // overlap replaces in place
        precondition(overlap.items.map(\.publishedFileId) == ["903"] + tailRows.map(\.publishedFileId) + ["905"] && overlap.items.first?.fileSize == 33)
        let observation = restored.steamSubscriptions.beginMembershipObservation()
        payload = page(1, [item("502", 10), item("503", 10)])
        let replay = try await restoredStore.fetchPersonal(page: restoredStore.nextPage, generation: restoredStore.bumpGeneration())
        restored.steamSubscriptions.observeSubscribedIDs(replay.observedSubscribedIDs, observation: observation)
        precondition(restored.steamKitPersonalPostProcess(replay.items).map(\.publishedFileId) == ["502", "503"],
            "overlap fills the boundary without resurrecting the canceled card")
        restoredStore.restore(saved.steamKitBrowseSnapshot)
        payload = page(2, [item("504", 10)])
        let freshObservation = restored.steamSubscriptions.beginMembershipObservation()
        let merged = try await restoredStore.fetchPersonal(page: 2, generation: restoredStore.bumpGeneration())
        restored.steamSubscriptions.observeSubscribedIDs(merged.observedSubscribedIDs, observation: freshObservation)
        precondition(merged.items.contains { $0.publishedFileId == "501" }
            && restored.steamSubscriptions.state(for: "501") == .known(false),
            "merged cache cannot supply fresh positive membership evidence")
        restored.steamAuth.steamId = "b"
        restored.restoreDiscoveryBrowseSnapshot(saved)
        precondition(restored.navigations == 1, "account B cannot restore account A's personal feed")
        restored.steamAuth.steamId = "a"; restored.steamAuth.isOnline = false
        restored.restoreDiscoveryBrowseSnapshot(saved)
        precondition(restored.navigations == 2, "logged-out personal restoration navigates to login guidance")

        // The detail inspector can remove membership while a new initial page
        // is in flight, even though that key has no raw items yet.
        let emptyStore = SteamKitBrowseStore(queryClient: query)
        emptyStore.resetFor(key: key)
        let initialGeneration = emptyStore.bumpGeneration()
        let loading = Projection(emptyStore)
        loading.browserState = .loading
        loading.reconcileSubscriptionWrite(itemID: "601", isSubscribed: false)
        precondition(loading.refreshes == 1 && emptyStore.generation > initialGeneration,
            "remove miss retires and restarts an initial personal page")
        payload = page(1, [item("601", 10), item("602", 10)])
        _ = try await emptyStore.fetchPersonal(page: 1, generation: initialGeneration)
        precondition(emptyStore.nextPage == 1 && emptyStore.rawItems.isEmpty,
            "stale initial page cannot advance the cursor after remove miss")

        // Real section navigation, success TTL and loaded-tail preservation.
        var clock: TimeInterval = 1000
        let cache = SteamKitBrowseStore(queryClient: query, now: { clock })
        cache.resetFor(key: key)
        payload = page(1, [item("701", 10), item("702", 10)])
        _ = try await cache.fetchPersonal(page: 1, generation: cache.bumpGeneration(), replacingLoadedItems: true)
        clock += 30
        payload = page(2, [item("703", 10)])
        _ = try await cache.fetchPersonal(page: 2, generation: cache.bumpGeneration())
        let tabs = Projection(cache)
        tabs.browserItems = cache.rawItems.map { .init(id: $0.publishedFileId) }
        tabs.currentBrowserScrollOffsetY = 550
        tabs.consecutiveEmptyLoadMorePages = 3
        tabs.browserLoadMoreRetryAfter = Date().addingTimeInterval(30)
        let retryAfter = tabs.browserLoadMoreRetryAfter
        tabs.enterBrowseSection(.discovery)
        precondition(tabs.navigations == 1 && tabs.source == .featured)
        let publicKey = cache.makeKey(source: .featured, contentMode: .all,
            filters: .none, search: "", window: .allTime)
        cache.resetFor(key: publicKey)
        payload = page(1, [item("801", 10), item("802", 10)])
        _ = try await cache.fetch(page: 1, generation: cache.bumpGeneration())
        tabs.browserItems = cache.rawItems.map { .init(id: $0.publishedFileId) }
        tabs.browserState = .loaded
        tabs.currentBrowserScrollOffsetY = 120
        tabs.pendingBrowserScrollRestoreOffset = nil
        tabs.enterBrowseSection(.personal)
        precondition(tabs.browserItems.map(\.id) == ["701", "702", "703"] && cache.nextPage == 3)
        precondition(tabs.pendingBrowserScrollRestoreOffset == 550 && tabs.personalSort == .fileSize)
        precondition(tabs.consecutiveEmptyLoadMorePages == 3 && tabs.browserLoadMoreRetryAfter == retryAfter,
            "tab return preserves sparse-page pause and automatic retry cooldown")
        tabs.prepareForBrowserEntry()
        tabs.enterBrowseSection(.personal)
        precondition(tabs.refreshes == 0 && tabs.navigations == 1, "fresh tab return does not request or reorder")
        clock = 1119.9
        tabs.prepareForBrowserEntry()
        precondition(tabs.refreshes == 0, "pagination must not extend first-page TTL")
        clock = 1120
        tabs.prepareForBrowserEntry()
        precondition(tabs.refreshes == 1, "personal TTL expires at 120 seconds")
        tabs.isLoadingMoreBrowserItems = true
        tabs.prepareForBrowserEntry()
        precondition(tabs.refreshes == 1, "entry cannot duplicate continuation")
        tabs.isLoadingMoreBrowserItems = false
        let holding = Task<Void, Never> { try? await Task.sleep(for: .seconds(30)) }
        tabs.browserFetchTask = holding
        tabs.prepareForBrowserEntry()
        precondition(tabs.refreshes == 1, "entry cannot duplicate in-flight first page")
        holding.cancel(); tabs.browserFetchTask = nil
        payload = page(1, [item("701", 20), item("702", 10)])
        let sameHead = try await cache.fetchPersonal(page: 1, generation: cache.bumpGeneration(), replacingLoadedItems: true)
        precondition(sameHead.items.map(\.publishedFileId) == ["701", "702", "703"] && cache.nextPage == 3)
        precondition(sameHead.observedSubscribedIDs == ["701", "702"], "cached tail is not new membership evidence")
        precondition(cache.isFresh(maxAge: 120))
        payload = [:]
        clock = 1300
        do { _ = try await cache.fetchPersonal(page: 1, generation: cache.bumpGeneration(), replacingLoadedItems: true); fatalError("bad refresh accepted") } catch {}
        precondition(!cache.isFresh(maxAge: 120) && cache.rawItems.count == 3, "failure preserves content without extending TTL")
        payload = page(1, [item("709", 10)])
        _ = try await cache.fetchPersonal(page: 1, generation: cache.bumpGeneration(), replacingLoadedItems: true)
        precondition(cache.rawItems.map(\.publishedFileId) == ["709"] && cache.nextPage == 2, "changed head retires tail")
        clock = 1299
        precondition(!cache.isFresh(maxAge: 120), "a future stamp cannot be fresh")
        clock = 1300
        tabs.enterBrowseSection(.discovery)
        tabs.prepareForBrowserEntry()
        precondition(tabs.refreshes == 1, "public feed has its own 300-second TTL")
        clock = 1330
        tabs.prepareForBrowserEntry()
        precondition(tabs.refreshes == 2)

        // Failed/loading new criteria replace any older successful tab snapshot.
        tabs.browserQuery = "new search"
        let savedOrder = SteamWorkshopSearchOrder(source: .featured, trendingWindow: .month)
        tabs.discoverySearchOrder = savedOrder
        tabs.browserContentMode = .scene
        tabs.browserState = .failed("offline")
        cache.resetFor(key: cache.makeKey(source: .featured, contentMode: .scene,
            filters: .none, search: "new search", window: .allTime, searchOrder: savedOrder))
        tabs.enterBrowseSection(.personal)
        tabs.enterBrowseSection(.discovery)
        precondition(tabs.browserQuery == "new search" && tabs.browserContentMode == .scene,
            "return after a failed new query preserves current controls")
        precondition(tabs.discoverySearchOrder == savedOrder, "restored controls keep the search sort and its trend window")
        precondition(tabs.navigations == 2, "failed snapshot restarts its own query")

        // Subscription writes preserve inactive personal criteria; account events discard private data.
        tabs.enterBrowseSection(.personal)
        tabs.browserContentMode = .scene; tabs.browserQuery = "my scene"
        tabs.personalSort = .name; tabs.browserState = .loaded
        cache.resetFor(key: cache.makePersonalKey(source: .mySubscriptions, accountSteamID: "a",
            contentMode: .scene, filters: .none, search: "my scene", window: .allTime, personalSort: .name))
        payload = page(1, [item("711", 10)])
        _ = try await cache.fetchPersonal(page: 1, generation: cache.bumpGeneration(), replacingLoadedItems: true)
        tabs.browserItems = [.init(id: "711")]
        tabs.enterBrowseSection(.discovery)
        tabs.reconcileSubscriptionWrite(itemID: "711", isSubscribed: false)
        tabs.enterBrowseSection(.personal)
        precondition(tabs.browserQuery == "my scene" && tabs.browserContentMode == .scene && tabs.personalSort == .name)
        precondition(!cache.isFresh(maxAge: 120), "inactive subscription write expires personal data")
        let beforeAuthorReturn = tabs.refreshes
        tabs.authorReturnContext = .init(destination: .personal, browse: .snapshot(tabs.makeDiscoveryBrowseSnapshot()))
        tabs.browseContext = authorContext
        cache.resetFor(key: authorKey)
        tabs.reconcileSubscriptionWrite(itemID: "712", isSubscribed: true)
        // Actual computed routing changes synchronously with browseContext in the App.
        tabs.returnToDiscoveryBrowse()
        precondition(tabs.refreshes == beforeAuthorReturn + 1 && tabs.browserQuery == "my scene",
            "author return refreshes expired personal content without losing controls")
        tabs.refresh()
        precondition(tabs.refreshes == beforeAuthorReturn + 2, "manual refresh bypasses TTL")
        tabs.authorReturnContext = .init(destination: .personal, browse: .snapshot(tabs.makeDiscoveryBrowseSnapshot()))
        tabs.browseContext = authorContext
        tabs.invalidatePersonalBrowseSnapshot(discard: true)
        guard case .query("my scene")? = tabs.authorReturnContext?.browse else {
            preconditionFailure("invalidating the personal rows keeps only the original query")
        }
        tabs.returnToDiscoveryBrowse(selectOrigin: false)
        precondition(tabs.authorReturnContext == nil && tabs.browserQuery == "my scene" && tabs.browserItems.isEmpty
            && tabs.refreshes == beforeAuthorReturn + 2, "silent Back restores the query without private rows or a request")
        precondition(tabs.retainedBrowseSections[.personal] == nil && cache.currentKey == nil && cache.rawItems.isEmpty,
            "account event clears current private tail even when the SteamID will be unchanged")
        payload = page(1, [item("711", 10)])
        cache.resetFor(key: key)
        _ = try await cache.fetchPersonal(page: 1, generation: cache.bumpGeneration(), replacingLoadedItems: true)
        precondition(cache.nextPage == 2 && cache.rawItems.count == 1, "same-account relogin starts without old tail")
        print("Section cache, TTL, failed criteria, membership invalidation and account boundaries PASS")

        var epoch: Int? = 1
        var writes = 0
        var reads = 0
        var remote = false
        var failRead = false
        var held: CheckedContinuation<Bool, Error>?
        var holdRead = false
        let subscriptions = SteamWorkshopSubscriptionStore(identity: { epoch }, read: { _ in
            reads += 1
            if holdRead { return try await withCheckedThrowingContinuation { held = $0 } }
            if failRead { throw URLError(.timedOut) }
            return remote
        }, write: { _, desired in
            writes += 1; remote = desired
            throw URLError(.timedOut) // server applied, response lost
        })
        func waitIdle(_ id: String) async {
            for _ in 0..<1000 {
                switch subscriptions.state(for: id) {
                case .loading, .writing, .reconciling: await Task.yield()
                default: return
                }
            }
            fatalError("store did not settle")
        }
        let firstAccountObservation = subscriptions.beginMembershipObservation()
        subscriptions.observeSubscribedIDs(["2"])
        precondition(subscriptions.state(for: "2") == .known(true), "current subscription page seeds membership")
        subscriptions.toggle("1")
        precondition(writes == 0 && reads == 0, "unknown cannot write")
        subscriptions.refresh("1"); await waitIdle("1")
        precondition(subscriptions.state(for: "1") == .known(false))
        subscriptions.toggle("1"); subscriptions.toggle("1"); await waitIdle("1")
        precondition(writes == 1 && reads == 2 && subscriptions.state(for: "1") == .known(true), "timeout readback, no duplicate write")
        failRead = true
        subscriptions.toggle("1"); await waitIdle("1")
        precondition(writes == 2)
        if case .unconfirmed = subscriptions.state(for: "1") {} else { fatalError("ambiguous result assumed known") }
        subscriptions.toggle("1"); precondition(writes == 2, "unconfirmed cannot repeat write")
        failRead = false; holdRead = true
        subscriptions.refresh("1")
        while held == nil { await Task.yield() }
        epoch = 2; subscriptions.synchronizeAccount()
        held?.resume(returning: true); held = nil
        for _ in 0..<20 { await Task.yield() }
        precondition(subscriptions.state(for: "1") == .unknown, "old account read cannot publish")
        precondition(subscriptions.state(for: "2") == .unknown, "page membership cannot cross accounts")
        subscriptions.observeSubscribedIDs(["2"], observation: firstAccountObservation)
        precondition(subscriptions.state(for: "2") == .unknown, "a prior account page cannot reseed membership")
        epoch = nil; subscriptions.refresh("1"); subscriptions.toggle("1")
        precondition(writes == 2 && subscriptions.state(for: "1") == .unknown)
        await client.stop(shutdownTimeout: 0)
        // Drive the actual shared/retired continuation owners over the real wire.
        for route in ["discovery", "author", "subscriptions", "favorites"] {
            let transport = QueryTransport()
            let live = SteamServiceClient(executablePath: "/fake", transportFactory: { _ in transport })
            let store = SteamKitBrowseStore(queryClient: SteamWorkshopQueryClient(client: live))
            let ui = Projection(store)
            ui.source = route == "subscriptions" ? .mySubscriptions : route == "favorites" ? .myFavorites : .featured
            ui.browseContext = route == "author" ? authorContext : .discovery
            let key: SteamKitBrowseStore.Key
            if route == "author" { key = store.makeAuthorKey(creatorSteamID: "76561198000000000") }
            else if ui.source.isPersonal { key = store.makePersonalKey(source: ui.source, accountSteamID: ui.steamAuth.steamId,
                contentMode: .all, filters: .none, search: "", window: .allTime, personalSort: .fileSize) }
            else { key = store.makeKey(source: .featured, contentMode: .all, filters: .none, search: "query",
                window: .allTime, searchOrder: .init()) }
            store.resetFor(key: key)
            let seed = store.bumpGeneration()
            var incoming = "101", ready = true, empty = false, requestedPage = 1, hasMore = true
            transport.respond = { request in
                let cmd = request["command"] as? String
                let data = request["payload"] as? [String: Any]
                if let page = data?["page"] as? Int { requestedPage = page }
                if !ready { return ["broken": true] }
                if cmd == "listFavorites" { return ["ids": [incoming], "total": 20, "hasMore": hasMore, "page": requestedPage] }
                if cmd == "queryDetails" { return ["page": 0, "items": [item(incoming, 10)], "total": 1, "hasMore": false, "wrongAppDropped": 0] }
                return ["page": requestedPage, "items": empty ? [] : [item(incoming, 10)], "total": 20,
                        "hasMore": hasMore, "wrongAppDropped": 0]
            }
            if ui.source.isPersonal { _ = try await store.fetchPersonal(page: 1, generation: seed, replacingLoadedItems: true) }
            else { _ = try await store.fetch(page: 1, generation: seed) }
            ui.browserItems = [.init(id: "101")]; ui.hasMoreBrowserItems = true
            func waitPage() async {
                for _ in 0..<30_000 {
                    if !ui.isLoadingMoreBrowserItems { return }
                    await Task.yield()
                }
                fatalError("page did not settle: " + route)
            }
            let oldSends = transport.sends
            ui.isRefreshingBrowserFeed = true
            ui.loadMoreBrowserItemsIfNeeded()
            precondition(transport.sends == oldSends && store.generation == seed && !ui.isLoadingMoreBrowserItems)
            ui.isRefreshingBrowserFeed = false
            incoming = "102"
            ui.loadMoreBrowserItemsIfNeeded()
            ui.loadMoreBrowserItemsIfNeeded()
            await waitPage()
            precondition(requestedPage == 2 && store.nextPage == 3 && ui.browserItems.map(\.id) == ["101", "102"])
            precondition(ui.steamSubscriptions.state(for: "102") == (route == "subscriptions" ? .known(true) : .unknown))
            ready = false
            ui.loadMoreBrowserItemsIfNeeded()
            await waitPage()
            precondition(store.nextPage == 3 && ui.hasMoreBrowserItems && ui.browserLoadMoreFailureMessage == "Load Failed · Retry")
            precondition(ui.browserItems.map(\.id) == ["101", "102"] && ui.browserLoadMoreRetryAfter > Date())
            // Retry resets the existing error cooldown; the same page is retried, not skipped.
            ready = true
            incoming = "102"; empty = true
            ui.retryLoadingMoreBrowserItems()
            await waitPage()
            for _ in 0..<2 { ui.loadMoreBrowserItemsIfNeeded(); await waitPage() }
            precondition(store.nextPage == 6 && ui.consecutiveEmptyLoadMorePages == 3 && ui.browserLoadMoreFailureMessage != nil)
            let stopped = store.generation
            ui.loadMoreBrowserItemsIfNeeded()
            precondition(store.generation == stopped)
            ui.consecutiveEmptyLoadMorePages = 0
            incoming = "103"; empty = false
            transport.holdsResponses = true
            ui.loadMoreBrowserItemsIfNeeded()
            for _ in 0..<30_000 where transport.deferredResponses.isEmpty { await Task.yield() }
            precondition(!transport.deferredResponses.isEmpty)
            ui.navigationVersion += 1; store.clear(); store.resetFor(key: key); ui.isLoadingMoreBrowserItems = false
            ui.browserItems = [.init(id: "999")]
            transport.holdsResponses = false
            transport.flushResponses()
            for _ in 0..<200 { await Task.yield() }
            precondition(store.rawItems.isEmpty && ui.browserItems.map(\.id) == ["999"])
            precondition(ui.steamSubscriptions.state(for: "103") == .unknown)
            print("PAGINATION PASS: " + route)
        }

        // The first page and refresh enter through the same driver as real UI demand.
        for route in ["discovery", "author", "subscriptions", "favorites", "strict-id"] {
            let transport = QueryTransport()
            let live = SteamServiceClient(executablePath: "/fake", transportFactory: { _ in transport })
            let store = SteamKitBrowseStore(queryClient: SteamWorkshopQueryClient(client: live))
            let ui = Projection(store)
            ui.source = route == "favorites" ? .myFavorites :
                ["subscriptions", "author", "strict-id"].contains(route) ? .mySubscriptions : .featured
            ui.browseContext = route == "author" ? authorContext : .discovery
            let strictQuery = "https://steamcommunity.com/sharedfiles/filedetails/?id=000101000"
            ui.browserQuery = ["author", "strict-id"].contains(route) ? strictQuery : ""
            ui.steamAuth.isOnline = !["author", "strict-id"].contains(route)
            ui.drivesRequests = true
            let expected: [String: [String]] = [
                "discovery": ["queryBrowse"], "author": ["queryAuthor"], "subscriptions": ["listSubscriptions"],
                "favorites": ["listFavorites", "queryDetails"], "strict-id": ["queryDetails"]
            ]
            var incoming = "101000", ready = true, more = route != "strict-id"
            transport.respond = { request in
                let cmd = request["command"] as? String
                let data = request["payload"] as? [String: Any]
                if cmd == "shutdown" { return [:] }
                if !ready { return ["broken": true] }
                if cmd == "listFavorites" { return ["ids": [incoming], "total": 90, "hasMore": more, "page": data?["page"] as! Int] }
                if cmd == "queryDetails" { return ["page": 0, "items": [item(incoming, 10)], "total": 1, "hasMore": false, "wrongAppDropped": 0] }
                return ["page": data?["page"] as! Int, "items": [item(incoming, 10)], "total": 90, "hasMore": more, "wrongAppDropped": 0]
            }
            ui.browserState = .idle
            ui.prepareForBrowserEntry()
            precondition(ui.browserState == .loading && ui.browserItems.isEmpty && ui.isRefreshingBrowserFeed)
            await ui.browserFetchTask?.value
            precondition(ui.browserState == .loaded && ui.browserItems.map(\.id) == ["101000"] && !ui.isRefreshingBrowserFeed)
            precondition(!ui.browsingNeedsSignIn && ui.hasMoreBrowserItems == more)
            precondition(ui.steamSubscriptions.state(for: "101000") == (route == "subscriptions" ? .known(true) : .unknown))
            precondition(transport.requests.compactMap { $0["command"] as? String } == expected[route])
            if route == "strict-id" { precondition(ui.currentWorkshopItemID == "101000") }
            if route == "author" { precondition(ui.currentWorkshopItemID == nil && ui.statusMessage.contains("only to loaded items")) }
            if more {
                incoming = "102000"
                ui.loadMoreBrowserItemsIfNeeded()
                for _ in 0..<30_000 where ui.isLoadingMoreBrowserItems { await Task.yield() }
                precondition(store.nextPage == 3 && ui.browserItems.map(\.id) == ["101000", "102000"])
            }
            incoming = "101000"; ready = false
            ui.refresh()
            precondition(ui.browserState == .loaded && ui.isRefreshingBrowserFeed && ui.browserItems.count == (more ? 2 : 1))
            await ui.browserFetchTask?.value
            precondition(ui.browserState == .loaded && ui.browserItems.count == (more ? 2 : 1)
                && ui.statusMessage == "Loading failed. Try again later." && !ui.isRefreshingBrowserFeed)
            ready = true
            ui.refresh()
            await ui.browserFetchTask?.value
            precondition(ui.browserItems.count == (more ? 2 : 1), "unchanged first page preserves existing tail")
            if route == "subscriptions" {
                _ = store.removeSubscribedItem("101000")
                _ = store.removeSubscribedItem("101000")
                precondition(store.nextPage == 1)
                incoming = "103000"
                ui.loadMoreBrowserItemsIfNeeded()
                for _ in 0..<30_000 where ui.isLoadingMoreBrowserItems { await Task.yield() }
                precondition(ui.browserItems.map(\.id) == ["102000", "103000"], "replaying page 1 must not discard surviving rows")
            }
            if route == "subscriptions" || route == "discovery" {
                incoming = "103099"
                ui.refresh()
                await ui.browserFetchTask?.value
                precondition(store.nextPage == 2 && ui.browserItems.map(\.id) == ["103099"],
                    "a changed first page retires obsolete cached pages")
                // Current navigation and store generation can retire an old
                // response even if its transport does not cancel.
                incoming = "104000"; transport.holdsResponses = true
                ui.refresh()
                let stale = ui.browserFetchTask
                for _ in 0..<30_000 where transport.deferredResponses.isEmpty { await Task.yield() }
                precondition(!transport.deferredResponses.isEmpty)
                ui.navigationVersion += 1
                store.clear()
                ui.browserItems = [.init(id: "new")]
                transport.holdsResponses = false
                transport.flushResponses()
                await stale?.value
                precondition(store.rawItems.isEmpty && ui.browserItems.map(\.id) == ["new"])
                precondition(ui.steamSubscriptions.state(for: "104000") == .unknown)
            }
            await live.stop(shutdownTimeout: 0)
            print("INITIAL PASS: " + route)
        }

        do {
            let transport = QueryTransport()
            let live = SteamServiceClient(executablePath: "/fake", transportFactory: { _ in transport })
            let store = SteamKitBrowseStore(queryClient: SteamWorkshopQueryClient(client: live))
            let ui = Projection(store)
            ui.drivesRequests = true
            ui.steamAuth.isOnline = false; ui.source = .mySubscriptions
            ui.browserItems = [.init(id: "retired")]
            ui.prepareForBrowserEntry()
            precondition(transport.sends == 0 && store.currentKey == nil && ui.browserItems.isEmpty
                && ui.browserState == .loaded && ui.browsingNeedsSignIn && !ui.hasMoreBrowserItems)
            ui.browseContext = .authorWorkshop(authorName: "Vanity",
                workshopURL: URL(string: "https://steamcommunity.com/id/vanity/myworkshopfiles/")!)
            ui.refresh()
            precondition(transport.sends == 0 && ui.browserState == .failed("Author ID unavailable")
                && !ui.isRefreshingBrowserFeed && !ui.hasMoreBrowserItems)
            // A remote failure before any page is loaded is actionable, not an
            // empty successful list or an authentication prompt.
            ui.steamAuth.isOnline = true; ui.browseContext = .discovery; ui.source = .featured
            ui.fetchBrowserItems()
            await ui.browserFetchTask?.value
            if case .failed = ui.browserState {} else { fatalError("initial failed response not surfaced") }
            precondition(ui.browserItems.isEmpty && !ui.isRefreshingBrowserFeed && store.nextPage == 1)
            await live.stop(shutdownTimeout: 0)
            print("INITIAL PASS: no-login, bad author and failed initial response")
        }

        print("Strict queries, loaded-page projection, subscription timeout/account isolation PASS")
    }
}
