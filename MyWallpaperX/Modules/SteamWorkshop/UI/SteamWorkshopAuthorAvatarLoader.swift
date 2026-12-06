import AppKit

/// Small, reusable avatar image cache for Steam public profile images.
enum SteamWorkshopAuthorAvatarLoader {
    private static let cache = NSCache<NSURL, NSImage>()

    static func cached(_ url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    static func load(_ url: URL) async -> NSImage? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, response) = try? await URLSession.shared.data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200,
            let image = NSImage(data: data), image.isValid
        else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}
