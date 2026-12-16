import Foundation
import AppKit
import AVFoundation
import CoreGraphics
import QuartzCore

final class WallpaperDaemon: NSObject {
    final class HostContentView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }
    }

    enum Slot: CaseIterable {
        case primary
        case secondary

        var other: Slot { self == .primary ? .secondary : .primary }
    }

    struct VideoReadiness {
        enum Stage { case item, frame }

        let stage: Stage
        let timeout: DispatchWorkItem
        var observation: NSKeyValueObservation?
    }

    struct VideoMedia {
        let path: String
        let requestID: Int?
        let cohortID: UUID?
    }

    final class VideoSlot {
        struct EndObservation {
            let token: NSObjectProtocol
            let reportsEnd: Bool
        }

        let player: AVQueuePlayer
        let layer: AVPlayerLayer
        var looper: AVPlayerLooper?
        var endObservation: EndObservation?

        init(player: AVQueuePlayer) {
            self.player = player
            layer = AVPlayerLayer(player: player)
        }

        func clearLooper() {
            looper?.disableLooping()
            looper = nil
        }

        func clearEndObservation() {
            if let observation = endObservation {
                endObservation = nil
                NotificationCenter.default.removeObserver(observation.token)
            }
        }
    }

    struct VideoCancellationIdentity {
        let requestID: Int?
        let cohortID: UUID?
        let preparationGeneration: UInt64?
        let activationID: UUID?
    }

    struct VideoPreparation {
        let token: Int
        let media: VideoMedia
        let incomingSlot: Slot
        var previousFillMode: String
        var targetFrame: CGRect = .zero
        var isPrepared = false
        var isCommitted = false
        var transitionComplete = false
        var activationID: UUID? = nil
        var targetScreenFrame: CGRect? = nil
        var visibilityConfirmed = false
    }

    let displayID: CGDirectDisplayID
    var videoScreenLayout: (frame: CGRect, visibleFrame: CGRect)
    let window: NSWindow
    let fallbackLayer: CALayer
    private let primary, secondary: VideoSlot
    let spectrumContainerLayer: CALayer

    var videoPreparation: VideoPreparation?
    var videoReadiness: VideoReadiness? {
        didSet {
            if let previous = oldValue?.timeout, previous !== videoReadiness?.timeout { previous.cancel() }
        }
    }
    var retainedVideo: VideoMedia?
    var currentVideo: VideoMedia? {
        if let preparation = videoPreparation, preparation.incomingSlot == activeSlot { return preparation.media }
        return retainedVideo
    }
    var activeSlot: Slot = .primary
    var inactiveSlot: Slot { activeSlot.other }
    var activePlayer: AVQueuePlayer { videoSlot(activeSlot).player }
    var inactivePlayer: AVQueuePlayer { videoSlot(inactiveSlot).player }
    var activeLayer: AVPlayerLayer { videoSlot(activeSlot).layer }
    var inactiveLayer: AVPlayerLayer { videoSlot(inactiveSlot).layer }

    func videoSlot(_ slot: Slot) -> VideoSlot { slot == .primary ? primary : secondary }

    var switchToken: Int = 0
    var activationVisibilityWorkItem: DispatchWorkItem?
    var activationVisibilityDeadline: DispatchWorkItem?
    var outputActivityAllowed = true
    // Nil fields preserve the legacy untyped cancellation acknowledgement.
    var lastVideoCancellation = VideoCancellationIdentity(requestID: nil, cohortID: nil,
        preparationGeneration: nil, activationID: nil)
    var currentVolume: Float = 0.5
    var audioTrackMutedByVolume: (item: AVPlayerItem, track: AVPlayerItemTrack)?
    var playbackRate: Float = 1.0
    var paused = false
    var currentFillMode: String = "填充屏幕"
    let crossfadeDuration: TimeInterval = 0.25
    var spectrumBarCount = 28
    var spectrumOffsetX: CGFloat = 0
    var spectrumOffsetY: CGFloat = 0
    var spectrumPeakCapsEnabled = true
    var spectrumBaseColor = NSColor(calibratedRed: 0.96, green: 0.98, blue: 1.0, alpha: 1.0)
    var spectrumShadowColor = NSColor(calibratedRed: 0.96, green: 0.98, blue: 1.0, alpha: 0.65)
    var spectrumColumns: [SpectrumColumn] = []
    var spectrumEnabled = false
    var spectrumLevels: [Float] = Array(repeating: 0, count: 28)
    var lastSpectrumPresentationAt: CFTimeInterval = 0

    init?(displayID: CGDirectDisplayID) {
        guard let screen = WallpaperDaemon.screen(for: displayID) else {
            daemonLog("screen not found for display \(displayID)")
            return nil
        }

        self.displayID = displayID
        self.videoScreenLayout = (screen.frame, screen.visibleFrame)
        let primaryPlayer = WallpaperDaemon.makeQueuePlayer()
        let secondaryPlayer = WallpaperDaemon.makeQueuePlayer()

        self.window = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        window.level = NSWindow.Level(rawValue: WallpaperDaemon.desktopWindowLevel.rawValue - 2)
        window.backgroundColor = .black
        window.ignoresMouseEvents = true
        window.acceptsMouseMovedEvents = true
        window.isOpaque = true
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let contentView = HostContentView(frame: screen.frame)
        contentView.autoresizingMask = [.width, .height]
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor.black.cgColor
        window.contentView = contentView

        self.fallbackLayer = CALayer()
        self.primary = VideoSlot(player: primaryPlayer)
        self.secondary = VideoSlot(player: secondaryPlayer)
        self.spectrumContainerLayer = CALayer()

        super.init()

        fallbackLayer.frame = window.contentView?.bounds ?? CGRect(origin: .zero, size: screen.frame.size)
        fallbackLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        fallbackLayer.opacity = 0
        fallbackLayer.contentsGravity = .resizeAspectFill
        window.contentView?.layer?.addSublayer(fallbackLayer)
        for slot in Slot.allCases {
            let layer = videoSlot(slot).layer
            layer.frame = window.contentView?.bounds ?? CGRect(origin: .zero, size: screen.frame.size)
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer.videoGravity = .resizeAspectFill
            layer.backgroundColor = NSColor.black.cgColor
            layer.opacity = 0
            window.contentView?.layer?.addSublayer(layer)
        }
        setupSpectrumLayers()

        window.orderFrontRegardless()
#if DEBUG
        emit(type: "launched", requestID: nil, message: nil, videoPath: nil)
#endif

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
