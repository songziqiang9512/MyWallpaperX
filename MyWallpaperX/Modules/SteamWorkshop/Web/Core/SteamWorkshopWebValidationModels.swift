import Foundation


nonisolated enum SteamWorkshopWebDependencyStatus: Equatable, Codable {
    case none
    case available(itemID: String)
    case missing(itemID: String)
}
