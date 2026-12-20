import Foundation

/// Scene and Web share the App's media producer. Keep the original defaults key.
enum SceneMediaSourcePreference {
    static let key = "sceneMediaInfoEnabled"
    static let changed = Notification.Name("com.mywallpaperx.sceneMediaPlayerSourceChanged")

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: key)
        UserDefaults.standard.synchronize()
        notifyChange()
    }

    static func notifyChange() {
        DistributedNotificationCenter.default().postNotificationName(
            changed, object: nil, userInfo: nil, deliverImmediately: true
        )
    }

    /// Called only on process startup or a source/authorization notification.
    static func refresh() {
        UserDefaults.standard.synchronize()
    }
}
