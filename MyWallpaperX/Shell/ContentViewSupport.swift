import Foundation

extension Notification.Name {
    /// Steam 创意工坊 Scene 下载入库完成，由装配层触发 daemon 预热（best-effort）
    static let steamWorkshopSceneDownloadCompleted = Notification.Name("SteamWorkshopSceneDownloadCompleted")
    /// Steam 创意工坊浏览上下文变化通知，用于同步作者工坊返回态与筛选控件状态
    static let steamWorkshopBrowseContextDidChange = Notification.Name("SteamWorkshopBrowseContextDidChange")
}
