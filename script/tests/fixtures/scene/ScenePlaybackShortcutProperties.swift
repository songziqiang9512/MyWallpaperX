import Foundation

/// Seeded checks for the scene playback shortcut reference contract. File URLs
/// without a bookmark and web URLs carrying credentials must never be valid.
@main struct ScenePlaybackShortcutProperties {
    static func main() {
        var random = ShortcutSeededRandom(seed: 0x5EED_2031)
        var fileValidity = 0
        var webValidity = 0
        var displayNames = 0
        var configValidity = 0
        var decodeBreaks = 0
        for _ in 0..<400 {
            let fileName = "file-\(random.int(20)).png"
            let fileURL = URL(fileURLWithPath: "/tmp/\(fileName)")
            let bookmark: Data? = random.int(2) == 0 ? Data([1, 2, 3]) : nil
            let fileReference = ScenePlaybackShortcutReference(kind: .file, url: fileURL, bookmarkData: bookmark)
            let expectedFile = !fileURL.path.isEmpty && bookmark != nil
            if fileReference.isValid != expectedFile { fileValidity += 1 }
            if fileReference.displayName != fileName { displayNames += 1 }

            var components = URLComponents()
            components.scheme = ["http", "https", "ftp"][random.int(3)]
            components.host = random.int(4) == 0 ? "" : "example.com"
            let carriesCredentials = random.int(4) == 0
            if carriesCredentials {
                components.user = "user"
                components.password = "pass"
            }
            let webURL = components.url ?? URL(string: "about:blank")!
            let webReference = ScenePlaybackShortcutReference(kind: .webURL, url: webURL, bookmarkData: nil)
            let schemeOK = ["http", "https"].contains(webReference.url.scheme?.lowercased() ?? "")
            let hostOK = webReference.url.host?.isEmpty == false
            let expectedWeb = schemeOK && hostOK && webURL.user == nil && webURL.password == nil
            if webReference.isValid != expectedWeb { webValidity += 1 }
            if webReference.displayName != webURL.absoluteString { displayNames += 1 }

            let revision = UInt64(random.int(3))
            let references: [String: ScenePlaybackShortcutReference] = random.int(3) == 0
                ? [:] : ["slot": fileReference]
            let configuration = ScenePlaybackShortcutConfiguration(revision: revision, references: references)
            let expectedConfiguration = (references.isEmpty || revision > 0)
                && references.allSatisfy { !$0.key.isEmpty && $0.value.isValid }
            if configuration.isValid != expectedConfiguration { configValidity += 1 }

            let encoded = try! JSONEncoder().encode(webReference)
            if (try? JSONDecoder().decode(ScenePlaybackShortcutReference.self, from: encoded)) != webReference {
                decodeBreaks += 1
            }
        }
        let emptyKey = ScenePlaybackShortcutConfiguration(
            revision: 1,
            references: ["": ScenePlaybackShortcutReference(kind: .file, url: URL(fileURLWithPath: "/tmp/x.png"), bookmarkData: Data([1]))]
        )
        let checks = [
            "shortcutFileNeedsBookmarkAndPath": fileValidity == 0,
            "shortcutWebNeedsHTTPHostAndNoCredentials": webValidity == 0,
            "shortcutDisplayNameFollowsKind": displayNames == 0,
            "shortcutConfigurationRequiresRevisionAndKeys": configValidity == 0 && !emptyKey.isValid,
            "shortcutReferenceRoundTripsCodable": decodeBreaks == 0,
        ]
        print(String(data: try! JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }
}

private struct ShortcutSeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func int(_ bound: Int) -> Int {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        value ^= value >> 31
        return Int(value % UInt64(bound))
    }
}
