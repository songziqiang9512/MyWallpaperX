import AppKit

final class StatusBarPanelViewController: NSViewController {
    enum Action {
        case settings, previous, next, playback, mute, properties, openMain, mode, favorite, quit
        case volume(Double)
    }

    let panel = StatusBarPanelView(frame: NSRect(x: 0, y: 0, width: StatusBarPanelPresentation.preferredWidth, height: (536 * StatusBarPanelPresentation.scale).rounded()))
    var onAction: ((Action) -> Void)?
    var onDismiss: (() -> Void)?
    private lazy var cover = CurrentWallpaperCoverRequest(manager: .shared, maxPixelSize: 800) { [weak self] in
        self?.panel.cover.setImage($0)
    }

    override func loadView() {
        view = panel
        for (button, action) in [
            (panel.settings, #selector(settings)), (panel.previous, #selector(previous)),
            (panel.playback, #selector(playback)), (panel.next, #selector(next)),
            (panel.mute, #selector(mute)), (panel.cover.properties, #selector(properties)),
            (panel.openMain, #selector(openMain)), (panel.quit, #selector(quit)),
            (panel.mode, #selector(mode)), (panel.favorite, #selector(favorite)), (panel.compactProperties, #selector(properties))
        ] { button.target = self; button.action = action }
        panel.volume.target = self
        panel.volume.action = #selector(volume)
    }

    func apply(_ presentation: StatusBarPanelPresentation, refreshToken: Int, playbackTicketID: UUID?) {
        loadViewIfNeeded()
        panel.apply(presentation)
        cover.update(presentation.content, refreshToken: refreshToken, playbackTicketID: playbackTicketID)
    }

    func releasePreview() { cover.releasePreview() }

    func thumbnailBecameReady(at normalizedPath: String) { cover.thumbnailBecameReady(at: normalizedPath) }

    override func cancelOperation(_ sender: Any?) { onDismiss?() }

    @objc private func settings() { onAction?(.settings) }
    @objc private func previous() { onAction?(.previous) }
    @objc private func playback() { onAction?(.playback) }
    @objc private func next() { onAction?(.next) }
    @objc private func mute() { onAction?(.mute) }
    @objc private func properties() { onAction?(.properties) }
    @objc private func openMain() { onAction?(.openMain) }
    @objc private func mode() { onAction?(.mode) }
    @objc private func favorite() { onAction?(.favorite) }
    @objc private func quit() { onAction?(.quit) }
    @objc private func volume() { onAction?(.volume(panel.volume.doubleValue.rounded())) }
}
