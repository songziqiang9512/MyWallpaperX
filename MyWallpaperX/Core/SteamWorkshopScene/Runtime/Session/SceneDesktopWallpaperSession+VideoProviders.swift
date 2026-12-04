import QuartzCore

extension SceneDesktopWallpaperSession {
    func setPlaybackPaused(_ paused: Bool) {
        let paused = paused || !isOutputActive
        let hostTime = CACurrentMediaTime()
        let changesPlayback = paused != sceneClock.isPaused
        if changesPlayback {
            pausedFrameRetryDeadline = nil
            for surface in surfaces.values { surface.pendingPausedFrame = nil }
        }
#if DEBUG
        if launchContext != nil, paused != sceneClock.isPaused {
            NSLog(
                "MWX DEBUG SCENE: phase=playback-state requested=%@ timer=%@",
                paused ? "paused" : "resumed",
                frameTimer?.isValid == true ? "active" : "inactive"
            )
        }
#endif
        if paused {
            if !sceneClock.isPaused {
                sceneClock.pause(hostTime: hostTime)
                frameTimer?.invalidate()
                frameTimer = nil
                frameDriverDeadline = nil
            }
            videoTextureSourceRegistry?.pause(hostTime: hostTime)
            soundPlaybackRegistry?.pause()
            if changesPlayback, isVisible, isOutputActive,
               surfaces.values.contains(where: { $0.simulationFrame != nil && !$0.didSubmitSimulationFrame }) {
                startFrameDriver()
            }
        } else {
            guard sceneClock.isPaused else { return }
            sceneClock.resume(hostTime: hostTime)
            videoTextureSourceRegistry?.resume(hostTime: hostTime)
            if isVisible { soundPlaybackRegistry?.resume() }
            if launchContext != nil {
                startFrameDriver()
            }
        }
    }
}
