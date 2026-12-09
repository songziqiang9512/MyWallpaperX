//
//  SILInspectorSupport.swift
//  MyWallpaperX
//

import AppKit
import QuartzCore

typealias SILInspectorViews = InspectorViewFactory

final class SILInspectorPreviewSurfaceView: NSView {
    var onSizeChange: (() -> Void)?
    private var image: NSImage?
    private let placeholderView = NSImageView()

    init(image: NSImage?, placeholderSymbol: String = "photo") {
        self.image = image
        super.init(frame: .zero)
        setup(placeholderSymbol: placeholderSymbol)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func updateImage(_ image: NSImage?) {
        self.image = image
        placeholderView.isHidden = image != nil
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { onSizeChange?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSGradient(
            starting: NSColor.white.withAlphaComponent(0.22),
            ending: NSColor.controlAccentColor.withAlphaComponent(0.20)
        )?.draw(in: bounds, angle: -45)

        guard let image else { return }

        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return }

        let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let targetSize = NSSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let targetRect = NSRect(
            x: bounds.midX - targetSize.width / 2,
            y: bounds.midY - targetSize.height / 2,
            width: targetSize.width,
            height: targetSize.height
        )
        image.draw(in: targetRect, from: .zero, operation: .sourceOver, fraction: 1)
    }

    private func setup(placeholderSymbol: String) {
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        layer?.borderColor = NSColor.white.withAlphaComponent(0.09).cgColor
        layer?.borderWidth = 0.45

        placeholderView.image = NSImage(systemSymbolName: placeholderSymbol, accessibilityDescription: nil)
        placeholderView.contentTintColor = .secondaryLabelColor
        placeholderView.symbolConfiguration = .init(pointSize: 28, weight: .medium)
        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        placeholderView.isHidden = image != nil

        addSubview(placeholderView)

        NSLayoutConstraint.activate([
            placeholderView.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholderView.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholderView.widthAnchor.constraint(equalToConstant: 36),
            placeholderView.heightAnchor.constraint(equalToConstant: 36)
        ])
    }
}
