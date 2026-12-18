import Foundation
import AppKit
import AVFoundation
import CoreGraphics
import QuartzCore
import Darwin
import UniformTypeIdentifiers

extension WallpaperDaemon {
    func setupSpectrumLayers() {
        spectrumContainerLayer.zPosition = 50
        spectrumContainerLayer.opacity = 0
        spectrumContainerLayer.masksToBounds = false
        window.contentView?.layer?.addSublayer(spectrumContainerLayer)
    }

    struct SpectrumColumn {
        let bar: CALayer
        let cap: CALayer
        var peakLevel: CGFloat = 0
        private(set) var barHeight: CGFloat = -1
        private var barOpacity: Float = -1
        private var capY: CGFloat = -1
        private var capOpacity: Float = -1

        init(bar: CALayer, cap: CALayer) { self.bar = bar; self.cap = cap }

        mutating func layout(at x: CGFloat, width: CGFloat) {
            bar.frame = CGRect(x: x, y: 0, width: width, height: 4)
            cap.frame = CGRect(x: x, y: 6, width: width, height: 3)
            barHeight = -1
            capY = -1
        }

        mutating func render(level: Float, barsVisible: Bool, capsEnabled: Bool,
                             maximumHeight: CGFloat, elapsed: CFTimeInterval) {
            let minimumHeight: CGFloat = 2
            let height = barsVisible ? minimumHeight + (maximumHeight - minimumHeight) * CGFloat(level) : 0
            if abs(barHeight - height) > 0.35 {
                let frame = bar.frame
                bar.frame = CGRect(x: frame.minX, y: 0, width: frame.width, height: height)
                let cornerRadius = min(3, bar.frame.width * 0.5)
                bar.cornerRadius = cornerRadius
                bar.shadowPath = height > 0 ? CGPath(roundedRect: bar.bounds,
                    cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil) : nil
                barHeight = height
            }
            let opacity = barsVisible ? Float(0.30 + 0.70 * level) : 0
            if abs(barOpacity - opacity) > 0.015 {
                bar.opacity = opacity
                barOpacity = opacity
            }

            peakLevel = max(CGFloat(level), max(0, peakLevel - CGFloat(elapsed) * 0.9))
            let peakHeight = peakLevel <= 0 ? 0 : (minimumHeight + (maximumHeight - minimumHeight) * peakLevel)
            let y = peakHeight > 0 ? min(maximumHeight, peakHeight + 2) : 0
            if abs(capY - y) > 0.35 {
                let frame = cap.frame
                cap.frame = CGRect(x: frame.minX, y: y, width: frame.width, height: 2.5)
                cap.cornerRadius = 1.25
                capY = y
            }
            let peakOpacity = capsEnabled && peakLevel > 0 ? Float(0.5 + 0.4 * peakLevel) : 0
            if abs(capOpacity - peakOpacity) > 0.015 {
                cap.opacity = peakOpacity
                capOpacity = peakOpacity
            }
        }
    }

    func rebuildSpectrumLayers() {
        for column in spectrumColumns {
            column.bar.removeFromSuperlayer()
            column.cap.removeFromSuperlayer()
        }
        spectrumColumns.removeAll(keepingCapacity: true)
        spectrumColumns.reserveCapacity(spectrumBarCount)
        spectrumLevels = Array(repeating: 0, count: spectrumBarCount)
        let color = spectrumBaseColor.cgColor, shadow = spectrumShadowColor.cgColor

        for _ in 0..<spectrumBarCount {
            let bar = CALayer()
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.0)
            bar.backgroundColor = color
            bar.cornerRadius = 2
            bar.shadowOpacity = 0.12
            bar.shadowRadius = 1.5
            bar.shadowOffset = CGSize(width: 0, height: 1)
            bar.shadowColor = shadow
            spectrumContainerLayer.addSublayer(bar)

            let cap = CALayer()
            cap.anchorPoint = CGPoint(x: 0.5, y: 0.0)
            cap.backgroundColor = color
            cap.cornerRadius = 1.5
            cap.opacity = 0
            spectrumContainerLayer.addSublayer(cap)
            spectrumColumns.append(.init(bar: bar, cap: cap))
        }
    }

    func applySpectrumConfiguration(from command: DaemonCommand) {
        var requiresLayout = false

        if let barCount = command.spectrumBarCount {
            let normalizedBarCount = max(12, min(48, barCount))
            if normalizedBarCount != spectrumBarCount {
                spectrumBarCount = normalizedBarCount
                if !spectrumColumns.isEmpty {
                    rebuildSpectrumLayers()
                }
                requiresLayout = true
            }
        }

        if let colorHex = command.spectrumColorHex {
            let baseColor = nsColor(fromHex: colorHex) ?? NSColor(calibratedRed: 0.96, green: 0.98, blue: 1.0, alpha: 1.0)
            let convertedColor = baseColor.usingColorSpace(.deviceRGB) ?? baseColor
            spectrumBaseColor = NSColor(
                calibratedRed: convertedColor.redComponent,
                green: convertedColor.greenComponent,
                blue: convertedColor.blueComponent,
                alpha: 1
            )
            spectrumShadowColor = spectrumBaseColor.withAlphaComponent(0.65)
            let color = spectrumBaseColor.cgColor, shadow = spectrumShadowColor.cgColor
            for column in spectrumColumns {
                column.bar.backgroundColor = color
                column.bar.shadowColor = shadow
                column.cap.backgroundColor = color
            }
        }
        if let offsetX = command.spectrumOffsetX {
            spectrumOffsetX = CGFloat(max(-0.35, min(0.35, offsetX)))
            requiresLayout = true
        }
        if let offsetY = command.spectrumOffsetY {
            spectrumOffsetY = CGFloat(max(-0.35, min(0.35, offsetY)))
            requiresLayout = true
        }
        if let peakCapsEnabled = command.spectrumPeakCapsEnabled {
            spectrumPeakCapsEnabled = peakCapsEnabled
        }

        if requiresLayout {
            updateSpectrumLayout()
        } else {
            applySpectrumLevels()
        }
    }

    func setSpectrumEnabled(_ enabled: Bool) {
        spectrumEnabled = enabled
        if enabled && spectrumColumns.isEmpty {
            let pendingLevels = spectrumLevels
            rebuildSpectrumLayers()
            updateSpectrumLayout()
            updateSpectrumLevels(pendingLevels)
        }
        if !enabled {
            for index in spectrumColumns.indices { spectrumColumns[index].peakLevel = 0 }
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.18)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        spectrumContainerLayer.opacity = enabled ? 1 : 0
        CATransaction.commit()
    }

    func updateSpectrumLevels(_ levels: [Float]) {
        // Only skip already-presented silence. Even identical nonzero frames
        // must advance the peak decay. A rebuilt layer still needs its first draw.
        if (levels.first ?? 0) == 0, levels.allSatisfy({ $0 == 0 }),
           spectrumLevels.allSatisfy({ $0 == 0 }), spectrumColumns.allSatisfy({ $0.peakLevel == 0 }),
           (spectrumColumns.first?.barHeight ?? 0) == 0 { return }

        let frame = Self.preparedSpectrumLevels(levels, barCount: spectrumBarCount)
        spectrumLevels = frame.levels
        if frame.isSilent {
            // Capture revocation can be a single zero frame followed by no ticks.
            for index in spectrumColumns.indices { spectrumColumns[index].peakLevel = 0 }
        }
        applySpectrumLevels(hasPositiveLevel: frame.hasPositiveLevel)
    }

    nonisolated static func preparedSpectrumLevels(_ levels: [Float], barCount: Int)
        -> (levels: [Float], isSilent: Bool, hasPositiveLevel: Bool) {
        if levels.count == barCount {
            // Positive IEEE Float encodings are ordered. This also distinguishes
            // negative zero, which the existing clamp normalizes to positive zero.
            let maximum = Float(1).bitPattern
            var bits: UInt32 = 0
            let normalized = levels.allSatisfy { level in
                let encoded = level.bitPattern
                bits |= encoded
                return encoded <= maximum
            }
            if normalized { return (levels, bits == 0, bits != 0) }
        }
        guard !levels.isEmpty else { return (Array(repeating: 0, count: barCount), true, false) }
        let scale = Double(levels.count) / Double(barCount)
        var isSilent = true, hasPositiveLevel = false
        let adjusted = (0..<barCount).map { index in
            let sourceIndex = min(levels.count - 1, Int((Double(index) * scale).rounded(.down)))
            let value = min(max(levels[sourceIndex], 0), 1)
            isSilent = isSilent && value == 0
            hasPositiveLevel = hasPositiveLevel || value > 0
            return value
        }
        return (adjusted, isSilent, hasPositiveLevel)
    }

    func updateSpectrumLayout(on knownScreen: NSScreen? = nil) {
        guard !spectrumColumns.isEmpty, let contentBounds = window.contentView?.bounds,
              let screen = knownScreen ?? Self.screen(for: displayID) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let dockInset = max(0, screen.visibleFrame.minY - screen.frame.minY)
        let bottomInset: CGFloat = (dockInset > 0 ? dockInset + 12 : 22) + contentBounds.height * spectrumOffsetY
        let width = min(contentBounds.width * 0.48, 500)
        let height: CGFloat = 88
        let originX = (contentBounds.width - width) / 2 + contentBounds.width * spectrumOffsetX
        spectrumContainerLayer.frame = CGRect(x: originX, y: bottomInset, width: width, height: height)

        let pitch = min(13, width / CGFloat(spectrumBarCount))
        let barWidth = pitch * (8.5 / 13)
        let spacing = pitch - barWidth
        let totalBarsWidth = CGFloat(spectrumBarCount) * barWidth + CGFloat(spectrumBarCount - 1) * spacing
        let leadingX = (width - totalBarsWidth) / 2

        var currentX = leadingX
        for index in spectrumColumns.indices {
            spectrumColumns[index].layout(at: currentX, width: barWidth)
            currentX += barWidth + spacing
        }
        // Video readiness and display changes also call layout without a later
        // audio tick. Restore current heights/caps immediately in that path.
        applySpectrumLevels()
    }

    func applySpectrumLevels(hasPositiveLevel: Bool? = nil) {
        guard !spectrumColumns.isEmpty else { return }
        let maximumHeight = max(20, spectrumContainerLayer.bounds.height - 6)
        let hasActiveSpectrum = spectrumEnabled && (hasPositiveLevel ?? spectrumLevels.contains { $0 > 0 })

        let now = CACurrentMediaTime()
        let elapsed = lastSpectrumPresentationAt > 0 ? max(0, now - lastSpectrumPresentationAt) : 0
        lastSpectrumPresentationAt = now
        CATransaction.begin()
        // The shared producer already owns the envelope. Implicit 100ms layer
        // animations would add another tail and hide independent transients.
        CATransaction.setDisableActions(true)

        let showCaps = spectrumEnabled && spectrumPeakCapsEnabled
        for index in spectrumColumns.indices {
            let level = index < spectrumLevels.count ? spectrumLevels[index] : 0
            spectrumColumns[index].render(level: level, barsVisible: hasActiveSpectrum, capsEnabled: showCaps,
                                          maximumHeight: maximumHeight, elapsed: elapsed)
        }
        CATransaction.commit()
    }

    func nsColor(fromHex hex: String) -> NSColor? {
        let trimmed = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard trimmed.count == 6 || trimmed.count == 8 else { return nil }
        var value: UInt64 = 0
        guard Scanner(string: trimmed).scanHexInt64(&value) else { return nil }

        let red, green, blue, alpha: CGFloat
        if trimmed.count == 8 {
            red = CGFloat((value & 0xFF00_0000) >> 24) / 255
            green = CGFloat((value & 0x00FF_0000) >> 16) / 255
            blue = CGFloat((value & 0x0000_FF00) >> 8) / 255
            alpha = CGFloat(value & 0x0000_00FF) / 255
        } else {
            red = CGFloat((value & 0xFF0000) >> 16) / 255
            green = CGFloat((value & 0x00FF00) >> 8) / 255
            blue = CGFloat(value & 0x0000FF) / 255
            alpha = 1
        }
        return NSColor(calibratedRed: red, green: green, blue: blue, alpha: alpha)
    }
}
