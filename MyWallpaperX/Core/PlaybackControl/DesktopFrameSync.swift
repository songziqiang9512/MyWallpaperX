import AppKit

/// Only the committed playback retains its request. Queued work and native
/// capture callbacks must not prolong permission to change the desktop.
@MainActor final class DesktopFrameSync {
    enum Capture { case web, scene }

    private let currentDesktop: () -> SystemDesktopWallpaper?
    private var delayedCapture: DispatchWorkItem?
    private static let captureDelay: TimeInterval = 5

    init(currentDesktop: @escaping () -> SystemDesktopWallpaper?) {
        self.currentDesktop = currentDesktop
    }

    isolated deinit { delayedCapture?.cancel() }

    func applyVideoPreview(_ path: String?) {
        guard let path else { return }
        try? currentDesktop()?.apply(.videoPreview(URL(fileURLWithPath: path)))
    }

    func scheduleCapture(_ kind: Capture, in directory: URL) {
        let workItem = DispatchWorkItem { [weak self] in
            self?.capture(kind, in: directory)
        }
        delayedCapture = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.captureDelay, execute: workItem)
    }

    private func capture(_ kind: Capture, in directory: URL) {
        delayedCapture = nil
        guard currentDesktop() != nil else { return }
        let deliver: (URL?) -> Void = { [weak self] url in
            guard let url else { return }
            if let desktop = self?.currentDesktop(), (try? desktop.apply(.capture(url))) != nil { return }
            try? FileManager.default.removeItem(at: url)
        }
        switch kind {
        case .scene:
            SceneDaemonClient.shared.captureSurfaceFrame(completion: deliver)
        case .web:
            WallpaperEngine.shared.captureWebWallpaperFrame { [weak self] image in
                guard let image, self?.currentDesktop() != nil else { return }
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    guard self != nil, let url = Self.encode(image, in: directory) else { return }
                    DispatchQueue.main.async { deliver(url) }
                }
            }
        }
    }

    nonisolated private static func encode(_ image: NSImage, in directory: URL) -> URL? {
        guard let tiff = image.tiffRepresentation,
              let representation = NSBitmapImageRep(data: tiff),
              let jpeg = representation.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
            return nil
        }
        let url = directory.appendingPathComponent("runtime-sync-web-\(UUID().uuidString).jpg")
        do {
            try jpeg.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
