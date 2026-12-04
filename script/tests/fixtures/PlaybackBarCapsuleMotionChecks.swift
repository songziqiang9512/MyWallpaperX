import AppKit

private enum StatusBarPanelPresentation { static let scale: CGFloat = 0.88 }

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
        host.layoutSubtreeIfNeeded()
        glass.setPresented(true, animated: false)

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
        let start = hoverEvent(.mouseEntered, x: center.x, y: center.y)
        let exit = hoverEvent(.mouseExited, x: 0, y: 0)
        var transitions = [Bool]()
        glass.onHover = { direction in
            transitions.append(direction)
            glass.setExpanded(direction, animated: true)
        }
        glass.mouseExited(with: exit)
        glass.mouseEntered(with: start)
        var frames = [rest]
        let opened = wait {
            frames.append(current())
            return expanded.alphaValue == 1
        }
        let full = current()
        var checks: [String: Bool] = [
            "both-live-layouts-share-center": frames.allSatisfy {
                abs($0.rect.midX - center.x) < 0.1 && abs($0.rect.midY - center.y) < 0.1
                    && abs($0.corner * 2 - $0.rect.height) < 0.1
            },
            "distinct-native-intermediate-frames": opened && frames.contains { $0.rect.width > 180 && $0.rect.width < 410 }
                && rest.rect.height == 29 && full.rect.size == NSSize(width: 452, height: 50),
            "contents-fade-in-place-without-overlap": frames.contains { $0.compact > 0.1 && $0.compact < 0.9 }
                && frames.contains { $0.expanded > 0.1 && $0.expanded < 0.9 }
                && frames.allSatisfy { frame in
                    let compactCentered = frame.compact < 0.1 || near(frame.compactCenter, center)
                    let expandedCentered = frame.expanded < 0.1 || near(frame.expandedCenter, center)
                    return compactCentered && expandedCentered && (frame.compact < 0.01 || frame.expanded < 0.01)
                },
            "surrounding-grid-passes-through": dock.hitTest(dock.convert(NSPoint(x: 5, y: 30), to: host)) == nil,
        ]

        glass.mouseExited(with: exit)
        let shrinking = wait { glass.frame.width > 190 && glass.frame.width < 400 }
        let beforeReverse = current()
        glass.mouseEntered(with: start)
        let afterReverse = current()
        checks["reentry-continues-from-current-frame"] = shrinking && beforeReverse.rect == afterReverse.rect
            && beforeReverse.compact == afterReverse.compact && wait { expanded.alphaValue == 1 }
        glass.mouseExited(with: exit)
        checks["exit-finishes-compact"] = wait { compact.alphaValue == 1 && glass.frame == rest.rect }
            && expanded.isHidden && !compact.isHidden && transitions.suffix(4) == [true, false, true, false]

        glass.setPresented(false, animated: true)
        glass.setPresented(true, animated: true)
        checks["sliding-glass-cannot-hit-before-arrival"] = glass.hitTest(center) == nil
        checks["reversed-slide-finishes-visible"] = wait { glass.hitTest(center) != nil } && !glass.isHidden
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
            partway.midX == withoutQueue.midX - 50 && partway.width == withoutQueue.width
            && besideQueue.midX == 190 && besideQueue.maxX == 380 && glass.frame == withoutQueue

        reduceMotion = true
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
        volume.frame = NSRect(x: 180, y: 7, width: 112, height: 36)
        volumeGlass.contentView?.addSubview(volume)
        host.addSubview(volumeGlass)
        host.layoutSubtreeIfNeeded()
        volume.layoutSubtreeIfNeeded()
        let covered = volume.subviews.compactMap { $0 as? NSStackView }.first!
        let slider = volume.track
        let capsule = slider.superview!
        let closed = capsule.frame
        let neighborPositions = [favorite.frame, queue.frame, speaker.frame]
        func hit(_ target: NSView) -> NSView? {
            host.hitTest(target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: host.superview))
        }
        checks["closed-queue-and-speaker-have-distinct-hit-targets"] =
            hit(favorite) === favorite && hit(queue) === queue && hit(speaker) === speaker
        var widths: [CGFloat] = []
        var fixedEdge = true
        reduceMotion = false
        volume.setOpen(true, animated: true)
        let expandedVolume = wait {
            widths.append(capsule.frame.width)
            fixedEdge = fixedEdge && abs(capsule.frame.maxX - closed.maxX) < 0.1
            return capsule.frame.size == NSSize(width: 112, height: 36)
        }
        checks["volume-glass-grows-left-over-fixed-neighbor-slots"] =
            expandedVolume && fixedEdge && widths.contains { $0 > 42 && $0 < 98 }
            && [favorite.frame, queue.frame, speaker.frame] == neighborPositions
            && covered.alphaValue == 0 && speaker.alphaValue == 1
        volume.layoutSubtreeIfNeeded()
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
        volume.mouseExited(with: exit)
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

        print(String(decoding: try! JSONSerialization.data(withJSONObject: checks), as: UTF8.self))
        fflush(stdout)
        window.close()
    }

    private static func near(_ a: NSPoint, _ b: NSPoint) -> Bool {
        abs(a.x - b.x) <= 0.5 && abs(a.y - b.y) <= 0.5
    }
}
