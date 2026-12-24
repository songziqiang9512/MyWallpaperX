import AppKit
import QuartzCore
import simd

extension SceneDesktopWallpaperSession {
    /// Prepare the physical stream and its shared script input surface from the
    /// same routing pass. A failed script snapshot can return the drained edges.
    func prepareSceneScriptCursorBatch(
        launchContext: SceneDesktopWallpaperLaunchContext,
        timing: SceneFrameTiming,
        preliminaryForSceneScript: SceneDynamicSnapshot,
        descriptor: SceneRenderDescriptor,
        layersByID: [Int: SceneRenderDescriptor.Layer],
        staticWorldFrames: [Int: simd_float4x4],
        dynamicLayerIDs: Set<Int>,
        perspectiveReplayRootIDs: Set<Int>,
        puppetPoseFrames: [CGDirectDisplayID: ScenePuppetScriptPoseFrame],
        worldFramesBySurface: inout [CGDirectDisplayID: [Int: simd_float4x4]]
    ) -> (batch: SceneScriptCursorFrameBatch, surfaceID: CGDirectDisplayID?, surface: SceneScriptSurfaceInput?,
          drainedEvents: [CGDirectDisplayID: SceneSurfacePointerEventBatch]) {
        let program = launchContext.sceneScriptCursorProgram
        let edge = program.edgeStateSnapshot()
        let monitorsPrimaryButton = localPointerEventMonitor != nil || globalPointerEventMonitor != nil
        let displayIDs = surfaces.keys.sorted()
        typealias Projection = (id: CGDirectDisplayID, pointer: SceneSurfacePointerEvent)
        // Draining in display order keeps each timestamp's projections ordered.
        // Repeated events on one display overwrite its last slot, not its peers.
        func store(_ event: SceneSurfacePointerEvent, for id: CGDirectDisplayID, in row: inout [Projection]) {
            if row.last?.id == id { row.removeLast() }
            row.append((id, event))
        }
        var groups: [Double: [Projection]] = [:]
        var current: [Projection] = []
        current.reserveCapacity(displayIDs.count)
        var drainedEvents: [CGDirectDisplayID: SceneSurfacePointerEventBatch] = [:]
        var overflowed = false
        for displayID in displayIDs {
            guard let view = surfaces[displayID]?.metalView else { continue }
            let drained = view.drainSceneScriptPointerEvents()
            if drained.overflowed || !drained.events.isEmpty {
                drainedEvents[displayID] = drained
            }
            overflowed = overflowed || drained.overflowed
            if !overflowed && !drained.events.isEmpty {
                for event in drained.events {
                    store(event, for: displayID, in: &groups[event.timestamp, default: []])
                }
                overflowed = groups.count > SceneSurfacePointerEventBuffer.maximumEventCount
            }
            let pointer = view.pointerState
            current.append((displayID, .init(
                normalizedPosition: pointer.sceneScriptCurrent,
                isInside: pointer.isInside,
                primaryButtonIsDown: pointer.sceneScriptPrimaryButtonIsDown
            )))
        }
        var capturedSurfaceID = edge.capturedSurfaceID
        var frameSurfaceID = capturedSurfaceID.flatMap { id in current.first { $0.id == id }?.id }
        var captureCandidates = Set(edge.capturedHits.keys)
        var previousSurfaceID = edge.previousSurfaceID
        var wasDown = edge.previousPrimaryButtonIsDown
        var samples: [SceneScriptCursorFrameSample] = []
        // All input consumers share the caller's pre-script phase. Resolve a
        // demanded surface once, including a camera-only leaving surface.
        func worldFrames(
            for displayID: CGDirectDisplayID,
            view: SceneMetalView,
            requiresOwnerProjections: Bool
        ) -> [Int: simd_float4x4] {
            if let cached = worldFramesBySurface[displayID] { return cached }
            let pose = puppetPoseFrames[displayID]
            if let prepared = pose?.worldFrames, !prepared.isEmpty { return prepared }
            guard view.requiresSceneScriptCameraWorldFrames || requiresOwnerProjections else { return [:] }
            let resolved = view.sceneScriptCursorWorldFrames(
                dynamicValues: preliminaryForSceneScript,
                descriptor: descriptor, layersByID: layersByID,
                staticWorldFrames: staticWorldFrames, dynamicLayerIDs: dynamicLayerIDs,
                puppetAttachmentFrames: pose?.attachmentFrames ?? .empty)
            worldFramesBySurface[displayID] = resolved
            return resolved
        }
        var previousInput: SceneSurfacePointerEvent?
        func route(_ group: [Projection]) {
            let selected = capturedSurfaceID.flatMap { id in group.first { $0.id == id } }
                ?? group.first { $0.pointer.isInside }
                ?? previousSurfaceID.flatMap { id in group.first { $0.id == id } }
                ?? group.first
            guard let selected, let view = surfaces[selected.id]?.metalView else { return }
            let displayID = selected.id
            var pointer = selected.pointer
            if monitorsPrimaryButton && !pointer.hasPrimaryButtonEdge && !overflowed {
                pointer.primaryButtonIsDown = wasDown
            }
            var input = pointer
            input.timestamp = 0
            input.hasPrimaryButtonEdge = false
            if previousInput == input && previousSurfaceID == displayID { return }
            previousInput = input
            let leavingSurface = previousSurfaceID.flatMap { previousID -> SceneScriptSurfaceInput? in
                guard previousID != displayID,
                      var previousPointer = group.first(where: { $0.id == previousID })?.pointer,
                      let previousView = surfaces[previousID]?.metalView else { return nil }
                previousPointer.primaryButtonIsDown = pointer.primaryButtonIsDown
                return previousView.sceneScriptSurfaceInput(
                    pointer: previousPointer, timing: timing,
                    dynamicValues: preliminaryForSceneScript,
                    descriptor: descriptor, layersByID: layersByID,
                    worldFrames: worldFrames(
                        for: previousID, view: previousView,
                        requiresOwnerProjections: false)
                )
            }
            let sample = view.sceneScriptCursorFrameSample(
                pointer: pointer, surfaceID: displayID,
                leavingSurface: leavingSurface,
                ownerLayerIDs: program.ownerLayerIDs,
                capturedOwnerLayerIDs: captureCandidates,
                timing: timing,
                dynamicValues: preliminaryForSceneScript,
                descriptor: descriptor, layersByID: layersByID,
                perspectiveReplayRootIDs: perspectiveReplayRootIDs,
                worldFrames: worldFrames(
                    for: displayID, view: view,
                    requiresOwnerProjections:
                        !(pointer.isInside ? program.ownerLayerIDs : captureCandidates).isEmpty)
            )
            samples.append(sample)
            if pointer.primaryButtonIsDown && !wasDown && !sample.hits.isEmpty {
                captureCandidates = program.activeCaptureLayerIDs(in: sample.hits)
                if !captureCandidates.isEmpty {
                    capturedSurfaceID = displayID
                    if frameSurfaceID == nil { frameSurfaceID = displayID }
                }
            } else if !pointer.primaryButtonIsDown {
                capturedSurfaceID = nil
                captureCandidates = []
            }
            wasDown = pointer.primaryButtonIsDown
            previousSurfaceID = displayID
        }
        // Replay one ordered physical stream, including its final poll.
        // A rejected batch only rebases to the poll.
        if !overflowed {
            for timestamp in groups.keys.sorted() {
                if let group = groups[timestamp] { route(group) }
            }
        }
        route(current)
        if frameSurfaceID == nil {
            frameSurfaceID = displayIDs.count == 1
                ? displayIDs.first : current.first { $0.pointer.isInside }?.id
        }
        let surface: SceneScriptSurfaceInput?
        if let displayID = frameSurfaceID,
           var pointer = current.first(where: { $0.id == displayID })?.pointer,
           let view = surfaces[displayID]?.metalView {
            // Supply the same button level to value callbacks, even when the
            // polled position (or its display) differs from the last edge.
            if monitorsPrimaryButton && !overflowed {
                pointer.primaryButtonIsDown = wasDown
            }
            if previousSurfaceID == displayID, previousInput == pointer {
                surface = samples.last?.surface
            } else {
                surface = view.sceneScriptSurfaceInput(
                    pointer: pointer, timing: timing,
                    dynamicValues: preliminaryForSceneScript,
                    descriptor: descriptor, layersByID: layersByID,
                    worldFrames: worldFrames(for: displayID, view: view, requiresOwnerProjections: false)
                )
            }
        } else {
            surface = nil
        }
        return (.init(samples: samples, overflowed: overflowed), frameSurfaceID, surface, drainedEvents)
    }

    func restoreSceneScriptCursorEvents(
        _ drainedEvents: [CGDirectDisplayID: SceneSurfacePointerEventBatch]
    ) {
        for (displayID, events) in drainedEvents {
            surfaces[displayID]?.metalView.restoreSceneScriptPointerEvents(events)
        }
    }
}
