import AppKit

private enum StatusBarPanelPresentation { static let scale: CGFloat = 0.88 }

private final class QueueTestDocument: NSView {
    override var isFlipped: Bool { true }
}

@main @MainActor struct PlaybackBarCapsuleMotionChecks {
    static var reduceMotion = false

    private struct Frame {
        let rect: NSRect
        let compact: CGFloat
        let expanded: CGFloat
        let corner: CGFloat
        let compactCenter: NSPoint
        let expandedCenter: NSPoint
    }

    static func main() {
        initializeNativeAppHarness()
        let window = NSWindow(contentRect: NSRect(x: 150, y: 150, width: 680, height: 240),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let host = window.contentView!
        let glass = PlaybackBarGlassView()
        glass.wantsLayer = true
        let content = NSView()
        content.clipsToBounds = true
        glass.contentView = content
        let compact = NSButton(title: "The Garden", target: nil, action: nil)
        let expanded = NSButton(title: "Pause", target: nil, action: nil)
        for view in [compact, expanded] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([
                view.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                view.centerYAnchor.constraint(equalTo: content.centerYAnchor)
            ])
        }
        glass.installContents(compact: compact, expanded: expanded)
        let dock = PlaybackBarDockView(glass: glass)
        dock.frame = NSRect(x: 18, y: 18, width: 644, height: 50)
        host.addSubview(dock)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        let activationLimit = Date().addingTimeInterval(2)
        while (!NSApp.isActive || !window.isKeyWindow) && Date() < activationLimit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        host.layoutSubtreeIfNeeded()
        glass.setPresented(true, animated: false)
        glass.appearance = NSAppearance(named: .darkAqua)
        let darkBacking = glass.contentView?.layer?.backgroundColor?.alpha ?? 1
        glass.appearance = NSAppearance(named: .aqua)
        let lightBacking = glass.contentView?.layer?.backgroundColor?.alpha ?? 0
        glass.appearance = nil

        func current() -> Frame {
            Frame(rect: glass.frame, compact: compact.alphaValue, expanded: expanded.alphaValue,
                  corner: glass.cornerRadius,
                  compactCenter: compact.convert(NSPoint(x: compact.bounds.midX, y: compact.bounds.midY), to: dock),
                  expandedCenter: expanded.convert(NSPoint(x: expanded.bounds.midX, y: expanded.bounds.midY), to: dock))
        }
        func point(x: CGFloat, y: CGFloat) -> NSPoint { dock.convert(NSPoint(x: x, y: y), to: nil) }
        func hoverEvent(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) -> NSEvent {
            NSEvent.enterExitEvent(with: type, location: point(x: x, y: y), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, trackingNumber: 1, userData: nil)!
        }
        func wait(for condition: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(1)
            while !condition() && Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.008))
            }
            return condition()
        }

        let rest = current()
        let center = NSPoint(x: rest.rect.midX, y: rest.rect.midY)
        glass.setExpanded(true, animated: true)
        var frames = [rest]
        let opened = wait {
            frames.append(current())
            return expanded.alphaValue == 1
        }
        let full = current()
        var checks: [String: Bool] = [
            "dark-playback-glass-lets-through-more-artwork-than-light": darkBacking < lightBacking,
            "both-live-layouts-share-center": frames.allSatisfy {
                abs($0.rect.midX - center.x) < 0.1 && abs($0.rect.midY - center.y) < 0.1
                    && abs($0.corner * 2 - $0.rect.height) < 0.1
            },
            "distinct-native-intermediate-frames": opened && frames.contains { $0.rect.width > 180 && $0.rect.width < 410 }
                && rest.rect.height == 29 && full.rect.size == NSSize(width: 520, height: 50),
            "contents-fade-in-place-without-overlap": frames.contains { $0.compact > 0.1 && $0.compact < 0.9 }
                && frames.contains { $0.expanded > 0.1 && $0.expanded < 0.9 }
                && frames.allSatisfy { frame in
                    let compactCentered = frame.compact < 0.1 || near(frame.compactCenter, center)
                    let expandedCentered = frame.expanded < 0.1 || near(frame.expandedCenter, center)
                    return compactCentered && expandedCentered && (frame.compact < 0.01 || frame.expanded < 0.01)
                },
            "surrounding-grid-passes-through": dock.hitTest(dock.convert(NSPoint(x: 5, y: 30), to: host)) == nil,
        ]

        glass.setExpanded(false, animated: true)
        let shrinking = wait { glass.frame.width > 190 && glass.frame.width < 400 }
        let beforeReverse = current()
        glass.setExpanded(true, animated: true)
        let afterReverse = current()
        checks["reentry-continues-from-current-frame"] = shrinking && beforeReverse.rect == afterReverse.rect
            && beforeReverse.compact == afterReverse.compact && wait { expanded.alphaValue == 1 }
        glass.setExpanded(false, animated: true)
        checks["collapse-finishes-compact"] = wait { compact.alphaValue == 1 && glass.frame == rest.rect }
            && expanded.isHidden && !compact.isHidden

        glass.setPresented(false, animated: true)
        let belowDock = dock.convert(NSPoint(x: center.x, y: -6), to: host.superview)
        checks["visible-glass-outside-the-dock-still-blocks-grid-input"] = wait {
            host.hitTest(belowDock) === glass
        }
        glass.setPresented(true, animated: true)
        checks["sliding-glass-cannot-activate-controls-before-arrival"] = !glass.presented
            && (glass.hitTest(center) == nil || glass.hitTest(center) === glass)
        checks["reversed-slide-finishes-visible"] = wait { glass.presented } && !glass.isHidden
        glass.setExpanded(false, animated: false)
        dock.frame.size.width = 390
        dock.needsLayout = true
        dock.layoutSubtreeIfNeeded()
        glass.setExpanded(true, animated: false)
        checks["narrow-dock-fits-without-offset"] = glass.frame.width == 390
            && glass.frame.midX == 195 && glass.frame.height == 50
        dock.frame.size.width = 644
        dock.needsLayout = true
        dock.layoutSubtreeIfNeeded()
        let withoutQueue = glass.frame
        glass.setTrailingOcclusion(100)
        let partway = glass.frame
        glass.setTrailingOcclusion(264)
        let besideQueue = glass.frame
        glass.setTrailingOcclusion(0)
        checks["queue-reveal-centers-and-constrains-the-capsule-in-remaining-space"] =
            partway.midX == withoutQueue.midX - 50 && partway.width == 520
            && besideQueue.midX == 190 && besideQueue.maxX == 380 && glass.frame == withoutQueue

        glass.setCompactWidth(280)
        checks["new-title-width-only-changes-the-compact-state"] = glass.frame == withoutQueue

        let cover = PlaybackBarCoverButton(frame: NSRect(x: 225, y: 155, width: 34, height: 34))
        host.addSubview(cover)
        let placeholderSize = cover.image?.size
        for (name, size) in [("landscape", NSSize(width: 90, height: 50)), ("portrait", NSSize(width: 50, height: 90)),
                             ("square", NSSize(width: 50, height: 50))] {
            cover.setArtwork(NSImage(size: size, flipped: false) { rect in
                NSColor.red.setFill()
                rect.fill()
                NSColor.green.setFill()
                NSRect(x: rect.midX - 25, y: rect.midY - 25, width: 50, height: 50).fill()
                return true
            })
            let pixels = cover.image?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
            let paintsToEdge = [NSPoint(x: 1, y: 17), NSPoint(x: 17, y: 1), NSPoint(x: 32, y: 17), NSPoint(x: 17, y: 32)].allSatisfy {
                guard let pixels, let color = pixels.colorAt(x: Int($0.x) * pixels.pixelsWide / 34,
                                                            y: Int($0.y) * pixels.pixelsHigh / 34)?.usingColorSpace(.deviceRGB) else { return false }
                return color.greenComponent > 0.9 && color.redComponent < 0.1 && color.alphaComponent > 0.9
            }
            checks["\(name)-cover-fills-the-rounded-square-with-its-center"] =
                cover.image?.size == NSSize(width: 34, height: 34) && paintsToEdge
                && cover.layer?.cornerRadius == 6 && cover.layer?.masksToBounds == true
        }
        cover.setArtwork(nil)
        checks["cleared-cover-displays-the-native-placeholder"] = placeholderSize != nil && cover.image?.size == placeholderSize
            && cover.contentTintColor == .secondaryLabelColor

        let previous = PlaybackBarTransportButton(symbol: "backward.fill", help: "Previous", direction: -1)
        let next = PlaybackBarTransportButton(symbol: "forward.fill", help: "Next", direction: 1)
        let play = PlaybackBarTransportButton(symbol: "pause.fill", help: "Pause")
        for (index, button) in [previous, next, play].enumerated() {
            button.frame = NSRect(x: 280 + 44 * index, y: 155, width: 34, height: 34)
            host.addSubview(button)
        }
        host.layoutSubtreeIfNeeded()
        previous.confirmActivation(); next.confirmActivation()
        let previousIcons = previous.subviews[0].subviews
        let nextIcons = next.subviews[0].subviews
        func rollTarget(_ view: NSView) -> CGFloat? {
            let group = view.layer?.animation(forKey: "transport-roll") as? CAAnimationGroup
            return (group?.animations?.first as? CABasicAnimation)?.toValue as? CGFloat
        }
        checks["transport-arrow-glyphs-roll-in-opposite-directions-inside-fixed-hit-areas"] =
            rollTarget(previousIcons[0]) == -34 && rollTarget(nextIcons[0]) == 34
            && rollTarget(previousIcons[1]) == 0 && rollTarget(nextIcons[1]) == 0
            && previous.subviews[0].clipsToBounds && next.subviews[0].clipsToBounds
            && previous.hitTest(NSPoint(x: previous.frame.midX, y: previous.frame.midY)) === previous
        let press = play.subviews[0].layer
        play.confirmActivation()
        checks["transport-press-pulses-glyphs-without-moving-the-button"] =
            press?.animation(forKey: "transport-press") is CAKeyframeAnimation
            && CATransform3DIsIdentity(play.layer!.transform)
        play.showSymbol("play.fill", label: "Play")
        let playIcons = play.subviews[0].subviews
        checks["confirmed-playback-state-cross-fades-two-glyphs-in-place"] = play.toolTip == "Play"
            && playIcons[0].layer?.opacity == 0 && playIcons[1].layer?.opacity == 1
            && playIcons.allSatisfy { $0.layer?.animation(forKey: "transport-state")?.duration == 0.18 }
        let uncentered = CALayer()
        uncentered.bounds.size = .init(width: 30, height: 40)
        uncentered.anchorPoint = .zero
        let transform = uncentered.centeredPlaybackScale(1.1)
        checks["playback-glyph-and-cover-scale-preserve-visual-center-for-an-offset-anchor"] =
            abs(15 * transform.m11 + transform.m41 - 15) < 0.01
            && abs(20 * transform.m22 + transform.m42 - 20) < 0.01

        reduceMotion = true
        play.showSymbol("pause.fill", label: "Pause")
        checks["reduced-motion-swaps-symbol-without-retaining-state-animations"] =
            play.toolTip == "Pause" && playIcons.allSatisfy { $0.layer?.animation(forKey: "transport-state") == nil }
        glass.setExpanded(false, animated: true)
        checks["reduced-motion-switches-immediately"] = glass.frame.height == 29 && compact.alphaValue == 1
            && expanded.isHidden

        let favorite = StatusBarPanelSymbolButton(symbol: "heart", help: "Favorite", surface: .favorite)
        let queue = StatusBarPanelSymbolButton(symbol: "list.bullet", help: "Queue", surface: .selection)
        let speaker = StatusBarPanelSymbolButton(symbol: "speaker.wave.2.fill", help: "Volume")
        let volume = PlaybackBarVolumeDisclosure(leading: favorite, queue: queue, speaker: speaker)
        let volumeGlass = NSGlassEffectView(frame: NSRect(x: 110, y: 98, width: 340, height: 50))
        volumeGlass.style = .clear
        volumeGlass.contentView = NSView()
        volume.outerGlass = volumeGlass
        volume.frame = NSRect(x: 324 - PlaybackBarVolumeDisclosure.width, y: 8, width: PlaybackBarVolumeDisclosure.width, height: 34)
        volumeGlass.contentView?.addSubview(volume)
        host.addSubview(volumeGlass)
        host.layoutSubtreeIfNeeded()
        volume.layoutSubtreeIfNeeded()
        let covered = volume.subviews.compactMap { $0 as? NSStackView }.first!
        let slider = volume.track
        let capsule = volume.subviews.compactMap { $0 as? NSGlassEffectView }.first!
        volume.appearance = NSAppearance(named: .aqua)
        let lightVolume = capsule.style == .regular && capsule.tintColor == nil
        volume.appearance = NSAppearance(named: .darkAqua)
        checks["volume-disclosure-switches-from-regular-to-clear-glass-with-a-light-tint"] =
            lightVolume && capsule.style == .clear && capsule.tintColor == .white.withAlphaComponent(0.20)
        volume.appearance = nil
        let closed = capsule.frame
        let neighborPositions = [favorite.frame, queue.frame, speaker.frame]
        let centers = [favorite, queue, speaker].map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: volume).x }
        checks["closed-volume-and-covered-symbols-are-equally-spaced"] =
            abs(centers[2] - centers[1] - 34) < 0.5 && abs(centers[1] - centers[0] - 34) < 0.5
        func hit(_ target: NSView) -> NSView? {
            host.hitTest(target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: host.superview))
        }
        checks["closed-queue-and-speaker-have-distinct-hit-targets"] =
            hit(favorite) === favorite && hit(queue) === queue && hit(speaker) === speaker
        var widths: [CGFloat] = []
        reduceMotion = false
        volume.setOpen(true, animated: true)
        let expandedVolume = wait {
            widths.append(capsule.frame.width)
            return capsule.frame.size == NSSize(width: 102, height: 34)
        }
        let openedCapsule = volume.convert(capsule.frame, to: volumeGlass)
        checks["volume-glass-grows-left-over-fixed-neighbor-slots"] =
            expandedVolume && widths.contains { $0 > 42 && $0 < 98 }
            && [favorite.frame, queue.frame, speaker.frame] == neighborPositions
            && covered.alphaValue == 0 && speaker.alphaValue == 1
        checks["volume-glass-has-equal-vertical-and-right-insets"] = openedCapsule.minY == 8
            && volumeGlass.bounds.maxY - openedCapsule.maxY == 8 && volumeGlass.bounds.maxX - openedCapsule.maxX == 8
        volume.updatePointer(at: volume.convert(NSPoint(x: closed.maxX + 3, y: capsule.frame.midY), to: nil))
        checks["pointer-in-extended-glass-keeps-volume-open"] = volume.isOpen
        volume.layoutSubtreeIfNeeded()
        let rail = slider.convert(slider.bounds, to: volume)
        let speakerTarget = speaker.convert(speaker.bounds, to: volume)
        checks["volume-rail-keeps-padding-inside-glass-and-before-speaker"] =
            abs(rail.minX - capsule.frame.minX - 12) < 0.5
            && abs(speakerTarget.minX - rail.maxX - 8) < 0.5
        checks["open-speaker-and-track-have-distinct-hit-targets"] =
            hit(speaker) === speaker && hit(slider) === slider
        let fill = slider.layer?.sublayers?.first?.sublayers?.first
        let fullWidth = slider.bounds.width
        reduceMotion = false
        slider.showValue(63, animated: false)
        slider.showValue(0, animated: true)
        checks["muting-updates-slider-value-immediately-and-animates-fill"] =
            slider.doubleValue == 0 && fill?.bounds.width == 0 && fill?.animation(forKey: "volume") != nil
        slider.showValue(63, animated: true)
        checks["unmuting-retargets-fill-to-the-saved-level"] =
            slider.doubleValue == 63 && abs((fill?.bounds.width ?? 0) - fullWidth * 0.63) < 0.01
            && fill?.animation(forKey: "volume") != nil
        reduceMotion = true
        slider.showValue(0, animated: true)
        checks["reduced-motion-updates-fill-without-animation"] =
            slider.doubleValue == 0 && fill?.bounds.width == 0 && fill?.animation(forKey: "volume") == nil

        func pointer(_ type: NSEvent.EventType, fraction: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: slider.convert(NSPoint(x: fraction * fullWidth, y: 13), to: nil),
                               modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                               eventNumber: 2, clickCount: 1, pressure: 0)!
        }
        let inside = volume.convert(NSPoint(x: volume.bounds.midX, y: volume.bounds.midY), to: dock)
        volume.mouseExited(with: hoverEvent(.mouseExited, x: inside.x, y: inside.y))
        let insideExitIgnored = volume.isOpen
        reduceMotion = false
        window.makeFirstResponder(slider)
        volume.mouseExited(with: hoverEvent(.mouseExited, x: 0, y: 0))
        var closeSamples: [CGFloat] = []
        var noRedrawFlash = true
        var steadySpeaker = true
        let reachedFade = wait {
            let opacity = covered.alphaValue
            closeSamples.append(opacity)
            favorite.updateLayer()
            queue.updateLayer()
            speaker.updateLayer()
            noRedrawFlash = noRedrawFlash && abs(CGFloat(covered.layer?.opacity ?? 1) - opacity) < 0.001
            steadySpeaker = steadySpeaker && speaker.layer?.opacity == 1 && !speaker.isHidden
            return opacity >= 0.95
        }
        let cameBack = wait { capsule.isHidden }
        checks["volume-shrinks-back-on-pointer-exit"] = insideExitIgnored && cameBack && !volume.isOpen
            && capsule.frame == closed && covered.alphaValue == 1
            && window.firstResponder !== speaker && window.firstResponder !== slider
        checks["button-redraw-cannot-interrupt-the-neighbors-fade-or-the-single-speaker"] =
            reachedFade && closeSamples.contains { $0 > 0.08 && $0 < 0.92 }
            && zip(closeSamples, closeSamples.dropFirst()).allSatisfy { $0 <= $1 }
            && noRedrawFlash && steadySpeaker
        reduceMotion = true
        volume.setOpen(true, animated: false)
        window.makeFirstResponder(slider)
        volume.setOpen(false, animated: false, restoringFocus: true)
        checks["closing-volume-with-the-keyboard-restores-speaker-focus"] = window.firstResponder === speaker
        volume.setOpen(true, animated: false)
        volume.layoutSubtreeIfNeeded()
        slider.mouseDown(with: pointer(.leftMouseDown, fraction: 0.37))
        let clicked = slider.doubleValue == 37 && slider.isTrackingPointer
        slider.mouseDragged(with: pointer(.leftMouseDragged, fraction: 1.2))
        let high = slider.doubleValue == 100
        var releasedOutside = false
        slider.onPointerRelease = { releasedOutside = !slider.bounds.contains(slider.convert($0, from: nil)) }
        slider.mouseUp(with: pointer(.leftMouseUp, fraction: -0.2))
        checks["track-click-drag-and-outside-release"] = clicked && high && releasedOutside
            && slider.doubleValue == 0 && !slider.isTrackingPointer

        let longTitle = WallpaperCardMarqueeTextView(frame: NSRect(x: 18, y: 170, width: 110, height: 18))
        longTitle.usesPlaybackLayout = true
        longTitle.text = "A longer wallpaper title that overflows its available space"
        host.addSubview(longTitle)
        reduceMotion = false
        longTitle.setActive(true)
        longTitle.layoutSubtreeIfNeeded()
        let cycle = longTitle.activeMarqueeAnimation as? CAKeyframeAnimation
        let dwell = (cycle?.keyTimes?[1].doubleValue ?? 0) * (cycle?.duration ?? 0)
        checks["overflowing-playback-title-holds-three-seconds-before-each-loop"] = abs(dwell - 3) < 0.01
            && cycle?.repeatCount == .infinity && ((cycle?.values?.last as? NSNumber)?.doubleValue ?? 0) < -110
        longTitle.text = "Short title"
        longTitle.layoutSubtreeIfNeeded()
        checks["short-playback-title-stays-still"] = longTitle.activeMarqueeAnimation == nil

        let history = WallpaperPlaybackQueueScrollView(pullDistance: 92)
        history.frame = NSRect(x: 0, y: 0, width: 200, height: 180)
        history.documentView = QueueTestDocument(frame: NSRect(x: 0, y: 0, width: 200, height: 600))
        history.verticalScrollElasticity = .none
        host.addSubview(history)
        host.layoutSubtreeIfNeeded()
        history.layoutSubtreeIfNeeded()
        func pull(_ distance: Int32, momentum: Int64 = 0) {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                wheelCount: 1, wheel1: distance, wheel2: 0, wheel3: 0)!
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            let wheel = NSEvent(cgEvent: event)!
            history.scrollWheel(with: wheel)
        }
        history.position(upcomingOrigin: 184, restoring: nil, inHistory: false)
        history.contentView.scroll(to: NSPoint(x: 0, y: 114))
        checks["short-pull-shows-rows-without-switching-heading"] = !history.showsHistory
            && history.contentView.bounds.minY < 183
        history.position(upcomingOrigin: 184, restoring: 114, inHistory: false)
        pull(100, momentum: 2)
        checks["momentum-cannot-finish-the-pull"] = !history.showsHistory
            && wait { abs(history.contentView.bounds.minY - 184) < 0.5 }
        history.cancelPull()
        history.contentView.scroll(to: NSPoint(x: 0, y: 92))
        checks["two-row-threshold-must-be-exceeded"] = !history.showsHistory
        history.contentView.scroll(to: NSPoint(x: 0, y: 84))
        checks["pull-beyond-two-rows-reveals-history"] = wait { history.showsHistory }
        history.contentView.scroll(to: NSPoint(x: 0, y: 184))
        checks["passing-upcoming-boundary-restores-heading"] = !history.showsHistory
        history.position(upcomingOrigin: 46, restoring: nil, inHistory: false)
        history.contentView.scroll(to: .zero)
        pull(38)
        let shortHistoryWaited = !history.showsHistory
        pull(12)
        checks["single-history-row-accepts-the-same-pull-distance"] = shortHistoryWaited && wait { history.showsHistory }

        print(String(decoding: try! JSONSerialization.data(withJSONObject: checks), as: UTF8.self))
        fflush(stdout)
        window.close()
    }

    private static func near(_ a: NSPoint, _ b: NSPoint) -> Bool {
        abs(a.x - b.x) <= 0.5 && abs(a.y - b.y) <= 0.5
    }
}
