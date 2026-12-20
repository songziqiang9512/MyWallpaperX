//
//  SteamWorkshopService+DownloadFiltering.swift
//  MyWallpaperX
//

import Foundation

extension SteamWorkshopService {
    /// Source facts for the unified downloads page; other pages keep the full
    /// catalog. A brand-new task stays in the queue popover, while a retry with
    /// failure history for the supplied account keeps its original card.
    /// Published account inputs are explicit so willSet cannot consult the
    /// previous account. Missing/empty identity never borrows the live getter.
    func excludedDownloadReferences(
        in records: [SteamWorkshopDownloadRecord],
        accountSteamID: String?
    ) -> Set<WallpaperReference> {
        var excluded: Set<WallpaperReference> = []
        var failedHistoryItemIDs: Set<String>?
        for index in records.indices {
            let reference = WallpaperReference(provider: .steamWorkshop, sourceID: records[index].id)
            if let intentAccount = records[index].intentAccountSteamID,
               accountSteamID != intentAccount || accountSteamID?.isEmpty != false {
                excluded.insert(reference)
                continue
            }
            switch records[index].status {
            case .ready, .failed:
                break
            case .queued, .downloading:
                guard let accountSteamID, !accountSteamID.isEmpty,
                      hasFailedDownloadHistory(itemID: records[index].id, accountSteamId: accountSteamID,
                                               failedItemIDs: &failedHistoryItemIDs) else {
                    excluded.insert(reference)
                    continue
                }
            }
        }
        return excluded
    }

    /// 把现役账号的持久失败意图与失败后的重试任务合并进记录列表。
    /// - 失败事实的持久 owner 是 JobStore（jobs/history 落盘）：`downloads` 里的
    ///   瞬态失败记录会被下一次库扫描整表替换，重启后的可见性由 JobStore 决定，
    ///   不由任何临时 UI 状态决定。
    /// - 只为 `downloads` 中不存在的 item 合成记录：ready 卡不被失败覆盖，
    ///   也不产生同 item 两张卡；进行中的瞬态卡（含进度）原样保留。
    /// - 合成结果写回 `downloads`（由 refreshDownloadIntentProjection 值相等守卫执行），
    ///   删除/详情因此走同一条 record 路径（含既有的 discardFailedDownload
    ///   「仅移除意图、不删文件」语义）。
    func downloadsWithFailedIntents(from records: [SteamWorkshopDownloadRecord]) -> [SteamWorkshopDownloadRecord] {
        // Published/legacy source rows have no provenance tag and are account
        // independent. A committed job retains its transient card until its saving
        // snapshot hands off to the installed record.
        let account = currentSteamDownloadAccount
        let jobs = downloadJobStore.jobs
        let admittedItemIDs = Set(jobs.lazy.filter {
            guard $0.accountSteamId == account, $0.state != .cancelled else { return false }
            if $0.state != .completed { return true }
            let progress = self.downloadProgressStore.snapshot(for: $0.workshopItemId)
            return progress?.jobKey == "\($0.id)-\($0.attempt)" && progress?.phase == .saving
        }.map(\.workshopItemId))
        // 只跟踪待补任务；首次遇到过期意图前复用原数组，避免每次刷新复制全部已下载卡片。
        var pending = admittedItemIDs
        var retained: [SteamWorkshopDownloadRecord]?
        for index in records.indices {
            if let owner = records[index].intentAccountSteamID,
               owner != account || !admittedItemIDs.contains(records[index].id) {
                if retained == nil { retained = Array(records[..<index]) }
                continue
            }
            retained?.append(records[index])
            if !pending.isEmpty { pending.remove(records[index].id) }
        }
        let sourceRecords = retained ?? records
        guard let account, !pending.isEmpty else { return sourceRecords }
        // 未命中失败历史的重试不能遮住同 ID 的后续失败记录，实际合成卡片后才移出待补集合。
        var synthesized: [SteamWorkshopDownloadRecord] = []
        var failedHistoryItemIDs: Set<String>?
        for job in jobs {
            guard job.accountSteamId == account,
                  pending.contains(job.workshopItemId) else { continue }
            let status: SteamWorkshopDownloadRecord.Status
            var sizeText = ""
            switch job.state {
            case .failed:
                status = .failed(job.failureMessage ?? String(localized: "Download Failed"))
            case .queued, .running, .staged, .committing:
                // A retry continues the earlier failed card. A brand-new task does not create one here.
                guard hasFailedDownloadHistory(itemID: job.workshopItemId, accountSteamId: account,
                                               failedItemIDs: &failedHistoryItemIDs) else { continue }
                status = job.state == .queued ? .queued : .downloading
                if job.state == .queued { sizeText = String(localized: "Waiting to Download") }
            case .cancelled, .completed:
                continue
            }
            synthesized.append(.transientIntent(id: job.workshopItemId, title: job.title, status: status,
                account: job.accountSteamId, folderURL: libraryRootURL, updatedAt: job.updatedAt,
                sizeText: sizeText, browserItem: nil))
            pending.remove(job.workshopItemId)
        }
        guard synthesized.isEmpty == false else { return sourceRecords }
        // A published library is normally already ordered. Sort only the
        // new intent rows, then merge with existing rows first on ties.
        // Tiny, heavily interleaved batches and legacy or unordered inputs
        // keep the original stable sort below.
        func hasMergeOrder() -> Bool {
            var previous = Double.infinity
            for index in sourceRecords.indices {
                let timestamp = sourceRecords[index].updatedAt.timeIntervalSinceReferenceDate
                guard timestamp.isFinite, timestamp <= previous else { return false }
                previous = timestamp
            }
            return true
        }
        if (sourceRecords.count >= 128 || synthesized.count < 8),
           synthesized.allSatisfy({ $0.updatedAt.timeIntervalSinceReferenceDate.isFinite }), hasMergeOrder() {
            let incoming = synthesized.indices.sorted { synthesized[$0].updatedAt > synthesized[$1].updatedAt }
            var result: [SteamWorkshopDownloadRecord] = []
            result.reserveCapacity(sourceRecords.count + synthesized.count)
            var start = 0
            for position in incoming {
                let insertion = synthesized[position]
                var end = start, upper = sourceRecords.endIndex
                // Begin the next search at the previous insertion. Equal
                // timestamps remain with the previously published rows.
                while end < upper {
                    let middle = end + (upper - end) / 2
                    if insertion.updatedAt > sourceRecords[middle].updatedAt { upper = middle }
                    else { end = middle + 1 }
                }
                result.append(contentsOf: sourceRecords[start..<end])
                result.append(insertion)
                start = end
            }
            result.append(contentsOf: sourceRecords[start...])
            return result
        }
        // 按原先“已有记录在前、新卡在后”的顺序稳定排序，仅移动索引，最后再取完整记录。
        let pivot = sourceRecords.count
        func timestamp(_ index: Int) -> Date {
            index < pivot ? sourceRecords[index].updatedAt : synthesized[index - pivot].updatedAt
        }
        return (0..<(pivot + synthesized.count)).sorted { timestamp($0) > timestamp($1) }.map {
            $0 < pivot ? sourceRecords[$0] : synthesized[$0 - pivot]
        }
    }

    /// 现役下载账号（合成与历史判定的账号隔离边界：跨账号不接管旧失败意图）。
    var currentSteamDownloadAccount: String? {
        guard let account = steamAuth.steamId, account.isEmpty == false else { return nil }
        return account
    }

    /// 调用方在一次同步投影内复用当前账号的失败集合；首次遇到重试才读取历史。
    func hasFailedDownloadHistory(
        itemID: String, accountSteamId account: String? = nil, failedItemIDs: inout Set<String>?
    ) -> Bool {
        guard let account = account ?? currentSteamDownloadAccount else { return false }
        if let failedItemIDs { return failedItemIDs.contains(itemID) }
        let itemIDs = Set(downloadJobStore.history.lazy.filter {
            $0.accountSteamId == account && $0.outcome == .failed
        }.map(\.workshopItemId))
        failedItemIDs = itemIDs
        return itemIDs.contains(itemID)
    }


    /// 现役账号下该 item 失败意图的失败摘要（无失败意图或无摘要返回 nil）。
    func failedDownloadIntentMessage(for itemID: String) -> String? {
        guard let account = currentSteamDownloadAccount else { return nil }
        return downloadJobStore.failedJob(forWorkshopItemId: itemID, accountSteamId: account)?.failureMessage
    }

    func clearFilters() {
        guard !facetFilters.isEmpty || !browserContentMode.isAll else { return }
        let wasSuppressed = suppressAutomaticBrowseNavigation
        suppressAutomaticBrowseNavigation = true
        browserContentMode = .all
        facetFilters = .none
        suppressAutomaticBrowseNavigation = wasSuppressed
        if !wasSuppressed { navigateToBrowse() }
    }
}
