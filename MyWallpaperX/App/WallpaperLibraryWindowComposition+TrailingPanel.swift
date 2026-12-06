import AppKit

@MainActor extension WallpaperLibraryWindowComposition {
    func applyTrailingPanelOcclusion(width: CGFloat, header: NSView?, fromInspector: Bool) {
        let side: TrailingPanelSide = fromInspector ? .inspector : .queue
        if fromInspector {
            lastInspectorWidth = width
        } else {
            lastQueueWidth = width
        }
        if fromInspector, playbackBar.isQueueOpen, handoff == nil { return }

        var effectiveWidth = width
        var effectiveHeader = header
        var effectiveHeaderAlpha: CGFloat?
        if var state = handoff {
            let target = trailingTarget(for: state)
            if side == state.incoming {
                applyIncomingReport(
                    &state, width: width, header: header, target: target,
                    effectiveWidth: &effectiveWidth, effectiveHeader: &effectiveHeader,
                    effectiveHeaderAlpha: &effectiveHeaderAlpha)
            } else {
                applyOutgoingReport(
                    &state, width: width, header: header,
                    effectiveWidth: &effectiveWidth, effectiveHeader: &effectiveHeader,
                    effectiveHeaderAlpha: &effectiveHeaderAlpha)
            }
        }
        broadcastTrailingPanel(width: effectiveWidth, header: effectiveHeader, headerAlpha: effectiveHeaderAlpha)
    }

    /// The outgoing surface leaves while the shared slot holds its width. The
    /// incoming surface then moves the slot to its own width in step with its
    /// slide, so the playback bar, notice and titlebar move once instead of
    /// collapsing and reopening.
    func applyOutgoingReport(
        _ state: inout TrailingPanelHandoff, width: CGFloat, header: NSView?,
        effectiveWidth: inout CGFloat, effectiveHeader: inout NSView?,
        effectiveHeaderAlpha: inout CGFloat?
    ) {
        let outgoingProgress =
            state.outgoingStartWidth > 0
            ? min(1, max(0, width / state.outgoingStartWidth)) : 0
        effectiveHeaderAlpha = outgoingProgress
        if state.outgoingClosed {
            if width > 0.5 {
                // A gate normally supersedes this handoff before a reopen. If
                // it did not, let the reopened panel own the slot directly.
                handoff = nil
                effectiveWidth = width
                effectiveHeader = header
                effectiveHeaderAlpha = 1
            } else {
                effectiveWidth = state.outgoingStartWidth
                if let header { state.header = header }
                if let held = state.header { effectiveHeader = effectiveHeader ?? held }
                handoff = state
            }
            return
        }
        if width > state.outgoingStartWidth + 0.5 {
            // The outgoing surface restarted before it finished leaving.
            effectiveWidth = width
            if let header { state.header = header }
            if let held = state.header { effectiveHeader = effectiveHeader ?? held }
            handoff = nil
            effectiveHeaderAlpha = 1
            return
        }
        effectiveWidth = state.outgoingStartWidth
        if let header { state.header = header }
        if let held = state.header { effectiveHeader = effectiveHeader ?? held }
        if width > 0.5 {
            handoff = state
            return
        }
        state.outgoingClosed = true
        handoff = state
        let stateID = state.id
        DispatchQueue.main.async { [weak self] in
            self?.releaseHandoffIfIncomingAbsent(id: stateID)
        }
    }

    func applyIncomingReport(
        _ state: inout TrailingPanelHandoff, width: CGFloat, header: NSView?,
        target: CGFloat, effectiveWidth: inout CGFloat,
        effectiveHeader: inout NSView?,
        effectiveHeaderAlpha: inout CGFloat?
    ) {
        guard target > 0.5 else {
            handoff = nil
            effectiveWidth = width
            effectiveHeader = header
            effectiveHeaderAlpha = nil
            return
        }
        effectiveHeaderAlpha = min(1, max(0, width / target))
        if let drainFrom = state.drainFrom {
            if width > state.drainPanelWidth + 0.5 {
                handoff = nil
                effectiveWidth = width
                effectiveHeader = header
                effectiveHeaderAlpha = 1
                return
            }
            let ratio = state.drainPanelWidth > 0 ? min(1, max(0, width / state.drainPanelWidth)) : 0
            effectiveWidth = drainFrom * ratio
            // Keep the incoming panel's own progress denominator; changing to
            // the drain width here would make the title alpha jump.
            if let header { effectiveHeader = header }
            if width <= 0.5 {
                handoff = nil
                effectiveWidth = 0
                effectiveHeader = nil
                effectiveHeaderAlpha = 0
            } else {
                handoff = state
            }
            return
        }
        if width + 0.5 < state.lastIncomingWidth {
            // The incoming surface reversed. Drain the held slot with it
            // instead of snapping to the new visible width.
            state.drainFrom = appliedTrailingWidth >= 0 ? appliedTrailingWidth : state.outgoingStartWidth
            state.drainPanelWidth = max(0.5, state.lastIncomingWidth)
            handoff = state
            let ratio = state.drainPanelWidth > 0 ? min(1, max(0, width / state.drainPanelWidth)) : 0
            effectiveWidth = state.drainFrom! * ratio
            if let header { effectiveHeader = header }
            return
        }
        state.lastIncomingWidth = width
        if let header { state.header = header }
        let progress = target > 0 ? min(1, max(0, width / target)) : 0
        effectiveWidth = state.outgoingStartWidth + (target - state.outgoingStartWidth) * progress
        if let held = state.header { effectiveHeader = effectiveHeader ?? held }
        if target <= 0 || width >= target - 0.5 {
            handoff = nil
        } else {
            handoff = state
        }
    }

    func trailingTarget(for state: TrailingPanelHandoff) -> CGFloat {
        let preferred =
            state.incoming == .queue
            ? TrailingPanelMetrics.queuePreferredWidth
            : state.incomingPreferredWidth
        return TrailingPanelMetrics.width(preferred: preferred, available: chrome.view.bounds.width)
    }

    func beginHandoff(incoming: TrailingPanelSide, preferredWidth: CGFloat, outgoingStart: CGFloat) {
        handoffSequence &+= 1
        handoff = TrailingPanelHandoff(
            id: handoffSequence, incoming: incoming, incomingPreferredWidth: preferredWidth,
            outgoingStartWidth: max(0, outgoingStart), header: appliedTrailingHeader)
    }

    func releaseHandoffIfIncomingAbsent(id: UInt64) {
        guard let state = handoff, state.id == id else { return }
        switch state.incoming {
        case .queue:
            guard !playbackBar.isQueuePresented else { return }
        case .inspector:
            guard !split.isInspectorOccupyingTrailingEdge else { return }
        }
        // The outgoing surface may have reopened while this check was queued.
        guard !playbackBar.isQueuePresented, !split.isInspectorOccupyingTrailingEdge else { return }
        handoff = nil
        broadcastTrailingPanel(width: 0, header: nil)
    }

    func handleInspectorFinalizedClose() {
        if handoff?.incoming == .inspector { handoff = nil }
        guard !playbackBar.isQueuePresented else { return }
        // The close completion drains before this callback, so a queue that
        // was meant to follow is already presented. Otherwise no panel owns
        // the edge and any waiting handoff is stale.
        handoff = nil
        broadcastTrailingPanel(width: 0, header: nil)
    }

    func handleTrailingPanelIdle() {
        if handoff?.incoming == .queue { handoff = nil }
        guard !split.isInspectorOccupyingTrailingEdge, !playbackBar.isQueuePresented else {
            return
        }
        handoff = nil
        broadcastTrailingPanel(width: 0, header: nil)
    }

    func broadcastTrailingPanel(width: CGFloat, header: NSView?, headerAlpha: CGFloat? = nil) {
        let available = max(0, chrome.view.bounds.width)
        let visible = min(max(0, width), available)
        let previousAlpha = appliedTrailingHeaderAlpha ?? 1
        let nextAlpha = headerAlpha ?? 1
        guard
            abs(visible - appliedTrailingWidth) > 0.5
                || header !== appliedTrailingHeader
                || abs(nextAlpha - previousAlpha) > 0.01
        else { return }
        appliedTrailingWidth = visible
        appliedTrailingHeader = header
        appliedTrailingHeaderAlpha = headerAlpha
        playbackBar.setTrailingOcclusion(visible)
        chrome.setTrailingPanelOcclusion(visible)
        trailingPanelInsetHandler?(visible, header, headerAlpha)
    }

}
