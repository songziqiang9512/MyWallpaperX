"""Execute the common Host cursor queue with real Swift/QuickJS dispatch."""
from pathlib import Path
import json
import subprocess
import tempfile
import unittest
from script.tests.support.scene_vector_vm_test_support import compile_vector_harness, ROOT
from script.tests.scene.test_scene_cursor_owner_transaction import CURSOR_HARNESS_COMMON

SCENE = ROOT / 'MyWallpaperX/Core/SteamWorkshopScene'
POSE_FRAME = "Runtime/Session/SceneDesktopWallpaperSession+SurfacePuppetBones.swift"
SUPPORT = r'''
import AppKit
import simd
struct ScenePuppetPlaybackState { struct PoseConfiguration {} }
func cursorWorldFrames(_ marker:Float) -> [Int:simd_float4x4] {
    var frame = matrix_identity_float4x4
    frame.columns.3.x = marker
    return [1:frame]
}
func cursorAttachmentFrames(_ marker:Float) -> ScenePuppetAttachmentFrameSnapshot {
    .init(framesByParentLayerID:[7:["camera":cursorWorldFrames(marker)[1]!]])
}
final class SceneMetalView {
    let identity:UInt32
    init(_ identity:UInt32 = 10) { self.identity = identity }
    var worldResolveCount = 0
    var frameMarker: Float = 31
    var consumedFrameMarkers: [Float] = []
    var surfaceInputFrameMarkers: [Float] = []
    var resolvedAttachmentMarkers: [Float] = []
    var requiresSceneScriptCameraWorldFrames = false
    var hitIDs: Set<Int> = [1]
    func sceneScriptCursorWorldFrames(dynamicValues:SceneDynamicSnapshot,
        descriptor:SceneRenderDescriptor,layersByID:[Int:SceneRenderDescriptor.Layer],
        staticWorldFrames:[Int:simd_float4x4],dynamicLayerIDs:Set<Int>,
        puppetAttachmentFrames:ScenePuppetAttachmentFrameSnapshot) -> [Int:simd_float4x4] {
        worldResolveCount += 1
        let attachmentMarker = puppetAttachmentFrames.frame(parentLayerID:7,attachmentName:"camera")?.columns.3.x
        resolvedAttachmentMarkers.append(attachmentMarker ?? -1)
        return cursorWorldFrames(attachmentMarker ?? frameMarker)
    }
    var pointerState = SceneSurfacePointerState()
    var events = SceneSurfacePointerEventBuffer()
    func drainSceneScriptPointerEvents() -> SceneSurfacePointerEventBatch { events.drain() }
    func restoreSceneScriptPointerEvents(_ batch:SceneSurfacePointerEventBatch) { events.restore(batch) }
    func sceneScriptSurfaceInput(pointer:SceneSurfacePointerEvent,timing:SceneFrameTiming,
        dynamicValues:SceneDynamicSnapshot,descriptor:SceneRenderDescriptor,
        layersByID:[Int:SceneRenderDescriptor.Layer],worldFrames:[Int:simd_float4x4]) -> SceneScriptSurfaceInput? {
        let marker = worldFrames[1]?.columns.3.x ?? -1
        surfaceInputFrameMarkers.append(marker)
        return .init(canvasSize:.init(100,100),screenSize:.init(Double(identity),100),
            cursorWorldPosition:.init(Double(pointer.normalizedPosition.x),Double(marker),0),
            cursorScreenPosition:.init(Double(pointer.normalizedPosition.x),0),cursorLeftDown:pointer.primaryButtonIsDown)
    }
    func sceneScriptCursorFrameSample(pointer:SceneSurfacePointerEvent,surfaceID:UInt32,leavingSurface:SceneScriptSurfaceInput?,
        ownerLayerIDs:Set<Int>,capturedOwnerLayerIDs:Set<Int>,timing:SceneFrameTiming,
        dynamicValues:SceneDynamicSnapshot,descriptor:SceneRenderDescriptor,
        layersByID:[Int:SceneRenderDescriptor.Layer],perspectiveReplayRootIDs:Set<Int>,
        worldFrames:[Int:simd_float4x4]
    ) -> SceneScriptCursorFrameSample {
        consumedFrameMarkers.append(worldFrames[1]?.columns.3.x ?? -1)
        let projectedOwners = pointer.isInside ? ownerLayerIDs : capturedOwnerLayerIDs
        let position = SIMD3(Double(pointer.normalizedPosition.x),0,0)
        let projections = Dictionary(uniqueKeysWithValues: projectedOwners.intersection(hitIDs).map { id in
            (id, SceneScriptCursorHit(layerID:id,worldPosition:position,localPosition:position))
        })
        return .init(hits:pointer.isInside ? projections : [:],ownerProjections:projections,
            pointerPosition:pointer.normalizedPosition,primaryButtonIsDown:pointer.primaryButtonIsDown,
            surface:sceneScriptSurfaceInput(pointer:pointer,timing:timing,
                dynamicValues:dynamicValues,descriptor:descriptor,layersByID:layersByID,
                worldFrames:worldFrames),surfaceID:surfaceID,leavingSurface:leavingSurface)
    }
}
struct SceneDesktopWallpaperLaunchContext { let sceneScriptCursorProgram:SceneScriptCursorProgram }
final class SceneDesktopWallpaperSession {
    struct Surface { let metalView:SceneMetalView }
    enum PointerSource { case edge, movement, poll }
    var surfaces:[UInt32:Surface] = [20:.init(metalView:.init(20)),10:.init(metalView:.init())]
    var localPointerEventMonitor:Bool?
    var globalPointerEventMonitor:Bool?
    var frameSurfaceID:UInt32?
    var frameSurface:SceneScriptSurfaceInput?
    func feed(_ time:Double,_ down:Bool,inside:UInt32,position:Float=0.2,source:PointerSource = .edge) {
        for (id,surface) in surfaces {
            let x:Float = id == inside ? position : 2
            _ = surface.metalView.pointerState.apply(.init(current:.init(x,0),isInside:id == inside,isPrimaryButtonDown:down))
            if source != .poll {
                surface.metalView.events.append(.init(normalizedPosition:.init(x,0),isInside:id == inside,
                    primaryButtonIsDown:down,hasPrimaryButtonEdge:source == .edge,timestamp:time))
            }
        }
    }
    func prepare(_ program:SceneScriptCursorProgram,failed:Bool=false,
        puppetAttachmentFramesBySurface:[UInt32:ScenePuppetAttachmentFrameSnapshot]=[:]) -> SceneScriptCursorFrameBatch {
        var worldFramesBySurface: [UInt32:[Int:simd_float4x4]] = [:]
        return prepare(program,failed:failed,puppetAttachmentFramesBySurface:puppetAttachmentFramesBySurface,
            worldFramesBySurface:&worldFramesBySurface)
    }
    func prepare(_ program:SceneScriptCursorProgram,failed:Bool=false,
        puppetAttachmentFramesBySurface:[UInt32:ScenePuppetAttachmentFrameSnapshot]=[:],
        worldFramesBySurface:inout [UInt32:[Int:simd_float4x4]]) -> SceneScriptCursorFrameBatch {
        let poses = puppetAttachmentFramesBySurface.mapValues { attachments in
            ScenePuppetScriptPoseFrame(posesByLayerID: [:], attachmentFrames: attachments, worldFrames: [:])
        }
        return prepare(program,failed:failed,poses:poses,worldFramesBySurface:&worldFramesBySurface)
    }
    func prepare(_ program:SceneScriptCursorProgram,failed:Bool=false,
        poses:[UInt32:ScenePuppetScriptPoseFrame],worldFramesBySurface:inout [UInt32:[Int:simd_float4x4]])
        -> SceneScriptCursorFrameBatch {
        let prepared = prepareSceneScriptCursorBatch(launchContext:.init(sceneScriptCursorProgram:program),
            timing:.init(wallDate:Date(timeIntervalSince1970:0),simulationFrameTime:0.016,sceneTime:1),
            preliminaryForSceneScript:.empty(frameIndex:0),descriptor:.init(layers:[]),layersByID:[:],
            staticWorldFrames:[:],dynamicLayerIDs:[],perspectiveReplayRootIDs:[],
            puppetPoseFrames:poses,worldFramesBySurface:&worldFramesBySurface)
        if failed {
            restoreSceneScriptCursorEvents(prepared.drainedEvents)
            return .init(samples:[],overflowed:false)
        }
        frameSurfaceID = prepared.surfaceID
        frameSurface = prepared.surface
        return prepared.batch
    }
}
'''
CHECKS = r'''
        let script = """
          let down=0,up=0,click=0;
          function publish(){thisLayer.origin=new Vec3(down,up,click);}
          export function cursorDown(e){down++;publish();}
          export function cursorUp(e){up++;publish();}
          export function cursorClick(e){click++;publish();}
        """
        let denseHost = SceneDesktopWallpaperSession()
        let (dense,_) = try make([(.origin,script)])
        for i in 0..<64 { denseHost.feed(Double(i),i%2 == 0,inside:10) }
        let denseBatch = denseHost.prepare(dense)
        let denseView = denseHost.surfaces[10]!.metalView
        out["denseEvents"] = denseBatch.samples.count
        out["denseResolves"] = denseView.worldResolveCount
        out["denseFrameMarkers"] = denseView.consumedFrameMarkers
        out["unusedSurfaceResolves"] = denseHost.surfaces[20]!.metalView.worldResolveCount
        denseView.frameMarker = 47
        denseView.consumedFrameMarkers = []
        denseHost.feed(100,true,inside:10);denseHost.feed(101,false,inside:10)
        _ = denseHost.prepare(dense)
        out["nextBatchResolves"] = denseView.worldResolveCount
        out["nextFrameMarkers"] = denseView.consumedFrameMarkers
        _ = denseHost.prepare(dense,failed:true)
        out["failedSnapshotResolves"] = denseView.worldResolveCount
        let (noOwners,_) = try make([])
        _ = denseHost.prepare(noOwners)
        out["noOwnerResolves"] = denseView.worldResolveCount
        denseHost.feed(102,false,inside:99)
        _ = denseHost.prepare(dense)
        out["outsideIdleResolves"] = denseView.worldResolveCount
        let entryHost = SceneDesktopWallpaperSession()
        entryHost.feed(1,false,inside:99);entryHost.feed(2,false,inside:10)
        _ = entryHost.prepare(dense)
        out["outsideThenEntryResolves"] = entryHost.surfaces[10]!.metalView.worldResolveCount
        out["outsideThenEntryFrames"] = entryHost.surfaces[10]!.metalView.consumedFrameMarkers
        let cameraHost = SceneDesktopWallpaperSession()
        let camera10 = cameraHost.surfaces[10]!.metalView
        let camera20 = cameraHost.surfaces[20]!.metalView
        camera10.requiresSceneScriptCameraWorldFrames = true
        camera20.requiresSceneScriptCameraWorldFrames = true
        camera10.frameMarker = 71;camera20.frameMarker = 83
        cameraHost.feed(5000,false,inside:10)
        _ = dispatch(noOwners,cameraHost.prepare(noOwners).samples)
        noOwners.finalizeLayerMutations(committing:true)
        camera10.frameMarker = 97;camera20.frameMarker = 113
        camera10.surfaceInputFrameMarkers = []
        cameraHost.feed(5001,true,inside:20);cameraHost.feed(5002,false,inside:20)
        let cameraFailed = cameraHost.prepare(noOwners,failed:true)
        out["cameraFailedResolveCounts"] = [camera10.worldResolveCount,camera20.worldResolveCount]
        out["cameraFailedHasNoSamples"] = cameraFailed.samples.isEmpty
        let cameraBatch = cameraHost.prepare(noOwners)
        out["cameraNoOwnerSurfaces"] = cameraBatch.samples.compactMap(\.surfaceID)
        out["cameraNoOwnerWorldMarkers"] = cameraBatch.samples.compactMap { $0.surface?.cursorWorldPosition.y }
        out["cameraLeavingWorldMarkers"] = cameraBatch.samples.compactMap { $0.leavingSurface?.cursorWorldPosition.y }
        out["cameraNoOwnerResolveCounts"] = [camera10.worldResolveCount,camera20.worldResolveCount]
        out["cameraLeavingInputMarkers"] = camera10.surfaceInputFrameMarkers
        out["cameraActiveInputMarkers"] = camera20.surfaceInputFrameMarkers
        let attachmentHost = SceneDesktopWallpaperSession()
        let (attachmentProgram,_) = try make([])
        let attachment10 = attachmentHost.surfaces[10]!.metalView
        let attachment20 = attachmentHost.surfaces[20]!.metalView
        attachment10.requiresSceneScriptCameraWorldFrames = true
        attachment20.requiresSceneScriptCameraWorldFrames = true
        attachmentHost.feed(9000,false,inside:10)
        let initialAttachmentBatch = attachmentHost.prepare(attachmentProgram,
            puppetAttachmentFramesBySurface:[10:cursorAttachmentFrames(211),20:cursorAttachmentFrames(239)])
        _ = dispatch(attachmentProgram,initialAttachmentBatch.samples)
        attachmentProgram.finalizeLayerMutations(committing:true)
        attachmentHost.feed(9001,true,inside:20);attachmentHost.feed(9002,false,inside:20)
        let attachmentBatch = attachmentHost.prepare(attachmentProgram,
            puppetAttachmentFramesBySurface:[10:cursorAttachmentFrames(251),20:cursorAttachmentFrames(277)])
        out["surface10AttachmentMarkers"] = attachment10.resolvedAttachmentMarkers
        out["surface20AttachmentMarkers"] = attachment20.resolvedAttachmentMarkers
        out["attachmentActiveWorldMarkers"] = attachmentBatch.samples.compactMap { $0.surface?.cursorWorldPosition.y }
        out["attachmentLeavingWorldMarkers"] = attachmentBatch.samples.compactMap { $0.leavingSurface?.cursorWorldPosition.y }
        out["attachmentResolveCounts"] = [attachment10.worldResolveCount,attachment20.worldResolveCount]
        let seededHost = SceneDesktopWallpaperSession()
        let (seedProgram,_) = try make([])
        let seeded10 = seededHost.surfaces[10]!.metalView
        let seeded20 = seededHost.surfaces[20]!.metalView
        seeded10.requiresSceneScriptCameraWorldFrames = true
        seeded20.requiresSceneScriptCameraWorldFrames = true
        var phaseWorlds: [UInt32:[Int:simd_float4x4]] = [10:cursorWorldFrames(151),20:cursorWorldFrames(179)]
        seededHost.feed(6000,true,inside:10);seededHost.feed(6001,false,inside:20)
        let seededBatch = seededHost.prepare(seedProgram,worldFramesBySurface:&phaseWorlds)
        out["seededWorldMarkers"] = seededBatch.samples.compactMap { $0.surface?.cursorWorldPosition.y }
        out["seededLeavingWorldMarkers"] = seededBatch.samples.compactMap { $0.leavingSurface?.cursorWorldPosition.y }
        seeded10.frameMarker = 171;seeded20.frameMarker = 189
        let samePhaseBatch = seededHost.prepare(seedProgram,worldFramesBySurface:&phaseWorlds)
        out["samePhaseWorldMarkers"] = samePhaseBatch.samples.compactMap { $0.surface?.cursorWorldPosition.y }
        out["seededResolveCounts"] = [seeded10.worldResolveCount,seeded20.worldResolveCount]
        seededHost.feed(6002,true,inside:10);seededHost.feed(6003,false,inside:20)
        let refreshedBatch = seededHost.prepare(seedProgram)
        out["refreshedWorldMarkers"] = refreshedBatch.samples.compactMap { $0.surface?.cursorWorldPosition.y }
        out["refreshedLeavingWorldMarkers"] = refreshedBatch.samples.compactMap { $0.leavingSurface?.cursorWorldPosition.y }
        out["refreshedResolveCounts"] = [seeded10.worldResolveCount,seeded20.worldResolveCount]
        let preparedHost = SceneDesktopWallpaperSession()
        let (preparedProgram,_) = try make([])
        preparedHost.surfaces[10]!.metalView.requiresSceneScriptCameraWorldFrames = true
        preparedHost.surfaces[20]!.metalView.requiresSceneScriptCameraWorldFrames = true
        let preparedPose = ScenePuppetScriptPoseFrame(posesByLayerID: [:],
            attachmentFrames: cursorAttachmentFrames(230), worldFrames: cursorWorldFrames(130))
        let attachmentOnly = ScenePuppetScriptPoseFrame(posesByLayerID: [:],
            attachmentFrames: cursorAttachmentFrames(250), worldFrames: [:])
        var fallbackWorlds: [UInt32:[Int:simd_float4x4]] = [:]
        preparedHost.feed(6100,true,inside:10);preparedHost.feed(6101,false,inside:20)
        let preparedBatch = preparedHost.prepare(preparedProgram,
            poses:[10:preparedPose,20:attachmentOnly],worldFramesBySurface:&fallbackWorlds)
        out["preparedPuppetWorlds"] = preparedBatch.samples.compactMap { $0.surface?.cursorWorldPosition.y }
        out["preparedLeavingWorlds"] = preparedBatch.samples.compactMap { $0.leavingSurface?.cursorWorldPosition.y }
        out["preparedPuppetFallbackKeys"] = fallbackWorlds.keys.sorted()
        out["preparedPuppetResolveCounts"] = [preparedHost.surfaces[10]!.metalView.worldResolveCount,
                                                preparedHost.surfaces[20]!.metalView.worldResolveCount]
        let emptySeedHost = SceneDesktopWallpaperSession()
        emptySeedHost.surfaces.removeValue(forKey:20)
        emptySeedHost.surfaces[10]!.metalView.requiresSceneScriptCameraWorldFrames = true
        var emptySeed: [UInt32:[Int:simd_float4x4]] = [10:[:]]
        emptySeedHost.feed(7000,true,inside:10);emptySeedHost.feed(7001,false,inside:10)
        let emptySeedBatch = emptySeedHost.prepare(seedProgram,worldFramesBySurface:&emptySeed)
        out["emptySeedResolveCount"] = emptySeedHost.surfaces[10]!.metalView.worldResolveCount
        out["emptySeedWorldMarkers"] = emptySeedBatch.samples.compactMap { $0.surface?.cursorWorldPosition.y }
        let noOwner2DHost = SceneDesktopWallpaperSession()
        noOwner2DHost.feed(8000,false,inside:10);noOwner2DHost.feed(8001,false,inside:20)
        let noOwner2DBatch = noOwner2DHost.prepare(seedProgram)
        out["noOwner2DResolveCounts"] = noOwner2DHost.surfaces.keys.sorted().map { noOwner2DHost.surfaces[$0]!.metalView.worldResolveCount }
        out["noOwner2DWorldMarkers"] = noOwner2DBatch.samples.compactMap { $0.surface?.cursorWorldPosition.y }
        let host = SceneDesktopWallpaperSession()
        let (multi,_) = try make([(.origin,script)])
        host.feed(1,true,inside:10);host.feed(2,false,inside:10)
        let firstBatch = host.prepare(multi)
        out["multiRapid"] = values(dispatch(multi,firstBatch.samples))
        out["multiRapidSurfaces"] = firstBatch.samples.compactMap(\.surfaceID)
        multi.finalizeLayerMutations(committing:true)
        host.feed(3,true,inside:20);host.feed(4,false,inside:20)
        out["secondSurface"] = values(dispatch(multi,host.prepare(multi).samples))
        multi.finalizeLayerMutations(committing:true)
        let (drag,_) = try make([(.origin,script)])
        host.feed(5,true,inside:10)
        _ = dispatch(drag,host.prepare(drag).samples);drag.finalizeLayerMutations(committing:true)
        out["capturedSurface"] = drag.edgeStateSnapshot().capturedSurfaceID ?? 0
        host.feed(6,true,inside:20);host.feed(7,false,inside:20)
        let cross = host.prepare(drag)
        out["crossSurfaces"] = cross.samples.compactMap(\.surfaceID)
        out["crossOrdinaryScreen"] = host.frameSurface?.screenSize.x ?? 0
        out["crossOrdinaryPositionX"] = host.frameSurface?.cursorWorldPosition.x ?? 0
        out["crossPositions"] = cross.samples.map { Double($0.pointerPosition!.x) }
        out["crossDrag"] = values(dispatch(drag,cross.samples))
        drag.finalizeLayerMutations(committing:true)
        out["captureReleased"] = drag.edgeStateSnapshot().capturedSurfaceID == nil
        let newCaptureHost = SceneDesktopWallpaperSession()
        let (newCapture,_) = try make([(.origin,script)])
        newCaptureHost.feed(12,true,inside:20);newCaptureHost.feed(13,false,inside:10)
        _ = newCaptureHost.prepare(newCapture)
        out["newPressScreen"] = newCaptureHost.frameSurfaceID ?? 0
        out["newPressOrdinaryScreen"] = newCaptureHost.frameSurface?.screenSize.x ?? 0
        newCaptureHost.feed(14,false,inside:99,source:.poll)
        _ = newCaptureHost.prepare(newCapture)
        out["outsideHasOrdinarySurface"] = newCaptureHost.frameSurface != nil
        let buttonScript = """
          let trace=0, releaseX=0;
          function report(e,kind,held) {
              if (input.cursorLeftDown !== held) throw Error('wrong button level');
              trace=trace*10+kind;
              thisLayer.origin=new Vec3(trace,e.localPosition.x,input.cursorWorldPosition.x);
          }
          export function cursorDown(e){report(e,1,true);}
          export function cursorUp(e){releaseX=e.localPosition.x;report(e,2,false);}
          export function cursorClick(e){
              if (e.localPosition.x !== releaseX) throw Error('click moved from release');
              report(e,3,false);
          }
        """
        func buttonFrame(_ host:SceneDesktopWallpaperSession,_ program:SceneScriptCursorProgram) -> [String:Any] {
            let result = dispatch(program,host.prepare(program).samples)
            program.finalizeLayerMutations(committing:true)
            let edge = program.edgeStateSnapshot()
            return ["callbacks":values(result),"failures":result.failures.values.map(\.code).sorted(),
                "capture":edge.capturedSurfaceID ?? 0,"held":edge.previousPrimaryButtonIsDown]
        }
        for (monitor,releaseDisplay) in [("local",UInt32(10)),("global",UInt32(20))] {
            let monitored = SceneDesktopWallpaperSession()
            if monitor == "local" { monitored.localPointerEventMonitor = true }
            else { monitored.globalPointerEventMonitor = true }
            let (program,_) = try make([(.origin,buttonScript)])
            monitored.feed(9.95,monitor == "global",inside:10,position:0.75,source:.poll)
            let before = buttonFrame(monitored,program)
            monitored.feed(10,true,inside:10,position:-0.5)
            if monitor == "global" {
                monitored.feed(10.01,false,inside:10,position:0.75,source:.movement)
            }
            monitored.feed(10.02,false,inside:10,position:0.75,source:.poll)
            let pressed = buttonFrame(monitored,program)
            monitored.feed(10.20,false,inside:10,position:0.75,source:.poll)
            let held = buttonFrame(monitored,program)
            monitored.feed(10.45,false,inside:releaseDisplay,position:-0.5)
            monitored.feed(10.46,true,inside:10,position:0.75,source:.poll)
            let released = buttonFrame(monitored,program)
            out["monitoredButton-\(monitor)"] = ["before":before,"pressed":pressed,"held":held,
                "released":released,"after":buttonFrame(monitored,program)]
        }
        let polling = SceneDesktopWallpaperSession()
        let (pollingProgram,_) = try make([(.origin,buttonScript)])
        polling.feed(10,true,inside:10,position:-0.5,source:.poll)
        let polledPress = buttonFrame(polling,pollingProgram)
        polling.feed(10.45,false,inside:10,position:-0.5,source:.poll)
        out["polledButton"] = ["pressed":polledPress,"released":buttonFrame(polling,pollingProgram)]
        // Value callbacks use the phase's shared Surface input, not a cursor
        // callback's event payload. Read through the real QuickJS `input` host.
        let ordinarySource = """
          export function update(value) {
              return new Vec3(input.cursorLeftDown ? 1 : 0,
                              input.cursorScreenPosition.x, engine.screenResolution.x);
          }
        """
        let (_,ordinaryOwners) = try make([(.origin,ordinarySource)])
        let ordinary = ordinaryOwners[0]
        func ordinaryUpdate(_ host: SceneDesktopWallpaperSession) throws -> [Double] {
            let result = try ordinary.evaluate(input: .vector3(0,0,0),
                frame: .init(replacingSurfaceOf: frame, with: host.frameSurface),
                scriptPropertiesJSON: "{}", userPropertiesJSON: "{}", expectedGeneration: 1,
                interruptBudget: nil).get()
            guard case let .vector3(x,y,z) = result.value else { preconditionFailure("ordinary value") }
            return [x,y,z]
        }
        var ordinaryRows: [String:[Double]] = [:]
        for (monitor, peer) in [("local",false),("global",true),("poll",false)] {
            let host = SceneDesktopWallpaperSession()
            if monitor == "local" { host.localPointerEventMonitor = true }
            if monitor == "global" { host.globalPointerEventMonitor = true }
            let (program,_) = try make([(.origin,buttonScript)])
            host.feed(1,true,inside:10,position:-0.5,source:monitor == "poll" ? .poll : .edge)
            if monitor != "poll" { host.feed(2,false,inside:10,position:0.75,source:.poll) }
            _ = buttonFrame(host,program)
            ordinaryRows["\(monitor)-press"] = try ordinaryUpdate(host)
            if peer {
                host.feed(3,false,inside:20,position:0.2,source:.movement)
                _ = buttonFrame(host,program)
                ordinaryRows["\(monitor)-captured-peer"] = try ordinaryUpdate(host)
            }
            host.feed(4,false,inside:peer ? 20 : 10,position:-0.5,
                source:monitor == "poll" ? .poll : .edge)
            if monitor != "poll" { host.feed(5,true,inside:10,position:0.5,source:.poll) }
            _ = buttonFrame(host,program)
            ordinaryRows["\(monitor)-release"] = try ordinaryUpdate(host)
        }
        let overflowHost = SceneDesktopWallpaperSession()
        overflowHost.localPointerEventMonitor = true
        let (overflowProgram,_) = try make([(.origin,buttonScript)])
        overflowHost.feed(1,true,inside:10,position:-0.5)
        _ = buttonFrame(overflowHost,overflowProgram)
        for i in 0...512 { overflowHost.feed(Double(i + 2),false,inside:10,position:0.25,source:.movement) }
        let overflowBatch = overflowHost.prepare(overflowProgram)
        precondition(overflowBatch.overflowed)
        ordinaryRows["overflow-rebases-poll"] = try ordinaryUpdate(overflowHost)
        out["ordinaryButtonAuthority"] = ordinaryRows
        // An old failed owner still has projected geometry but no cursor authority.
        var disabledRoute: [String:Any] = [:]
        for mode in ["failedOnly", "sameLayerPeer", "activeFirst", "failsInBatch", "uninitializedPeer"] {
            let router = SceneDesktopWallpaperSession()
            router.localPointerEventMonitor = true
            let bad = "export function cursorDown(e) { throw Error('failed owner'); }"
            let peer = """
               export function cursorMove(e) { thisLayer.origin=new Vec3(4,engine.screenResolution.x,e.localPosition.x); }
               export function cursorEnter(e) { thisLayer.origin=new Vec3(5,engine.screenResolution.x,e.localPosition.x); }
               export function cursorDown(e) { thisLayer.origin=new Vec3(6,engine.screenResolution.x,e.localPosition.x); }
               export function cursorUp(e) { thisLayer.origin=new Vec3(7,engine.screenResolution.x,e.localPosition.x); }
               """
            let sameLayer = mode == "sameLayerPeer" || mode == "uninitializedPeer"
            let dormant = """
               let initialized=false;
               export function init(v) { initialized=true; return v; }
               export function cursorClick(e) {
                   if (!initialized) throw Error('cursor ran before init');
                   thisLayer.origin=new Vec3(8,engine.screenResolution.x,e.localPosition.x);
               }
               """
            let sources:[(SceneDynamicLayerField,String)] = sameLayer
                ? [(.origin,bad),(.scale,mode == "uninitializedPeer" ? dormant : peer)]
                : [(.origin,mode == "activeFirst" ? peer : bad),(.origin,peer)]
            let (program,owners) = try make(sources, borrowed:mode == "uninitializedPeer", separateLayers:!sameLayer)
            router.surfaces[20]!.metalView.hitIDs = sameLayer ? [1] : [2]
            var firstFailures:[String] = []
            if mode == "failedOnly" || mode == "sameLayerPeer" || mode == "uninitializedPeer" {
                router.feed(130,true,inside:10,position:-0.5)
                let first = dispatch(program,router.prepare(program).samples)
                firstFailures = first.failures.values.map(\.code).sorted()
                program.finalizeLayerMutations(committing:true)
                let releaseDisplay:UInt32 = mode == "uninitializedPeer" ? 99 : 10
                router.feed(131,false,inside:releaseDisplay,position:-0.5)
                _ = dispatch(program,router.prepare(program).samples)
                program.finalizeLayerMutations(committing:true)
            }
            let pendingInit = mode == "uninitializedPeer" && owners[1].needsInitialization
            router.feed(132,true,inside:10,position:-0.25)
            let releaseDisplay:UInt32 = mode == "uninitializedPeer" ? 10 : 20
            router.feed(133,true,inside:releaseDisplay,position:0.25,source:.movement)
            router.feed(134,false,inside:releaseDisplay,position:0.5)
            let next = router.prepare(program)
            let observed = try ordinaryUpdate(router)
            let result = dispatch(program,next.samples)
            program.finalizeLayerMutations(committing:true)
            let samples = next.samples.map { s in [
                 s.surfaceID.map(Int.init) ?? -1, s.primaryButtonIsDown ? 1 : 0,
            ] }
            if mode == "uninitializedPeer" {
                out["uninitializedPeerActivated"] = pendingInit && !owners[1].needsInitialization
            }
            disabledRoute[mode] = [
                "callbacks":result.ownerEffects.flatMap(\.layerMutations).map { [$0.layerID,Int($0.origin.x),Int($0.origin.y)] },
                "ordinary":observed, "samples":samples,
                "previousFailures":firstFailures, "owners":program.ownerCount,
                "currentFailures":result.failures.values.map(\.code).sorted(),
                "capture":program.edgeStateSnapshot().capturedSurfaceID ?? 0,
            ]
        }
        out["disabledRoute"] = disabledRoute
        // A retiring layer cannot keep routing a physical drag to its former
        // display. A healthy captured peer can; the button itself is unchanged.
        for mode in ["retire", "restore", "callbackFailure", "healthyPeer"] {
            let host = SceneDesktopWallpaperSession()
            host.localPointerEventMonitor = true
            let failure = "export function cursorDown(e){throw Error('owner stopped');}"
            let first = mode == "callbackFailure" ? failure : buttonScript
            let (program,_) = try make(mode == "healthyPeer" ? [(.origin,first),(.origin,buttonScript)] : [(.origin,first)],
                                      separateLayers: mode == "healthyPeer")
            if mode == "healthyPeer" { host.surfaces[10]!.metalView.hitIDs.insert(2) }
            host.feed(1,true,inside:10,position:-0.5)
            let pressed = buttonFrame(host,program)
            let beforeRetirement = program.edgeStateSnapshot()
            if mode != "callbackFailure" {
                _ = program.retire(layerIDs:[1],frame:frame,userPropertiesJSON:"{}")
            }
            if mode == "restore" { program.restoreEdgeState(beforeRetirement) }
            let edge = program.edgeStateSnapshot()
            host.feed(2,true,inside:20,position:0.25,source:.movement)
            let next = host.prepare(program)
            let ordinary = try ordinaryUpdate(host)
            let result = dispatch(program,next.samples)
            program.finalizeLayerMutations(committing:true)
            host.feed(3,false,inside:20,position:0.25)
            let released = dispatch(program,host.prepare(program).samples)
            program.finalizeLayerMutations(committing:true)
            let releasedMutation = released.ownerEffects.first { $0.ownerTarget == target(.origin,2) }?.layerMutations.last
            out["captureOwner-" + mode] = [
                "pressedFailures":pressed["failures"]!, "capture":edge.capturedSurfaceID ?? 0,
                "capturedIDs":edge.capturedHits.keys.sorted(),"held":edge.previousPrimaryButtonIsDown,
                "surfaces":next.samples.compactMap(\.surfaceID),"ordinary":ordinary,
                "nextEffects":result.ownerEffects.count,"releaseEffects":released.ownerEffects.count,
                "peerRelease":releasedMutation?.origin.x ?? 0,
                "finalHeld":program.edgeStateSnapshot().previousPrimaryButtonIsDown,
            ]
        }
        let retired = SceneDesktopWallpaperSession()
        let (retiredProgram,_) = try make([(.origin,buttonScript)])
        retired.feed(10,true,inside:10,position:-0.5,source:.poll)
        let retiredPress = buttonFrame(retired,retiredProgram)
        retired.localPointerEventMonitor = true
        retiredProgram.retirePrimaryButtonStream()
        retired.feed(10.45,false,inside:10,position:-0.5)
        let retiredRelease = buttonFrame(retired,retiredProgram)
        retired.feed(11,true,inside:10,position:-0.5)
        retired.feed(11.45,false,inside:10,position:-0.5)
        out["retiredButton"] = ["pressed":retiredPress,"released":retiredRelease,
            "nextClick":buttonFrame(retired,retiredProgram)]
        host.feed(8,true,inside:10);host.feed(9,false,inside:10)
        let consumed = host.prepare(multi)
        out["consumedClick"] = values(dispatch(multi,consumed.samples))
        multi.finalizeLayerMutations(committing:true)
        let next = host.prepare(multi)
        out["nextBatchHasNoHistoricalEdges"] = next.samples.count == 1
        _ = dispatch(multi,next.samples)
        multi.finalizeLayerMutations(committing:true)
        host.feed(9.5,true,inside:10);host.feed(9.6,false,inside:10)
        out["nextClickNotReplayed"] = values(dispatch(multi,host.prepare(multi).samples))
        multi.finalizeLayerMutations(committing:true)
        let (overflow,_) = try make([(.origin,script)])
        for i in 0...512 { host.surfaces[10]!.metalView.events.append(.init(normalizedPosition:.zero,isInside:true,primaryButtonIsDown:i%2 == 0,timestamp:Double(i+10))) }
        let lost = host.prepare(overflow)
        out["overflowRejected"] = lost.overflowed
        out["overflowQuiet"] = dispatch(overflow,lost.samples,overflow:lost.overflowed).ownerEffects.isEmpty
        overflow.finalizeLayerMutations(committing:true)
        host.feed(1000,true,inside:20);host.feed(1001,false,inside:20)
        let deferred = host.prepare(overflow,failed:true)
        out["snapshotFailureKeepsQueue"] = deferred.samples.isEmpty && host.prepare(overflow).samples.count == 2
        let merged = SceneDesktopWallpaperSession()
        merged.feed(2,false,inside:10,position:0.25)
        merged.feed(1,false,inside:20,position:0.125)
        merged.feed(2,false,inside:20,position:0.5)
        merged.feed(3,false,inside:10,position:0.75,source:.poll)
        _ = merged.prepare(noOwners,failed:true)
        let replayed = merged.prepare(noOwners).samples
        out["mergedIDs"] = replayed.compactMap { $0.surfaceID }
        out["mergedX"] = replayed.compactMap { $0.pointerPosition?.x }
        for i in 0...SceneSurfacePointerEventBuffer.maximumEventCount {
            let id: UInt32 = i.isMultiple(of:2) ? 10 : 20
            merged.surfaces[id]!.metalView.events.append(.init(normalizedPosition:.zero,
                isInside:true,primaryButtonIsDown:true,timestamp:Double(i)))
        }
        _ = merged.prepare(noOwners,failed:true)
        let oversized = merged.prepare(noOwners)
        out["mergedOverflow"] = oversized.overflowed
        out["rebasedX"] = oversized.samples.compactMap { $0.pointerPosition?.x }
        let singleHost = SceneDesktopWallpaperSession()
        singleHost.surfaces.removeValue(forKey:20)
        let (single,_) = try make([(.origin,script)])
        singleHost.feed(2000,true,inside:10);singleHost.feed(2001,false,inside:10)
        let singleBatch = singleHost.prepare(single)
        out["singleRapid"] = values(dispatch(single,singleBatch.samples))
        out["singleSamples"] = singleBatch.samples.count
        let (hover,_) = try make([(.origin,"""
          let enters=0,leaves=0;
          export function cursorEnter(e){thisLayer.origin=new Vec3(++enters,leaves,engine.screenResolution.x);}
          export function cursorLeave(e){thisLayer.origin=new Vec3(enters,++leaves,engine.screenResolution.x);}
        """)])
        host.feed(1002,false,inside:10)
        _ = dispatch(hover,host.prepare(hover).samples);hover.finalizeLayerMutations(committing:true)
        host.feed(1003,false,inside:20)
        let beforeCrossing = hover.edgeStateSnapshot()
        let crossingBatch = host.prepare(hover)
        out["surfaceHoverEdges"] = values(dispatch(hover,crossingBatch.samples))
        hover.finalizeLayerMutations(committing:true,rejectedOwnerTargets:[target()])
        func contexts(_ program:SceneScriptCursorProgram) -> [[Double]] {
            program.edgeStateSnapshot().pendingEvents.map { [$0.surface!.screenSize.x,$0.surface!.cursorWorldPosition.x,$0.hit.worldPosition.x] }
        }
        out["crossingContexts"] = contexts(hover)
        hover.restoreEdgeState(beforeCrossing)
        _ = dispatch(hover,crossingBatch.samples)
        hover.finalizeLayerMutations(committing:true,rejectedOwnerTargets:[target()])
        out["retryContexts"] = contexts(hover)
        let (recreated,_) = try make([(.origin,script)])
        host.feed(3000,true,inside:10)
        _ = dispatch(recreated,host.prepare(recreated).samples);recreated.finalizeLayerMutations(committing:true)
        // The actual Host teardown now invokes this existing edge reset even
        // for clearContext:false. A new view may keep the same display ID.
        recreated.restoreEdgeState(.empty)
        host.surfaces[10] = .init(metalView:.init(10))
        host.feed(3001,false,inside:10)
        out["recreatedReleaseQuiet"] = dispatch(recreated,host.prepare(recreated).samples).ownerEffects.isEmpty
        let removedCaptureHost = SceneDesktopWallpaperSession()
        let (removedCapture,_) = try make([(.origin,script)])
        removedCaptureHost.feed(4000,true,inside:10)
        _ = dispatch(removedCapture,removedCaptureHost.prepare(removedCapture).samples)
        removedCapture.finalizeLayerMutations(committing:true)
        removedCaptureHost.surfaces.removeValue(forKey:10)
        removedCapture.retireSurfaceInputs([10])
        let retiredEdge = removedCapture.edgeStateSnapshot()
        out["removedCaptureState"] = ["captureEmpty":retiredEdge.capturedHits.isEmpty && retiredEdge.capturedSurfaceID == nil,
            "previousEmpty":retiredEdge.previousHits.isEmpty && retiredEdge.previousSurfaceID == nil
                && retiredEdge.previousSurface == nil && retiredEdge.previousPointerPosition == nil,
            "buttonStillDown":retiredEdge.previousPrimaryButtonIsDown,"ownerAlive":removedCapture.ownerCount == 1]
        removedCaptureHost.feed(4001,true,inside:20)
        out["removedHeldPressQuiet"] = dispatch(removedCapture,removedCaptureHost.prepare(removedCapture).samples).ownerEffects.isEmpty
        removedCapture.finalizeLayerMutations(committing:true)
        removedCaptureHost.surfaces[10] = .init(metalView:.init(10))
        removedCaptureHost.feed(4002,false,inside:10)
        out["removedRecreatedReleaseQuiet"] = dispatch(removedCapture,removedCaptureHost.prepare(removedCapture).samples).ownerEffects.isEmpty
        removedCapture.finalizeLayerMutations(committing:true)
        removedCaptureHost.feed(4003,true,inside:20);removedCaptureHost.feed(4004,false,inside:20)
        out["removedNextPhysicalClick"] = values(dispatch(removedCapture,removedCaptureHost.prepare(removedCapture).samples))
        removedCapture.finalizeLayerMutations(committing:true)
        let retainedCaptureHost = SceneDesktopWallpaperSession()
        let (retainedCapture,_) = try make([(.origin,script)])
        retainedCaptureHost.feed(5000,true,inside:20)
        _ = dispatch(retainedCapture,retainedCaptureHost.prepare(retainedCapture).samples)
        retainedCapture.finalizeLayerMutations(committing:true)
        retainedCaptureHost.surfaces.removeValue(forKey:10)
        retainedCapture.retireSurfaceInputs([10])
        let keptEdge = retainedCapture.edgeStateSnapshot()
        out["retainedCaptureState"] = ["surface":keptEdge.capturedSurfaceID ?? 0,
            "previous":keptEdge.previousSurfaceID ?? 0,"hits":UInt32(keptEdge.capturedHits.count)]
        retainedCaptureHost.feed(5001,false,inside:20)
        out["retainedPhysicalRelease"] = values(dispatch(retainedCapture,retainedCaptureHost.prepare(retainedCapture).samples))
        retainedCapture.finalizeLayerMutations(committing:true)
        out["retainedReleaseOnce"] = dispatch(retainedCapture,retainedCaptureHost.prepare(retainedCapture).samples).ownerEffects.isEmpty
        retainedCapture.finalizeLayerMutations(committing:true)
        func pendingRows(_ program:SceneScriptCursorProgram) -> [[String:Any]] {
            program.edgeStateSnapshot().pendingEvents.map {
                ["kind":$0.kind.callbackName,"surfaceID":$0.surfaceID.map(Int.init) ?? -1,
                 "contextDisplay":$0.surface?.screenSize.x ?? -1]
            }
        }
        let scopeSource = """
          let enters=0,leaves=0;
          export function cursorEnter(e){thisLayer.origin=new Vec3(++enters,leaves,engine.screenResolution.x);}
          export function cursorLeave(e){thisLayer.origin=new Vec3(enters,++leaves,-engine.screenResolution.x);}
        """
        for removedID in [UInt32(10),UInt32(20)] {
            let scopeHost = SceneDesktopWallpaperSession()
            let (scope,_) = try make([(.origin,scopeSource)])
            scopeHost.feed(6000,false,inside:10)
            _ = dispatch(scope,scopeHost.prepare(scope).samples);scope.finalizeLayerMutations(committing:true)
            scopeHost.feed(6001,false,inside:20)
            _ = dispatch(scope,scopeHost.prepare(scope).samples)
            scope.finalizeLayerMutations(committing:true,rejectedOwnerTargets:[target()])
            let beforeRemoval = pendingRows(scope)
            scopeHost.surfaces.removeValue(forKey:removedID)
            scope.retireSurfaceInputs([removedID])
            let afterRemoval = pendingRows(scope)
            let retry = values(dispatch(scope,scopeHost.prepare(scope).samples))
            scope.finalizeLayerMutations(committing:true)
            let quiet = dispatch(scope,scopeHost.prepare(scope).samples).ownerEffects.isEmpty
            scope.finalizeLayerMutations(committing:true)
            out["pendingRetirement-\(removedID)"] = ["before":beforeRemoval,"after":afterRemoval,
                "retry":retry,"quiet":quiet,"pendingEmpty":scope.edgeStateSnapshot().pendingEvents.isEmpty]
        }
'''

class CursorSurfaceRoutingTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        product = '\n'.join((SCENE / p).read_text() for p in (
            'Runtime/Frame/SceneSurfacePointerState.swift',
            'Runtime/Session/SceneDesktopWallpaperSession+FrameDriverCursor.swift'))
        pose_frame = (SCENE / POSE_FRAME).read_text().split("extension SceneDesktopWallpaperSession", 1)[0]
        source = SUPPORT + pose_frame + product + CURSOR_HARNESS_COMMON + 'static func main() throws { var out:[String:Any] = [:]\n' + CHECKS + '\nprint(String(data:try JSONSerialization.data(withJSONObject:out),encoding:.utf8)!)\n}\n}'
        with tempfile.TemporaryDirectory(prefix='mwx-cursor-surfaces-') as tmp:
            binary = compile_vector_harness(Path(tmp), source, 'surfaces')
            result = subprocess.run([str(binary)],capture_output=True,text=True,timeout=45)
            if result.returncode: raise AssertionError(result.stdout+result.stderr)
            cls.result = json.loads(result.stdout)

    def test_dense_batch_resolves_only_consumed_surface_once(self):
        self.assertEqual(self.result['denseEvents'],64)
        self.assertEqual(self.result['denseResolves'],1)
        self.assertEqual(self.result['denseFrameMarkers'],[31]*64)
        self.assertEqual(self.result['unusedSurfaceResolves'],0)

    def test_next_batch_refreshes_frames_and_idle_consumers_reuse_the_existing_route(self):
        self.assertEqual(self.result['nextBatchResolves'],2)
        self.assertEqual(self.result['nextFrameMarkers'],[47,47])
        self.assertEqual(self.result['failedSnapshotResolves'],3)
        self.assertEqual(self.result['noOwnerResolves'],3)
        self.assertEqual(self.result['outsideIdleResolves'],3)
        self.assertEqual(self.result['outsideThenEntryResolves'],1)
        self.assertEqual(self.result['outsideThenEntryFrames'],[-1,31])

    def test_two_surfaces_keep_subframe_click_once_and_surface_order(self):
        self.assertEqual(self.result['multiRapid'],[1,1,1])
        self.assertEqual(self.result['multiRapidSurfaces'],[10,10])
        self.assertEqual(self.result['secondSurface'],[2,2,2])

    def test_native_camera_without_owners_resolves_active_and_leaving_surface_once(self):
        self.assertEqual(self.result['cameraFailedResolveCounts'],[2,1])
        self.assertTrue(self.result['cameraFailedHasNoSamples'])
        self.assertEqual(self.result['cameraNoOwnerSurfaces'],[20,20])
        self.assertEqual(self.result['cameraNoOwnerWorldMarkers'],[113,113])
        self.assertEqual(self.result['cameraLeavingWorldMarkers'],[97])
        self.assertEqual(self.result['cameraNoOwnerResolveCounts'],[3,2])
        self.assertEqual(self.result['cameraLeavingInputMarkers'],[97,97])
        self.assertEqual(self.result['cameraActiveInputMarkers'],[113,113,113,113])

    def test_preseeded_phase_worlds_are_reused_and_next_phase_refreshes(self):
        self.assertEqual(self.result['seededWorldMarkers'],[151,179])
        self.assertEqual(self.result['seededLeavingWorldMarkers'],[151])
        self.assertEqual(self.result['samePhaseWorldMarkers'],[179])
        self.assertEqual(self.result['seededResolveCounts'],[0,0])
        self.assertEqual(self.result['refreshedWorldMarkers'],[171,189])
        self.assertEqual(self.result['refreshedLeavingWorldMarkers'],[171])
        self.assertEqual(self.result['refreshedResolveCounts'],[1,1])
        self.assertEqual(self.result['emptySeedResolveCount'],0)
        self.assertEqual(self.result['emptySeedWorldMarkers'],[-1,-1])

    def test_prepared_puppet_worlds_are_not_copied_into_the_fallback_cache(self):
        self.assertEqual(self.result['preparedPuppetWorlds'],[130,250])
        self.assertEqual(self.result['preparedLeavingWorlds'],[130])
        self.assertEqual(self.result['preparedPuppetFallbackKeys'],[20])
        self.assertEqual(self.result['preparedPuppetResolveCounts'],[0,1])

    def test_active_and_leaving_surface_resolvers_receive_their_current_attachments(self):
        self.assertEqual(self.result['surface10AttachmentMarkers'],[211,251])
        self.assertEqual(self.result['surface20AttachmentMarkers'],[277])
        self.assertEqual(self.result['attachmentActiveWorldMarkers'],[277,277])
        self.assertEqual(self.result['attachmentLeavingWorldMarkers'],[251])
        self.assertEqual(self.result['attachmentResolveCounts'],[2,1])

    def test_2d_without_owners_does_not_resolve_active_or_leaving_surface(self):
        self.assertEqual(self.result['noOwner2DResolveCounts'],[0,0])
        self.assertEqual(self.result['noOwner2DWorldMarkers'],[-1,-1])

    def test_single_surface_uses_same_click_route_without_duplicate_final_sample(self):
        self.assertEqual(self.result['singleRapid'],[1,1,1])
        self.assertEqual(self.result['singleSamples'],2)

    def test_drag_keeps_press_surface_until_release_without_clicking_other_surface(self):
        self.assertEqual(self.result['capturedSurface'],10)
        self.assertEqual(self.result['crossSurfaces'],[10,10,20])
        self.assertEqual(self.result['crossPositions'][:2],[2,2])
        self.assertEqual(self.result['crossDrag'],[1,1,0])
        self.assertTrue(self.result['captureReleased'])
        self.assertEqual(self.result['crossOrdinaryScreen'],10)
        self.assertEqual(self.result['crossOrdinaryPositionX'],2)

    def test_new_press_selects_its_surface_even_when_poll_has_crossed(self):
        self.assertEqual(self.result['newPressScreen'],20)
        self.assertEqual(self.result['newPressOrdinaryScreen'],20)
        self.assertFalse(self.result['outsideHasOrdinarySurface'])

    def test_monitored_button_edges_own_capture_until_actual_release(self):
        for monitor, released in (('local',[123,-0.5,-0.5]),('global',[12,2,2])):
            rows = self.result[f'monitoredButton-{monitor}']
            for stage, callbacks, capture, held in (
                ('before',[],0,False), ('pressed',[1,-0.5,-0.5],10,True),
                ('held',[],10,True), ('released',released,0,False), ('after',[],0,False),
            ):
                with self.subTest(monitor=monitor, stage=stage):
                    self.assertEqual(rows[stage], {
                        'callbacks':callbacks,'capture':capture,'held':held,'failures':[],
                    })

    def test_value_update_uses_the_same_consolidated_button_as_cursor_callbacks(self):
        self.assertEqual(self.result['ordinaryButtonAuthority'], {
            'local-press': [1, 0.75, 10], 'local-release': [0, 0.5, 10],
            'global-press': [1, 0.75, 10], 'global-captured-peer': [1, 2, 10],
            'global-release': [0, 0.5, 10],
            'poll-press': [1, -0.5, 10], 'poll-release': [0, -0.5, 10],
            'overflow-rebases-poll': [0, 0.25, 10],
        })

    def test_disabled_only_hit_cannot_hold_the_frame_on_the_wrong_display(self):
        rows = self.result['disabledRoute']
        self.assertEqual(rows['failedOnly'], {
            'callbacks': [[2, 4, 20]], 'ordinary': [0, 0.5, 20],
            'samples': [[10, 1], [20, 1], [20, 0]],
            'previousFailures': ['exception'], 'currentFailures': [], 'owners': 1, 'capture': 0,
        })
        self.assertTrue(self.result['uninitializedPeerActivated'])
        self.assertEqual(rows['uninitializedPeer'], {
            'callbacks': [[1, 8, 10]], 'ordinary': [0, 0.5, 10],
            'samples': [[10, 1], [10, 1], [10, 0]],
            'previousFailures': ['exception'], 'currentFailures': [], 'owners': 1, 'capture': 0,
        })
        captured = [[10, 1], [10, 1], [10, 0], [20, 0]]
        for mode, callbacks, earlier, current, owners in (
            ('sameLayerPeer', [[1, 4, 20]], ['exception'], [], 1),
            ('activeFirst', [[1, 7, 10], [2, 4, 20]], [], [], 2),
            ('failsInBatch', [[2, 4, 20]], [], ['exception'], 1),
        ):
            with self.subTest(mode=mode):
                self.assertEqual(rows[mode], {
                    'callbacks': callbacks, 'ordinary': [0, 2, 10], 'samples': captured,
                    'previousFailures': earlier, 'currentFailures': current, 'owners': owners, 'capture': 0,
                })

    def test_poll_only_button_edges_remain_when_monitors_are_absent(self):
        self.assertEqual(self.result['polledButton'], {
            'pressed':{'callbacks':[1,-0.5,-0.5],'capture':10,'held':True,'failures':[]},
            'released':{'callbacks':[123,-0.5,-0.5],'capture':0,'held':False,'failures':[]},
        })

    def test_new_monitor_does_not_inherit_poll_capture(self):
        self.assertEqual(self.result['retiredButton'], {
            'pressed':{'callbacks':[1,-0.5,-0.5],'capture':10,'held':True,'failures':[]},
            'released':{'callbacks':[],'capture':0,'held':False,'failures':[]},
            'nextClick':{'callbacks':[1123,-0.5,-0.5],'capture':0,'held':False,'failures':[]},
        })

    def test_last_captured_layer_cannot_pin_the_previous_display(self):
        for mode in ('retire','restore','callbackFailure','healthyPeer'):
            peer = mode == 'healthyPeer'
            with self.subTest(mode=mode):
                self.assertEqual(self.result['captureOwner-' + mode], {
                    'pressedFailures':['exception'] if mode == 'callbackFailure' else [],
                    'capture':10 if peer else 0,'capturedIDs':[2] if peer else [],'held':True,
                    'surfaces':[10 if peer else 20],'ordinary':[1, 2, 10] if peer else [1, 0.25, 20],
                    'nextEffects':0,'releaseEffects':1 if peer else 0,'peerRelease':12 if peer else 0,
                    'finalHeld':False,
                })

    def test_presentation_retry_cannot_replay_physical_edges(self):
        self.assertTrue(self.result['nextBatchHasNoHistoricalEdges'])
        self.assertEqual(self.result['consumedClick'], [3,3,3])
        self.assertEqual(self.result['nextClickNotReplayed'], [4,4,4])

    def test_overflow_and_failed_snapshot_do_not_consume_partial_input(self):
        self.assertTrue(self.result['overflowRejected'])
        self.assertTrue(self.result['overflowQuiet'])
        self.assertTrue(self.result['snapshotFailureKeepsQueue'])

    def test_time_groups_keep_last_projection_and_restore_all_displays_on_retry(self):
        self.assertEqual(self.result['mergedIDs'], [20,20,10])
        self.assertEqual(self.result['mergedX'], [0.125,0.5,0.75])
        self.assertTrue(self.result['mergedOverflow'])
        self.assertEqual(self.result['rebasedX'], [0.75])

    def test_same_local_position_on_new_surface_produces_leave_and_enter(self):
        self.assertEqual(self.result['surfaceHoverEdges'],[2,1,20])

    def test_leave_and_enter_keep_their_own_surface_context_across_retry(self):
        for key in ('crossingContexts','retryContexts'):
            contexts = self.result[key]
            self.assertEqual(len(contexts),2)
            self.assertEqual(contexts[0][:2],[10,2])
            self.assertAlmostEqual(contexts[0][2],0.2,places=5)
            self.assertEqual(contexts[1][0],20)
            self.assertAlmostEqual(contexts[1][1],0.2,places=5)
            self.assertAlmostEqual(contexts[1][2],0.2,places=5)

    def test_same_display_replacement_after_teardown_cannot_inherit_capture(self):
        self.assertTrue(self.result['recreatedReleaseQuiet'])

    def test_removed_capture_does_not_release_button_or_inherit_click_on_new_view(self):
        self.assertEqual(self.result['removedCaptureState'],
                         {'captureEmpty': True, 'previousEmpty': True, 'buttonStillDown': True, 'ownerAlive': True})
        self.assertTrue(self.result['removedHeldPressQuiet'])
        self.assertTrue(self.result['removedRecreatedReleaseQuiet'])
        self.assertEqual(self.result['removedNextPhysicalClick'], [2, 1, 1])

    def test_removing_peer_preserves_survivor_capture_and_one_release(self):
        self.assertEqual(self.result['retainedCaptureState'], {'surface': 20, 'previous': 20, 'hits': 1})
        self.assertEqual(self.result['retainedPhysicalRelease'], [1, 1, 1])
        self.assertTrue(self.result['retainedReleaseOnce'])

    def test_retirement_prunes_only_originating_surface_pending_events(self):
        before = [{'kind': 'cursorLeave', 'surfaceID': 10, 'contextDisplay': 10},
                  {'kind': 'cursorEnter', 'surfaceID': 20, 'contextDisplay': 20}]
        for removed_id, remaining, retry in ((10, before[1], [3, 1, 20]), (20, before[0], [2, 2, -10])):
            with self.subTest(removed_id=removed_id):
                row = self.result[f'pendingRetirement-{removed_id}']
                self.assertEqual(row['before'], before)
                self.assertEqual(row['after'], [remaining])
                self.assertEqual(row['retry'], retry)
                self.assertTrue(row['quiet'])
                self.assertTrue(row['pendingEmpty'])
