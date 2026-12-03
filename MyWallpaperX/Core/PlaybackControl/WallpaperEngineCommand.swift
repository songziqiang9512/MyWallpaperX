import Foundation

/// A SceneTexture selection stays a coarse control-plane value. The bookmark
/// lets the sandboxed child resolve the same user-selected file access; the
/// URL is the stable fallback for app-owned and Downloads content.
nonisolated struct ScenePlaybackTextureReference: Equatable, Sendable {
    let url: URL
    let bookmarkData: Data?
}

nonisolated struct ScenePlaybackTextureUpdate: Equatable, Sendable {
    let references: [String: ScenePlaybackTextureReference]
    let resetKeys: Set<String>
    let values: [String: SceneUserPropertyValue]
    let revision: UInt64
    let recordID: String

    var keys: Set<String> { Set(references.keys).union(resetKeys) }

    var isValid: Bool {
        keys.count == 1 && Set(references.keys).isDisjoint(with: resetKeys)
            && Set(values.keys) == keys && revision > 0 && !recordID.isEmpty
            && keys.allSatisfy { !$0.isEmpty }
            && values.values.allSatisfy { $0.stringValue != nil }
    }
}

nonisolated enum ScenePlaybackTextureUpdateOutcome: Equatable, Sendable {
    case applied
    case failed(String)
    case superseded
    case unavailable
}

nonisolated struct ScenePlaybackPresentation: Codable, Equatable, Sendable {
    enum Alignment: String, Codable, CaseIterable, Sendable {
        case system, cover, fit, stretch, center, free
    }

    var alignment: Alignment = .system
    var position = 50
    var zoom = 100
    var listensToAudio = true
    var horizontalPosition = 50
    var verticalPosition = 50
    var flippedHorizontally = false
    var allowsMouseParallax = true
    var volume = 100
    var rate = 100
    var freeBackdropRGB: UInt32? = nil

    var isValid: Bool {
        (0...100).contains(position) && (50...200).contains(zoom) && (0...100).contains(volume)
            && (0...100).contains(horizontalPosition) && (0...100).contains(verticalPosition)
            && (10...200).contains(rate)
            && (freeBackdropRGB.map { $0 <= 0xFF_FF_FF } ?? true)
    }

    func resolvedAlignment(systemFit: Bool) -> Alignment {
        alignment == .system ? (systemFit ? .fit : .cover) : alignment
    }

    func fitsCanvas(systemFit: Bool) -> Bool {
        resolvedAlignment(systemFit: systemFit) == .fit
    }
}

extension ScenePlaybackPresentation {
    nonisolated init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        alignment = try values.decode(Alignment.self, forKey: .alignment)
        position = try values.decode(Int.self, forKey: .position)
        zoom = try values.decode(Int.self, forKey: .zoom)
        listensToAudio = try values.decode(Bool.self, forKey: .listensToAudio)
        horizontalPosition = try values.decodeIfPresent(Int.self, forKey: .horizontalPosition) ?? 50
        verticalPosition = try values.decodeIfPresent(Int.self, forKey: .verticalPosition) ?? 50
        flippedHorizontally = try values.decodeIfPresent(Bool.self, forKey: .flippedHorizontally) ?? false
        allowsMouseParallax = try values.decodeIfPresent(Bool.self, forKey: .allowsMouseParallax) ?? true
        volume = try values.decodeIfPresent(Int.self, forKey: .volume) ?? 100
        rate = try values.decodeIfPresent(Int.self, forKey: .rate) ?? 100
        freeBackdropRGB = try values.decodeIfPresent(UInt32.self, forKey: .freeBackdropRGB)
    }
}

nonisolated struct ScenePlaybackLoadRequest: Equatable, Sendable {
    let rootURL: URL
    var propertyOverrides: [String: SceneUserPropertyValue]
    var userPropertyTextures: [String: ScenePlaybackTextureReference]
    let recordID: String?
    var source: ScenePlaybackSource? = nil
    var requiredUserTextureKeys: Set<String> = []
    var userShortcuts: ScenePlaybackShortcutConfiguration = .empty
    var presentation = ScenePlaybackPresentation()
}

/// 粗粒度壁纸引擎命令：UI 与控制面只发命令，不直触引擎内部。
/// 该枚举是 Scene daemon IPC 合同（engine-refactor-program.md M5.4）
/// 的应用层草案；新增命令时必须同时补齐两个引擎处理端的语义映射。
enum WallpaperEngineCommand: Equatable, Sendable {
    /// 加载 Scene 壁纸；typed 属性在 App 持久化权威与 daemon 间保真。
    case loadScene(ScenePlaybackLoadRequest)
    /// 属性热更新：不重启当前壁纸，由运行时 value-only 路径消费。
    case setProperty(
        [String: SceneUserPropertyValue],
        revision: UInt64,
        recordID: String
    )
    case cancelSceneLaunch(recordID: String)
    /// 性能预算档：60 = standard，30 = efficient。
    case setAnimationFrameRate(AnimationFrameRate)
    case setSceneRenderQuality(SceneRenderQuality)
    /// nil restores the Web host's per-display suggestion.
    case setWebFrameRateSuggestion(Int?)
    /// 主音量百分比（0...100）。由各引擎把同一用户意图投影到自身播放层。
    case setVolume(Float)
    case setMuted(Bool)
    /// Effective shared state, after manual intent and system policy are combined.
    case setPlaybackPaused(Bool)
    case pause
    case resume
    /// 选中层"下一张壁纸"；由当前选中权威消费，非引擎内部语义。
    /// E2a-5: 选择层导航意图已由 UI 直接发给 WallpaperManager；命令通道
    /// 不再消费该 case（保留枚举形状以稳定 IPC 合同，两个处理端均返回
    /// false）。
    case switchNext
    /// 停止当前引擎播放（不退出 App）。
    case stop
}

/// 跨引擎静音意图（M0.2）。这是静音的公共权威：引擎各自决定
/// 如何实现静音（video=音量归零/恢复；scene=Sound 层 0 增益），
/// UI 图标、设置面板与音量滑杆 0 边界同步只读本状态/经命令写入。
final class PlaybackMuteState {
    static let shared = PlaybackMuteState()

    static let persistenceKey = "PlaybackMuteState"

    private let defaults: UserDefaults
    private(set) var isMuted: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isMuted = defaults.object(forKey: Self.persistenceKey) as? Bool ?? false
    }

    /// 写入静音意图；状态变化时广播，供各引擎与 UI 即时消费。
    func setMuted(_ muted: Bool) {
        let didChange = isMuted != muted
        isMuted = muted
        defaults.set(muted, forKey: Self.persistenceKey)
        guard didChange else { return }
        NotificationCenter.default.post(
            name: .playbackMuteStateDidChange, object: nil
        )
    }
}

/// 跨引擎主音量公共权威。值为 0...1 的归一化增益，避免 Video/Web
/// 的百分比设置与 Scene 的 AVPlayer 音量在命令边界发生二次解释。
final class PlaybackVolumeState {
    static let shared = PlaybackVolumeState()

    private(set) var normalizedVolume: Float = 0.5

    func setNormalizedVolume(_ volume: Float) {
        let clamped = volume.isFinite ? min(max(volume, 0), 1) : normalizedVolume
        guard normalizedVolume.bitPattern != clamped.bitPattern else { return }
        normalizedVolume = clamped
    }
}

extension Notification.Name {
    static let playbackMuteStateDidChange = Notification.Name(
        "playbackMuteStateDidChange"
    )
}
