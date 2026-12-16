"""Execute the real Scene client cancellation and first-present admission methods."""
from pathlib import Path
import json
import subprocess
import tempfile
import unittest

from script.tests.scene.test_scene_wallpaper_async_launch import function_body


ROOT = Path(__file__).resolve().parents[3]
IPC = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC"


def method(source: str, signature: str) -> str:
    return signature.removeprefix("private ") + " " + function_body(source, signature)


SUPPORT = r'''
import CoreFoundation
import Foundation
@MainActor final class DaemonPlaybackProcessRegistry {static let shared=DaemonPlaybackProcessRegistry();var acceptsNewProcesses=true}
struct Property {let foundationValue:Int}
struct TextureReference {let url:URL;var bookmarkData:Data?=nil}
struct ScenePlaybackLoadRequest {
    let recordID:String?;var rootURL=URL(fileURLWithPath:"/version");var source:ScenePlaybackSource?=nil
    var propertyOverrides:[String:Property]=[:];var userPropertyTextures:[String:TextureReference]=[:]
    var userShortcuts=0;var presentation=0;var requiredUserTextureKeys:Set<String>=[]
}
final class PlaybackResourceLifetime {var onDeinit:(()->Void)?;deinit{onDeinit?()}}
final class DaemonProcessTransport {
    var isRunning=true;var terminations=0;var gracefulStops=0
    func terminate(){terminations += 1};func closeIO(){}
    func requestGracefulStop(_ value:Data?){gracefulStops += 1}
}
struct Reachability {}
struct SceneWallpaperLaunchState {
    enum Phase { case cancelled,stopped,failed }
    let requestID:UUID;let recordID:String?;let phase:Phase;let message:String
}
struct SceneFramePresentation { let requestID:UUID;let recordID:String?;let uptimeMicros:UInt64 }
extension Notification.Name {
    static let sceneWallpaperLaunchStateDidChange=Notification.Name("state")
    static let sceneWallpaperFirstFrameDidPresent=Notification.Name("frame")
}
struct Backoff { var resets=0;mutating func reset(){resets += 1} }
enum Outcome { case superseded,failed(String) }
@MainActor final class PlaybackVolumeState {static let shared=PlaybackVolumeState();var normalizedVolume:Float=0.5}
@MainActor final class PlaybackMuteState {static let shared=PlaybackMuteState();var isMuted=false}
enum SceneDaemonProtocol {
    static let version=2
    static func sourceObject(_ source:ScenePlaybackSource)throws->[String:Any] {
        try JSONSerialization.jsonObject(with:JSONEncoder().encode(source)) as! [String:Any]
    }
    static func shortcutObject(_ value:Int)->[String:Any]{[:]}
    static func presentationObject(_ value:Int)->[String:Any]{[:]}
    // PROTOCOL_BOOLEAN
    // PROTOCOL_QUALITY
    // PROTOCOL_CADENCE
}
@MainActor final class SceneDaemonClient {
    struct Lifetime {
        let lifetime:PlaybackResourceLifetime
        var rootURL=URL(fileURLWithPath:"/version")
        var recordID:String?
        var source:ScenePlaybackSource?
        init(lifetime:PlaybackResourceLifetime,recordID:String?=nil) {self.lifetime=lifetime;self.recordID=recordID}
    }
    struct Facts { let transportGeneration:UInt64;let requestID:UUID;let recordID:String?;let reachability:Reachability }
    var activeIntent:ScenePlaybackLoadRequest?
    var pendingIntent:ScenePlaybackLoadRequest?
    var activeSwitchTicket:PlaybackSwitchTicket?
    var pendingSwitchTicket:PlaybackSwitchTicket?
    var activeSwitchExecution:SwitchExecution?
    var pendingSwitchExecution:SwitchExecution?
    var switchControls:[UUID:SwitchControl]=[:]
    var queuedSwitchPreparation:QueuedSwitchPreparation?
    var committedSwitchRecovery:CommittedSwitchRecovery?
    var switchPrepared:((PlaybackSwitchTicket,PlaybackSwitchEndpoint)->Void)?
    var switchVisible:((PlaybackSwitchTicket,UUID)->Void)?
    var switchFailed:((PlaybackSwitchTicket,String)->Void)?
    var switchLost:((PlaybackSwitchTicket,String)->Void)?
    var transport:DaemonProcessTransport?
    var activeResourceLifetime:Lifetime?
    var pendingResourceLifetime:Lifetime?
    var activeRecordID:String?
    var activeRequestID:UUID?
    var pendingRequestID:UUID?
    var pendingPresentationRequestID:UUID?
    var pendingPresentationReachability:Reachability?
    var activeCallbackPropertyFacts:Facts?
    var requestResourceLifetimes:[UUID:PlaybackResourceLifetime]=[:]
    var pendingPropertyRevisions:[UInt64:String]=[:]
    var requestRetirementSchemaVersion:Int?
    var idleTransport:IdleTransport?
    var sourceSchemaVersion:Int?
    var endpointReady=false
    var warmSessionPending=false
    var debugStartupObserver:((SceneDaemonStartupObservation)->Void)?
    var debugStartupPrefixObserver:((SceneDaemonStartupPrefixObservation)->Void)?
    var debugStartupWireObserver:((UInt64,Int32?,UInt64,[String:Any])->Void)?
    var outputFrames=DaemonNewlineFrameBuffer()
    var debugProcessIdentifier:Int32? {123}
    var lastPropertyRevision:UInt64=0
    var latestTextureRevisions:[String:UInt64]=[:]
    var restartWorkItem:DispatchWorkItem?
    var handshakeWorkItem:DispatchWorkItem?
    var expectedTerminationGenerations:Set<UInt64>=[]
    var retiringTransports:[UInt64:DaemonProcessTransport]=[:]
    var retiringResourceLifetimes:[UInt64:[PlaybackResourceLifetime]]=[:]
    var spawns=0
    var animationFrameRate = AnimationFrameRate(rawValue: 30)!
    var isPaused=false
    var fitsCanvas=true
    var sessionGeneration:UInt64=7
    var launchState:SceneWallpaperLaunchState?
    var sent:[[String:Any]]=[]
    var stopped=false
    var retiredLeases:[PlaybackResourceLifetime]=[]
    var restartBackoff=Backoff()
    var resumed:[UUID]=[]
    func send(_ value:[String:Any]) { sent.append(value) }
    func finishPendingTextureUpdates(_ result:Outcome) {}
    func finishPendingShortcutUpdates(_ outcome: Outcome) {}
    func stop() {
        discardIdleTransport();requestRetirementSchemaVersion=nil
        stopped=true;endpointReady=false
        retiredLeases += requestResourceLifetimes.values
        if let pendingResourceLifetime { retiredLeases.append(pendingResourceLifetime.lifetime) }
        requestResourceLifetimes=[:];pendingIntent=nil;pendingResourceLifetime=nil
        pendingRequestID=nil;pendingPresentationRequestID=nil;pendingPresentationReachability=nil
    }
    func fallbackReplayIntent(requestID:UUID)->ScenePlaybackLoadRequest? { nil }
    func ensureSession()->Bool {false}
    func spawnSession(silentHandshakeFailure:Bool)->Bool {
        spawns += 1;sessionGeneration &+= 1;transport=DaemonProcessTransport();endpointReady=true;return true
    }
    func replayPendingIntent() {}
    func sendSimpleCommand(_ command:String){send(["cmd":command])}
    func sendDisplayConfiguration(){}
    func setCanvasFit(_ fits:Bool){}
    func finishShutdownIfPossible(){}
    var restartReasons:[String]=[]
    func scheduleRestart(reason:String){restartReasons.append(reason)}
    func handleLaunchState(_ value:[String:Any]) {fatalError("unexpected managed failure")}
    func retainResourceLifetime(_ value:PlaybackResourceLifetime?,rootURL:URL,recordID:String?,source:ScenePlaybackSource?=nil) {
        pendingResourceLifetime=value.map{Lifetime(lifetime:$0,recordID:recordID)}
    }
    func failPendingFrameCaptures() {}
    func revokeAudioSpectrumDemand(generation:UInt64) {}
    func revokeSystemMediaDemand(generation:UInt64) {}
    var latestFrameStats:Int?
    func flushDeferredDisplayConfigurationUpdate() {}
    func resumeDeferredTextureUpdates(recordID:String?,requestID:UUID) { resumed.append(requestID) }
    static func double(_ raw:Any?)->Double? { raw as? Double }
'''

TAIL = r'''
}
@main enum Harness {
    @MainActor static func main() throws {
        let a=UUID(),b=UUID()
        let lifetime=PlaybackResourceLifetime()
        func pending(_ client:SceneDaemonClient) {
            client.pendingIntent = .init(recordID:"B")
            client.pendingRequestID=b
            client.pendingResourceLifetime = .init(lifetime:lifetime)
            client.requestResourceLifetimes[b]=lifetime
        }
        var checks:[String:Bool]=[:]
        let cold=SceneDaemonClient();pending(cold)
        cold.cancelPreparationForRuntimeSwitch()
        checks["coldCancellationRetiresBeforeHello"] = cold.stopped && cold.pendingIntent == nil && cold.pendingRequestID == nil
        checks["coldCancellationPinsLeaseUntilExit"] = cold.retiredLeases.contains { $0 === lifetime }
        cold.handleCandidatePrepared(["requestID":b.uuidString])
        checks["latePreparedCannotReplayColdLaunch"] = cold.sent.isEmpty
        let beforeHello=SceneDaemonClient();pending(beforeHello);beforeHello.pendingRequestID=nil
        beforeHello.cancelPreparationForRuntimeSwitch()
        checks["beforeHelloCancellationPublishesTerminalRecord"] = beforeHello.stopped
            && beforeHello.pendingIntent == nil && beforeHello.launchState?.recordID == "B"

        let client=SceneDaemonClient();client.endpointReady=true
        client.activeIntent = .init(recordID:"A");client.activeRecordID="A";client.activeRequestID=a
        pending(client)
        client.handleCandidatePrepared(["requestID":UUID().uuidString])
        checks["wrongPreparedCannotCommit"] = client.sent.isEmpty
        client.handleCandidatePrepared(["requestID":b.uuidString])
        checks["matchingPreparedRequestsCommit"] = client.sent.last?["cmd"] as? String == "commitCandidate"
        client.pendingPresentationRequestID=b;client.pendingPresentationReachability=Reachability()
        client.cancelPreparationForRuntimeSwitch()
        checks["cancelAfterChildCommitKeepsPreviousTruth"] = !client.stopped && client.activeRequestID == a && client.pendingIntent == nil
        checks["cancelCommandsExactCandidate"] = client.sent.last?["cmd"] as? String == "cancelCandidate" && client.sent.last?["requestID"] as? String == b.uuidString
        checks["cancelledLeaseAwaitsChildDrain"] = client.requestResourceLifetimes[b] === lifetime
        let count=client.sent.count
        client.handleFirstFrame(["requestID":b.uuidString,"recordID":"B","uptimeMs":1.0])
        client.handleCandidatePrepared(["requestID":b.uuidString])
        checks["latePresentationCannotCommitRevokedCandidate"] = client.activeRequestID == a && client.sent.count == count && client.resumed.isEmpty

        pending(client);client.pendingPresentationRequestID=b;client.pendingPresentationReachability=Reachability()
        client.handleFirstFrame(["requestID":b.uuidString,"recordID":"B","uptimeMs":2.0])
        checks["realPresentationCommitsMatchingPending"] = client.activeRequestID == b && client.activeRecordID == "B" && client.pendingIntent == nil && client.pendingRequestID == nil
        checks["realPresentationFinalizesStandby"] = client.sent.last?["cmd"] as? String == "finalizeCandidate" && client.resumed == [b]
        let confirmedCount=client.sent.count
        client.cancelPreparationForRuntimeSwitch()
        checks["newIntentRetainsAlreadyConfirmedScene"] = client.activeRequestID == b && client.sent.count == confirmedCount && !client.stopped
        client.activeResourceLifetime = .init(lifetime:lifetime,recordID:"B")
        client.requestLaunch(.init(recordID:"B"))
        checks["sameVersionRebuildInheritsActiveLease"] = client.pendingResourceLifetime?.lifetime === lifetime
        client.cancelPreparationForRuntimeSwitch()
        var foreign=ScenePlaybackLoadRequest(recordID:"C");foreign.rootURL=URL(fileURLWithPath:"/foreign")
        client.requestLaunch(foreign)
        checks["foreignVersionDoesNotBorrowActiveLease"] = client.pendingResourceLifetime == nil
        let visibleTicket=PlaybackSwitchTicket(epoch:5,id:UUID(),runtime:.scene)
        let newerTicket=PlaybackSwitchTicket(epoch:6,id:UUID(),runtime:.scene)
        let queuedClient=SceneDaemonClient();queuedClient.endpointReady=true
        queuedClient.transport=DaemonProcessTransport()
        queuedClient.activeIntent = .init(recordID:"A");queuedClient.activeSwitchTicket=visibleTicket
        queuedClient.pendingIntent = .init(recordID:"B");queuedClient.pendingSwitchTicket=visibleTicket
        queuedClient.pendingRequestID=b
        let execution=SceneDaemonClient.SwitchExecution(ticket:visibleTicket,requestID:b,
            generation:queuedClient.sessionGeneration,transport:queuedClient.transport!,preparation:nil)
        execution.presented=true;queuedClient.pendingSwitchExecution=execution
        queuedClient.prepareSwitch(.init(recordID:"C"),ticket:newerTicket,resourceLifetime:nil)
        queuedClient.requestLaunch(.init(recordID:"B"))
        checks["internalRebuildCannotOverwriteNewerQueuedProduct"] = queuedClient.queuedSwitchPreparation?.ticket == newerTicket
            && queuedClient.queuedSwitchPreparation?.request.recordID == "C" && queuedClient.pendingRequestID == b
        let measured=SceneDaemonClient();pending(measured);measured.endpointReady=true
        measured.transport=DaemonProcessTransport();measured.pendingSwitchTicket=visibleTicket
        var observations:[SceneDaemonStartupObservation]=[]
        measured.debugStartupObserver={ observations.append($0) }
        var endpoint:PlaybackSwitchEndpoint?
        measured.switchPrepared={ _,value in endpoint=value }
        measured.handleCandidatePrepared(["requestID":UUID().uuidString])
        checks["startupObserverRejectsWrongPrepared"]=observations.isEmpty
        measured.handleCandidatePrepared(["requestID":b.uuidString])
        measured.handleCandidatePrepared(["requestID":b.uuidString])
        checks["startupObserverPreparedOnce"]=observations.count == 1
            && observations.first?.phase == .prepared && observations.first?.requestID == b
            && observations.first?.ticketID == visibleTicket.id
            && observations.first?.transportGeneration == measured.sessionGeneration
            && observations.first?.daemonPID == 123
        endpoint?.finalize()
        checks["startupObserverCannotFinalizeBeforePresentation"]=observations.count == 1
        measured.pendingSwitchExecution?.presented=true
        endpoint?.finalize();endpoint?.finalize()
        checks["startupObserverFinalizesExactExecutionOnce"]=observations.count == 2
            && observations.last?.phase == .parentFinalized
            && observations.last?.executionID == observations.first?.executionID
            && measured.activeRequestID == b
        var prefix:[SceneDaemonStartupPrefixObservation]=[]
        measured.debugStartupPrefixObserver={prefix.append($0)}
        measured.prepareSwitch(.init(recordID:"C"),ticket:newerTicket,resourceLifetime:nil)
        checks["prefixPreparationUsesIncomingNotOldPendingTicket"]=prefix.count == 1
            && prefix[0].phase == .preparationReceived && prefix[0].ticketID == newerTicket.id
            && prefix[0].intentEpoch == newerTicket.epoch && prefix[0].requestID == nil
            && measured.pendingSwitchTicket == newerTicket
        measured.pendingRequestID=b
        measured.observeDebugStartupPrefix(.loadEnqueueAttempted)
        checks["prefixLoadUsesExistingWireIdentityOnly"]=prefix.count == 2
            && prefix[1].phase == .loadEnqueueAttempted && prefix[1].requestID == b
            && prefix[1].transportGeneration == measured.sessionGeneration && prefix[1].daemonPID == 123
            && prefix[0].uptimeMicros <= prefix[1].uptimeMicros
        let wireCount=measured.sent.count
        measured.debugStartupPrefixObserver=nil
        measured.observeDebugStartupPrefix(.helloObserved)
        checks["removedPrefixObserverHasNoCallbackOrWireEffect"]=prefix.count == 2 && measured.sent.count == wireCount
        let helloJSON = #"{"schemaVersion":1,"pid":123,"entryObserved":10,"appKitBegin":11,"appKitReturned":12,"runtimeBegin":13,"runtimeReturned":14,"helloSnapshotCaptured":15}"#
        let helloValues=try JSONSerialization.jsonObject(with:Data(helloJSON.utf8)) as! [String:Any]
        let decoded=SceneDaemonClient.debugStartupUptimes(helloValues)
        checks["helloChildIntegersUseActualStrictDecoder"]=decoded?.count == 8
            && decoded?["pid"] == 123 && decoded?["runtimeReturned"] == 14
        checks["missingOrNonDictionaryChildPayloadCannotQualify"]=SceneDaemonClient.debugStartupUptimes(nil) == nil
            && SceneDaemonClient.debugStartupUptimes("invalid") == nil
        var malformed=helloValues;malformed.removeValue(forKey:"runtimeBegin")
        checks["missingChildKeyIsRejected"]=SceneDaemonClient.debugStartupUptimes(malformed) == nil
        malformed=helloValues;malformed["extra"]=1
        checks["extraChildKeyIsRejected"]=SceneDaemonClient.debugStartupUptimes(malformed) == nil
        malformed=helloValues;malformed["entryObserved"]=true
        checks["booleanChildValueIsRejected"]=SceneDaemonClient.debugStartupUptimes(malformed) == nil
        malformed=helloValues;malformed["schemaVersion"]=NSNumber(value:1.0)
        checks["integralDoubleChildValueIsRejected"]=SceneDaemonClient.debugStartupUptimes(malformed) == nil
        malformed=helloValues;malformed["entryObserved"]=NSNumber(value:Float(10))
        checks["integralFloatChildValueIsRejected"]=SceneDaemonClient.debugStartupUptimes(malformed) == nil
        malformed=helloValues;malformed["entryObserved"] = -1
        checks["negativeChildValueIsRejected"]=SceneDaemonClient.debugStartupUptimes(malformed) == nil
        malformed=helloValues;malformed["entryObserved"]="10"
        checks["stringChildValueIsRejected"]=SceneDaemonClient.debugStartupUptimes(malformed) == nil
        malformed=helloValues;malformed["entryObserved"]=NSNumber(value:Double.greatestFiniteMagnitude)
        checks["overflowingChildValueIsRejected"]=SceneDaemonClient.debugStartupUptimes(malformed) == nil
        measured.observeDebugStartupPrefix(.helloObserved,childStartupUptimes:decoded)
        checks["removedObserverCannotRetainChildPayloadOrSend"]=prefix.count == 2 && measured.sent.count == wireCount
        measured.debugStartupPrefixObserver={prefix.append($0)}
        measured.observeDebugStartupPrefix(.helloObserved,childStartupUptimes:decoded)
        checks["childValuesTravelOnSameTicketGenerationAndPID"]=prefix.count == 3
            && prefix.last?.childStartupUptimes == decoded && decoded != nil
            && prefix.last?.ticketID == newerTicket.id && prefix.last?.intentEpoch == newerTicket.epoch
            && prefix.last?.transportGeneration == measured.sessionGeneration && prefix.last?.daemonPID == 123
            && prefix.last?.phase == .helloObserved && prefix.last?.requestID == nil
            && measured.sent.count == wireCount
        print(String(data:try JSONSerialization.data(withJSONObject:checks,options:.sortedKeys),encoding:.utf8)!)
    }
}
'''


IDLE_TAIL = r'''
}
@main enum Harness {
    @MainActor static func main() throws {
        var checks:[String:Bool]=[:]
        let registry=DaemonPlaybackProcessRegistry.shared
        let web=PlaybackSwitchTicket(epoch:2,id:UUID(),runtime:.web)
        let next=PlaybackSwitchTicket(epoch:3,id:UUID(),runtime:.scene)
        let preparedQuality=SceneRenderQuality(shadows:.medium,textures:.performance,antiAliasing:.msaa2)
        let preparation=SceneRenderPreparation(quality:preparedQuality,inPlaceReflectionSupport:.prepared)
        func active()->(SceneDaemonClient,PlaybackSwitchEndpoint,UUID,DaemonProcessTransport) {
            let client=SceneDaemonClient(),request=UUID(),child=DaemonProcessTransport()
            let ticket=PlaybackSwitchTicket(epoch:1,id:UUID(),runtime:.scene)
            client.transport=child;client.endpointReady=true;client.requestRetirementSchemaVersion=1
            client.pendingIntent = .init(recordID:"A");client.pendingRequestID=request;client.pendingSwitchTicket=ticket
            client.pendingResourceLifetime = .init(lifetime:PlaybackResourceLifetime(),recordID:"A")
            client.requestResourceLifetimes[request]=client.pendingResourceLifetime!.lifetime
            var endpoint:PlaybackSwitchEndpoint?
            client.switchPrepared={_,value in endpoint=value}
            _=client.reportPreparedSwitch(requestID:request,preparation:preparation)
            client.pendingSwitchExecution!.presented=true;endpoint!.finalize();client.sent=[]
            return (client,endpoint!,request,child)
        }
        func ack(_ client:SceneDaemonClient,_ request:UUID,_ operation:String,retired:Any?=true,
                 accepted:Any=true,generation:UInt64=7) {
            var payload:[String:Any]=["operationID":operation,"requestID":request.uuidString,"accepted":accepted]
            if let retired {payload["requestRetired"]=retired}
            client.handleSwitchControlResult(payload,generation:generation)
        }
        func operation(_ client:SceneDaemonClient)->String {client.sent.last!["operationID"] as! String}
        func exit(_ client:SceneDaemonClient,_ child:DaemonProcessTransport) {
            child.isRunning=false;client.handleTermination(status:0,generation:7)
        }
        func demand(_ client:SceneDaemonClient,_ requires:Bool,_ epoch:UInt64) {
            client.handleAudioSpectrumDemand(["requiresSpectrum":requires,
                "includesDaemonProcessOutput":false,"scopeEpoch":epoch],generation:7)
        }
        // Process.isRunning can turn false before the main loop drains both pipes.
        let (recovering, _, _, departing) = active()
        let ticket = recovering.activeSwitchTicket
        let lease = recovering.activeResourceLifetime?.lifetime
        departing.isRunning = false
        recovering.warmSession()
        checks["prewarmLeavesUndeliveredExitWithItsOwner"] = recovering.transport === departing
            && recovering.sessionGeneration == 7 && recovering.spawns == 0
        exit(recovering, departing)
        recovering.warmSession()
        checks["pendingRecoveryKeepsItsSelectionAndLease"] = recovering.transport == nil
            && recovering.pendingIntent?.recordID == "A" && recovering.pendingSwitchTicket == ticket
            && recovering.pendingResourceLifetime?.lifetime === lease && recovering.restartReasons.count == 1

        // A user replacement arriving after physical exit must not supersede
        // the callback that preserves the previous committed selection.
        for failed in [false, true] {
            let (switching, _, originalRequest, exited) = active()
            let original = switching.activeSwitchTicket
            let lease = switching.activeResourceLifetime?.lifetime
            exited.isRunning = false
            switching.prepareSwitch(.init(recordID: "B"), ticket: next, resourceLifetime: nil)
            checks["replacementWaitsForOriginalExit_\(failed)"] = switching.transport === exited
                && switching.sessionGeneration == 7 && switching.pendingSwitchTicket == next
                && switching.pendingRequestID == nil && switching.spawns == 0
            switching.consumeOutput(try DaemonNewlineJSON.encodeJSONObject([
                "v": 2, "event": "launchResourcesReleased", "requestID": originalRequest.uuidString,
                "resourcesRetired": true
            ]), generation: 7)
            checks["originalTailStillReleasesItsWireLease_\(failed)"] = switching.requestResourceLifetimes[originalRequest] == nil
            exit(switching, exited)
            checks["exitPreservesRecoveryBehindReplacement_\(failed)"] = switching.committedSwitchRecovery?.ticket == original
                && switching.committedSwitchRecovery?.resourceLifetime === lease
                && switching.pendingSwitchTicket == next && switching.activeIntent == nil
                && switching.restartReasons.count == 1
            _ = switching.ensureSession()
            switching.replayPendingIntent()
            let replacement = switching.pendingRequestID!
            if failed {
                var reported: PlaybackSwitchTicket?
                switching.switchFailed = { ticket, _ in reported = ticket }
                switching.handleLaunchState(["phase": "failed", "recordID": "B",
                    "requestID": replacement.uuidString, "message": "unavailable"])
                checks["failedReplacementReusesOriginalTicketAndLease"] = reported == next
                    && switching.pendingSwitchTicket == original && switching.pendingRequestID != nil
                    && switching.pendingRequestID != originalRequest && switching.pendingRequestID != replacement
                    && switching.pendingResourceLifetime?.lifetime === lease
            } else {
                var endpoint: PlaybackSwitchEndpoint?
                switching.switchPrepared = { _, value in endpoint = value }
                _ = switching.reportPreparedSwitch(requestID: replacement)
                switching.pendingSwitchExecution?.presented = true
                endpoint?.finalize()
                checks["successfulReplacementNeverReloadsOriginal"] = switching.activeSwitchTicket == next
                    && switching.activeRequestID == replacement && switching.committedSwitchRecovery == nil
                    && switching.sent.filter { $0["cmd"] as? String == "loadScene" }.count == 1
            }
            let child = switching.transport!
            switching.stop()
            child.isRunning = false
            switching.handleTermination(status: 0, generation: 8)
        }

        let (recoverTopology, _, oldTopologyRequest, oldTopologyChild) = active()
        recoverTopology.pendingIntent = .init(recordID: "B")
        recoverTopology.pendingSwitchTicket = next
        recoverTopology.pendingRequestID = UUID()
        let promoted = SceneDaemonClient.SwitchExecution(ticket: next,
            requestID: recoverTopology.pendingRequestID!, generation: 7, transport: oldTopologyChild, preparation: nil)
        promoted.presented = true
        recoverTopology.pendingSwitchExecution = promoted
        NSScreen.screens = [.init(displayID: 2, modeRefreshRate: 50), .init(displayID: 3, modeRefreshRate: 50)]
        recoverTopology.updateDisplayConfiguration(multiDisplayEnabled: true)
        checks["liveHandoffKeepsItsFirstFrameGeometry"] = recoverTopology.deferredDisplayConfigurationUpdate
            && recoverTopology.displayConfiguration.map(\.displayID) == [1]
            && recoverTopology.pendingRequestID == promoted.requestID
        let topologyRecoveryLease = PlaybackResourceLifetime()
        let afterPromotion = PlaybackSwitchTicket(epoch: 4, id: UUID(), runtime: .scene)
        recoverTopology.prepareSwitch(.init(recordID: "C"), ticket: afterPromotion, resourceLifetime: topologyRecoveryLease)
        exit(recoverTopology, oldTopologyChild)
        _ = recoverTopology.ensureSession()
        // The next hello, not a departed child or the old screen collection,
        // projects the latest value before the first recovery load command.
        let helloData = try DaemonNewlineJSON.encodeJSONObject(["v": 2, "role": "scene-daemon"])
        recoverTopology.endpointReady = false
        recoverTopology.consumeOutput(helloData, generation: 7)
        checks["staleHelloCannotConsumeDeferredDisplayChange"] = recoverTopology.deferredDisplayConfigurationUpdate
            && recoverTopology.sent.isEmpty && recoverTopology.pendingRequestID == nil
        NSScreen.screens = [.init(displayID: 4, modeRefreshRate: 48), .init(displayID: 5, modeRefreshRate: 48)]
        recoverTopology.consumeOutput(helloData, generation: 8)
        let recoveredCommands = recoverTopology.sent
        let recoveredDisplays = recoveredCommands.first?["screens"] as? [[String: Any]]
        checks["newHelloProjectsLatestDisplayScopeBeforeLoad"] = recoveredCommands.first?["cmd"] as? String == "setDisplayConfiguration"
            && recoveredDisplays?.compactMap { $0["id"] as? UInt32 } == [4, 5]
            && recoveredCommands.filter { $0["cmd"] as? String == "setDisplayConfiguration" }.count == 1
            && recoveredCommands.filter { $0["cmd"] as? String == "loadScene" }.count == 1
            && !recoverTopology.deferredDisplayConfigurationUpdate && recoverTopology.cadenceNotifications == 1
            && recoverTopology.configuredAnimationCadenceLimit == 48
        checks["displayReplayPreservesQueuedSelectionAndRecovery"] = recoverTopology.pendingSwitchTicket == afterPromotion
            && recoverTopology.pendingResourceLifetime?.lifetime === topologyRecoveryLease
            && recoverTopology.pendingRequestID != oldTopologyRequest && recoverTopology.pendingRequestID != promoted.requestID
            && recoverTopology.committedSwitchRecovery?.ticket == next
        let topologyChild = recoverTopology.transport!
        recoverTopology.stop()
        topologyChild.isRunning = false
        recoverTopology.handleTermination(status: 0, generation: 8)
        NSScreen.screens = [.init(displayID: 1, modeRefreshRate: 120)]
        let empty = SceneDaemonClient()
        empty.warmSession()
        let unused = empty.transport!
        empty.warmSession()
        checks["repeatedPrewarmReusesOneProcess"] = empty.spawns == 1 && empty.transport === unused
        unused.isRunning = false
        empty.handleTermination(status: 0, generation: empty.sessionGeneration)
        empty.warmSession()
        let replacement = empty.transport!
        empty.prepareSwitch(.init(recordID: "B"), ticket: next, resourceLifetime: PlaybackResourceLifetime())
        checks["prewarmAfterExitCanStillBeAdopted"] = empty.spawns == 2 && replacement !== unused
            && empty.transport === replacement && empty.pendingRequestID != nil && empty.restartReasons.isEmpty
        let (rollback,_,_,rollbackChild)=active()
        rollback.invalidateRetainedTransport(for:.web)
        checks["newNonSceneIntentPreservesCommittedRollbackOutput"]=rollback.activeIntent?.recordID == "A"
            && rollback.transport === rollbackChild && rollbackChild.gracefulStops == 0
            && !rollback.hasRetainedOrRetiringTransport
        let preparationBeforeStop=rollback.activeRenderPreparation
        rollback.stop()
        checks["stopClearsCommittedQualityBeforePhysicalExit"]=preparationBeforeStop == preparation
            && rollback.activeRenderPreparation == nil && rollbackChild.isRunning
        exit(rollback,rollbackChild)
        let (reprepare,_,previousRequest,sameChild)=active()
        let replacementTicket=PlaybackSwitchTicket(epoch:2,id:UUID(),runtime:.scene)
        let replacementLease=PlaybackResourceLifetime()
        reprepare.prepareSwitch(.init(recordID:"B"),ticket:replacementTicket,resourceLifetime:replacementLease)
        let oldCandidate=reprepare.pendingRequestID
        reprepare.sent=[]
        reprepare.sceneRenderQuality = .init(postProcessing:.disabled)
        reprepare.repreparePendingSwitch(replacementTicket)
        let newCandidate=reprepare.pendingRequestID
        let cancellation=reprepare.sent.first { $0["cmd"] as? String == "cancelCandidate" }
        let refreshedLoad=reprepare.sent.first { $0["cmd"] as? String == "loadScene" }
        checks["sameTicketReprepareKeepsActiveSceneAndRetiresOnlyTheOldWire"] =
            oldCandidate != nil && newCandidate != nil && oldCandidate != newCandidate
            && cancellation?["requestID"] as? String == oldCandidate?.uuidString
            && refreshedLoad?["requestID"] as? String == newCandidate?.uuidString
            && refreshedLoad?["scenePostProcessing"] as? String == "disabled"
            && reprepare.pendingSwitchTicket == replacementTicket && reprepare.launchState == nil
            && reprepare.transport === sameChild && reprepare.activeRequestID == previousRequest
            && newCandidate.flatMap { reprepare.requestResourceLifetimes[$0] } === replacementLease
        let (invalidated,invalidatedEndpoint,invalidatedRequest,invalidatedChild)=active()
        var invalidatedDone=0
        invalidatedEndpoint.retire(web){invalidatedDone += 1}
        let invalidatedOperation=operation(invalidated)
        invalidated.invalidateRetainedTransport(for:.scene)
        checks["sceneIntentPreservesInFlightRetirementForAdoption"]=invalidated.hasRequestRetirementControl
            && invalidated.transport === invalidatedChild && invalidatedChild.gracefulStops == 0
        invalidated.invalidateRetainedTransport(for:.video)
        ack(invalidated,invalidatedRequest,invalidatedOperation)
        checks["newNonSceneIntentRevokesStrongRetentionAndLateAck"]=invalidatedDone == 0
            && invalidated.transport == nil && invalidated.idleTransport == nil
            && invalidatedChild.gracefulStops == 1 && invalidated.hasRetainedOrRetiringTransport
        exit(invalidated,invalidatedChild)
        checks["retiringPredicateClearsOnlyAtPhysicalExit"]=invalidatedDone == 1
            && !invalidated.hasRetainedOrRetiringTransport
        let otherRuntimes:[WallpaperRuntimeKind?]=[.web,.video,.systemStill,nil]
        for runtime in otherRuntimes {
            let (client,endpoint,request,child)=active()
            endpoint.retire(web){};ack(client,request,operation(client))
            let token=client.idleTransport!
            client.invalidateRetainedTransport(for:.scene)
            checks["scenePreservesIdle_"+String(describing:runtime)]=client.idleTransport === token
                && child.gracefulStops == 0 && client.hasRetainedOrRetiringTransport
            client.invalidateRetainedTransport(for:runtime)
            token.deadline?.perform()
            checks["nonSceneRetiresIdle_"+String(describing:runtime)]=client.transport == nil
                && client.idleTransport == nil && child.gracefulStops == 1
                && client.hasRetainedOrRetiringTransport
            exit(client,child)
            checks["idleExitEndsOptionalSuppression_"+String(describing:runtime)] = !client.hasRetainedOrRetiringTransport
        }
        // Round trips from the producer's fractional milliseconds use its
        // newline framing and the real client dispatch/first-frame path.
        let (clockClient, _, clockRequest, clockChild) = active()
        let stampName = Notification.Name.sceneWallpaperFirstFrameDidPresent
        var stamps: [UInt64] = []
        let clockObserver = NotificationCenter.default.addObserver(forName: stampName, object: nil, queue: nil) { note in
            guard let value = note.object as? SceneFramePresentation, value.requestID == clockRequest else { return }
            let uptime = value.uptimeMicros
            MainActor.assumeIsolated { stamps.append(uptime) }
        }
        let systemUptime = (ProcessInfo.processInfo.systemUptime * 1_000_000).rounded(.towardZero) / 1_000
        for milliseconds in [0, 2.1259, systemUptime] {
            let framed = try DaemonNewlineJSON.encodeJSONObject([
                "v": 2, "event": "firstFramePresented", "requestID": clockRequest.uuidString,
                "recordID": "A", "uptimeMs": milliseconds
            ])
            clockClient.consumeOutput(framed, generation: clockClient.sessionGeneration)
        }
        NotificationCenter.default.removeObserver(clockObserver)
        checks["presentationWireKeepsOrdinaryUptimePrecision"] =
            stamps == [0, 2_125, UInt64(systemUptime * 1_000)]
                && clockClient.activeRequestID == clockRequest
        clockClient.stop()
        exit(clockClient, clockChild)
        let (a,ea,ra,ca)=active();weak var oldLease=a.activeResourceLifetime?.lifetime
        let audio=WallpaperEngine.shared
        demand(a,true,1)
        checks["activeScopeCanRequestSpectrum"]=audio.demands.last?.0.scopeEpoch == 1
            && audio.demands.last?.0.requiresSpectrum == true
        var retiredA=0;ea.retire(web){retiredA += 1}
        let opa=operation(a)
        let pendingAudioCount=audio.demands.count
        demand(a,true,1)
        checks["retirementRejectsLatePositiveSpectrum"]=audio.demands.count == pendingAudioCount
            && !a.audioSpectrumDemand.requiresSpectrum && a.audioSpectrumDemandGeneration == nil
            && audio.demands.last?.0 == SceneAudioSpectrumCaptureDemand.none
        demand(a,false,0)
        checks["retirementStillAcceptsCurrentNone"]=audio.demands.count == pendingAudioCount + 1
            && a.audioSpectrumDemand == .none && a.audioSpectrumDemandGeneration == 7
        checks["qualifiedHandoffUsesSameRequestAndControl"]=retiredA == 0 && a.switchControls.count == 1
            && a.sent.last?["cmd"] as? String == "retireOutput"
            && a.sent.last?["requireRequestRetirement"] as? Bool == true
            && a.sent.last?["requestID"] as? String == ra.uuidString && a.activeIntent == nil
            && a.transport === ca && ca.gracefulStops == 0
        a.requestResourceLifetimes.removeValue(forKey:ra)
        checks["strongControlRetainsOldLeaseDespiteOrdinaryRelease"]=oldLease != nil
        ack(a,ra,UUID().uuidString);ack(a,UUID(),opa);ack(a,ra,opa,generation:6)
        checks["foreignAckCannotCreateIdle"]=retiredA == 0 && a.idleTransport == nil && a.switchControls.count == 1
        var cancelledQueued=false
        let b=PlaybackSwitchTicket(epoch:2,id:UUID(),runtime:.scene)
        a.prepareSwitch(.init(recordID:"B"),ticket:b,resourceLifetime:PlaybackResourceLifetime())
        a.cancelSwitch(ticket:b){cancelledQueued=true}
        a.prepareSwitch(.init(recordID:"C"),ticket:next,resourceLifetime:PlaybackResourceLifetime())
        a.replayPendingIntent()
        checks["queueAndCancellationDoNotSendLoadBeforeRetirement"]=cancelledQueued
            && a.queuedSwitchPreparation?.ticket == next
            && !a.sent.contains{$0["cmd"] as? String == "loadScene"}
        a.sceneRenderQuality = .init(postProcessing: .ultraDisplayHDR, shadows: .medium,
            volumeLighting: .disabled, reflections: .disabled)
        ack(a,ra,opa)
        let newRequest=a.pendingRequestID
        checks["successfulRetirementAdoptsSameProcessWithFreshRequest"]=retiredA == 1 && oldLease == nil
            && a.switchControls.isEmpty && a.idleTransport == nil && a.transport === ca
            && a.sessionGeneration == 7 && a.pendingIntent?.recordID == "C"
            && newRequest != nil && newRequest != ra && a.spawns == 0
            && a.sent.filter{$0["cmd"] as? String == "loadScene"}.count == 1
        let newLoad = a.sent.first { $0["cmd"] as? String == "loadScene" }
        checks["newLoadProjectsLatestRenderQualityAfterRetirement"] =
            newLoad?["scenePostProcessing"] as? String == "displayHDR"
            && newLoad?["shadowQuality"] as? String == "medium"
            && newLoad?["pointVolumeQuality"] as? String == "disabled"
            && newLoad?["reflectionQuality"] as? String == "disabled"
        ack(a,ra,opa)
        checks["duplicateAckDoesNotReplayOrFinishTwice"]=retiredA == 1 && a.pendingRequestID == newRequest
        a.stop();exit(a,ca)

        let (legacy,el,rl,cl)=active();var legacyDone=false;el.retire(web){legacyDone=true}
        let opl=operation(legacy);legacy.requestLaunch(.init(recordID:"legacy"));legacy.replayPendingIntent()
        checks["legacyLoadUsesOriginalQueueAndWaits"]=legacy.queuedSwitchPreparation?.ticket == nil
            && legacy.queuedSwitchPreparation?.request.recordID == "legacy" && legacy.pendingRequestID == nil
            && !legacy.sent.contains{$0["cmd"] as? String == "loadScene"}
        ack(legacy,rl,opl)
        checks["legacyLoadResumesOnlyAfterPositiveRetirement"]=legacyDone && legacy.transport === cl
            && legacy.pendingIntent?.recordID == "legacy" && legacy.pendingRequestID != nil && legacy.spawns == 0
        legacy.stop();exit(legacy,cl)

        for (name,value) in [("missing",nil),("false",false as Any?),("numeric",1 as Any?)] {
            let (client,endpoint,request,child)=active();var done=0
            endpoint.retire(web){done += 1};let op=operation(client)
            ack(client,request,op,retired:value)
            checks["unqualifiedAckWaitsForExit_"+name]=done == 0 && client.idleTransport == nil
                && child.terminations == 1 && client.switchControls.count == 1
            exit(client,child)
            checks["physicalExitSettlesFailedRetirement_"+name]=done == 1 && client.switchControls.isEmpty
                && client.transport == nil && client.idleTransport == nil
        }
        let (old,eo,_,co)=active();old.requestRetirementSchemaVersion=nil;var oldDone=false
        eo.retire(web){oldDone=true}
        checks["oldChildUsesOriginalPhysicalExit"]=old.transport == nil && co.gracefulStops == 1 && !oldDone
        exit(old,co);checks["oldChildCompletesAfterExit"]=oldDone
        let (normal,en,_,cn)=active();var normalDone=false;en.retire(nil){normalDone=true}
        checks["ordinaryRetireNeverBecomesIdle"]=normal.transport == nil && cn.gracefulStops == 1 && !normalDone
        exit(normal,cn);checks["ordinaryRetireWaitsForPhysicalExit"]=normalDone

        let (idle,ei,ri,ci)=active();var idleDone=false;ei.retire(web){idleDone=true};ack(idle,ri,operation(idle))
        let oldToken=idle.idleTransport!,oldTimer=oldToken.deadline!
        let idleAudioCount=audio.demands.count
        demand(idle,true,11)
        checks["idleRejectsLatePositiveSpectrum"]=audio.demands.count == idleAudioCount
            && !idle.audioSpectrumDemand.requiresSpectrum
        demand(idle,false,0)
        checks["idleStillAcceptsCurrentNone"]=audio.demands.count == idleAudioCount + 1
            && idle.audioSpectrumDemand == .none && idle.audioSpectrumDemandGeneration == 7
        checks["positiveAckCreatesOneBoundedIdleIdentity"]=idleDone && idle.idleTransport?.transport === ci
            && idle.activeIntent == nil && idle.pendingIntent == nil && idle.switchControls.isEmpty
        idle.prepareSwitch(.init(recordID:"new"),ticket:next,resourceLifetime:PlaybackResourceLifetime())
        oldTimer.perform()
        checks["oldIdleTimerCannotStopAdoptedTransport"]=idle.idleTransport == nil && idle.transport === ci
            && !idle.stopped && idle.pendingIntent?.recordID == "new" && ci.gracefulStops == 0
        demand(idle,true,12)
        checks["newAdoptedScopeCanRequestSpectrum"]=audio.demands.count == idleAudioCount + 2
            && idle.audioSpectrumDemand.scopeEpoch == 12 && idle.audioSpectrumDemand.requiresSpectrum
            && audio.demands.last?.0.scopeEpoch == 12 && audio.demands.last?.1 == 7
        idle.stop();exit(idle,ci)
        let (expiry,ee,re,ce)=active();ee.retire(web){};ack(expiry,re,operation(expiry))
        let expiryTimer=expiry.idleTransport!.deadline!;expiryTimer.perform();expiryTimer.perform()
        checks["exactIdleExpiryUsesOriginalStopOnce"]=expiry.idleTransport == nil && expiry.transport == nil
            && ce.gracefulStops == 1 && expiry.retiringTransports[7] === ce
        exit(expiry,ce)
        let (stopped,es,rs,cs)=active();weak var stoppedLease=stopped.activeResourceLifetime?.lifetime
        var stoppedDone=0;es.retire(web){stoppedDone += 1};let ops=operation(stopped)
        stopped.requestResourceLifetimes.removeValue(forKey:rs);stopped.stop();ack(stopped,rs,ops)
        checks["stopAndLateAckDoNotReleaseControlOrCreateIdle"]=stoppedDone == 0 && stoppedLease != nil
            && stopped.transport == nil && stopped.idleTransport == nil && cs.gracefulStops == 1
        exit(stopped,cs)
        checks["stopReleasesOldControlLeaseOnlyAfterExit"]=stoppedDone == 1 && stoppedLease == nil
        let (reentrant,er,rr,cr)=active()
        let latest=PlaybackSwitchTicket(epoch:4,id:UUID(),runtime:.scene)
        er.retire(web){reentrant.prepareSwitch(.init(recordID:"latest"),ticket:latest,resourceLifetime:nil)}
        let opr=operation(reentrant)
        reentrant.prepareSwitch(.init(recordID:"queued-old"),ticket:next,resourceLifetime:nil)
        ack(reentrant,rr,opr)
        checks["reentrantCompletionCannotReplayOlderQueuedSelection"]=reentrant.pendingIntent?.recordID == "latest"
            && reentrant.pendingSwitchTicket == latest && reentrant.queuedSwitchPreparation == nil
            && reentrant.sent.filter{$0["cmd"] as? String == "loadScene"}.count == 1
        reentrant.stop();exit(reentrant,cr)
        let (closed,ec,rc,cc)=active();ec.retire(web){};registry.acceptsNewProcesses=false
        ack(closed,rc,operation(closed))
        checks["registryCloseCannotCreateOrAdoptIdle"]=closed.transport == nil && closed.idleTransport == nil
            && cc.gracefulStops == 1 && !closed.ensureSession()
        exit(closed,cc);registry.acceptsNewProcesses=true
        let hello=SceneDaemonClient();hello.transport=DaemonProcessTransport()
        var wireCount=0;hello.debugStartupWireObserver={generation,pid,_,_ in
            precondition(generation == 7 && pid == 123);wireCount += 1
        }
        for (name,raw,expected) in [("integer","1",true),("bool","true",false),
            ("float","1.0",false),("string","\"1\"",false),("other","2",false),("negative","-1",false)] {
            let json="{\"v\":2,\"role\":\"scene-daemon\",\"requestRetirementSchemaVersion\":"+raw+"}\n"
            hello.consumeOutput(Data(json.utf8),generation:7)
            checks["helloCapabilityStrict_"+name]=(hello.requestRetirementSchemaVersion == 1) == expected
                && hello.endpointReady
        }
        let observed=wireCount
        hello.consumeOutput(Data("{\"v\":2,\"role\":\"scene-daemon\",\"requestRetirementSchemaVersion\":1}\n".utf8),generation:6)
        checks["originalGenerationAdmissionStillOwnsWireTap"]=wireCount == observed
        let (rasterClient, _, rasterRequest, rasterChild) = active()
        func deliver(_ request: UUID, _ generation: UInt64, _ displays: [SceneRasterDisplayStatus]) throws {
            var data = try JSONSerialization.data(withJSONObject: [
                "v": 2, "event": "animationCadenceChanged", "requestID": request.uuidString,
                "requestedFPS": 60, "effectiveFPS": 60, "rasterDisplays": displays.map(\.wireObject),
            ])
            data.append(0x0a)
            rasterClient.consumeOutput(data, generation: generation)
        }
        let firstDisplays: [SceneRasterDisplayStatus] = [
            .init(displayID: 17, samples: 4, shadow: .active([.init(family: .point, face: 1024, limit: .lightFamily)])),
            .init(displayID: 29, samples: nil, shadow: .noReceiver),
        ]
        let nextDisplays: [SceneRasterDisplayStatus] = [
            .init(displayID: 17, samples: 1, fallback: .compatiblePathUnavailable, shadow: .disabled),
        ]
        try deliver(rasterRequest, 7, firstDisplays)
        try deliver(UUID(), 7, nextDisplays)
        try deliver(rasterRequest, 6, nextDisplays)
        checks["onlyTheMatchingActiveRequestAndGenerationCanPublishRaster"] = rasterClient.activeRasterDisplayStatuses == firstDisplays
        try deliver(rasterRequest, 7, nextDisplays)
        checks["aCurrentReceiptReplacesThePreviousDisplayList"] = rasterClient.activeRasterDisplayStatuses == nextDisplays
        rasterClient.stop()
        exit(rasterClient, rasterChild)

        func resetCommands(_ client: SceneDaemonClient) -> [[String: Any]] {
            client.sent.filter { $0["cmd"] as? String == "resetScriptStorage" }
        }
        func resetReply(_ client: SceneDaemonClient, operationID: Any, changed: Any,
                        generation: UInt64 = 7) throws {
            var data = try JSONSerialization.data(withJSONObject: [
                "v": 2, "event": "scriptStorageResetResult", "operationID": operationID,
                "changed": changed
            ])
            data.append(0x0a)
            client.consumeOutput(data, generation: generation)
        }
        let (pendingReset, _, _, pendingChild) = active()
        pendingReset.prepareSwitch(.init(recordID: "A"), ticket: next, resourceLifetime: nil)
        let sameWorkRequest = pendingReset.pendingRequestID!
        var pendingOutcome: Result<Bool, Error>?
        pendingReset.resetScriptStorage(for: "A") { pendingOutcome = $0 }
        checks["storageResetWaitsForTheSameWorkCandidate"] = resetCommands(pendingReset).isEmpty
            && pendingReset.pendingRequestID == sameWorkRequest && pendingOutcome == nil
        pendingReset.commitPresentedScene(requestID: sameWorkRequest)
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        let pendingOperation = resetCommands(pendingReset).last?["operationID"] as? String
        checks["storageResetUsesTheCandidateTerminalBoundary"] = pendingOutcome == nil
            && pendingOperation != nil && pendingReset.activeRequestID == sameWorkRequest
        checks["foreignStorageReceiptsLeaveTheCurrentResetPending"] = false
        if let pendingOperation {
            try resetReply(pendingReset, operationID: UUID().uuidString, changed: true)
            try resetReply(pendingReset, operationID: pendingOperation, changed: true, generation: 6)
            checks["foreignStorageReceiptsLeaveTheCurrentResetPending"] = pendingOutcome == nil
            try resetReply(pendingReset, operationID: pendingOperation, changed: true)
        }
        checks["storageResetReloadsOnlyTheMatchingActiveRequest"] = (try? pendingOutcome?.get()) == true
        pendingReset.stop(); exit(pendingReset, pendingChild)

        let (scopedReset, _, _, scopedChild) = active()
        var olderOutcome: Result<Bool, Error>?, latestOutcome: Result<Bool, Error>?
        scopedReset.resetScriptStorage(for: "A") { olderOutcome = $0 }
        scopedReset.resetScriptStorage(for: "A") { latestOutcome = $0 }
        checks["sameWorkResetSharesTheWireCommandAndSupersedesThePreviousCaller"] = false
        if case .failure(let error)? = olderOutcome {
            checks["sameWorkResetSharesTheWireCommandAndSupersedesThePreviousCaller"] =
                error is CancellationError && resetCommands(scopedReset).count == 1
        }
        let scopedOperation = operation(scopedReset)
        scopedReset.activeIntent = .init(recordID: "B"); scopedReset.activeRequestID = UUID()
        scopedReset.activeIntent = .init(recordID: "A"); scopedReset.activeRequestID = UUID()
        try resetReply(scopedReset, operationID: scopedOperation, changed: true)
        checks["storageResetDoesNotReloadAfterLeavingAndReturningToTheSameWork"] = (try? latestOutcome?.get()) == false
        scopedReset.resetScriptStorage(for: "A") { latestOutcome = $0 }
        try resetReply(scopedReset, operationID: operation(scopedReset), changed: 1)
        if case .failure? = latestOutcome { checks["storageResetRejectsANumericBooleanReceipt"] = true }
        else { checks["storageResetRejectsANumericBooleanReceipt"] = false }
        scopedReset.resetScriptStorage(for: "A") { latestOutcome = $0 }
        try resetReply(scopedReset, operationID: operation(scopedReset), changed: false)
        checks["emptyStorageDoesNotReloadTheMatchingActiveRequest"] = (try? latestOutcome?.get()) == false
        scopedReset.stop(); exit(scopedReset, scopedChild)

        let (restartedReset, _, _, oldWriter) = active()
        var restartedOutcome: Result<Bool, Error>?
        restartedReset.resetScriptStorage(for: "A") { restartedOutcome = $0 }
        let oldResetOperation = operation(restartedReset)
        restartedReset.stop()
        restartedReset.sessionGeneration = 8
        restartedReset.transport = DaemonProcessTransport()
        restartedReset.endpointReady = true
        restartedReset.requestLaunch(.init(recordID: "A"))
        let loadBeforeExit = restartedReset.sent.contains { $0["cmd"] as? String == "loadScene" }
        checks["sameWorkLoadWaitsForTheRetiringStorageWriter"] = !loadBeforeExit && restartedOutcome == nil
        exit(restartedReset, oldWriter)
        checks["deadStorageWriterCannotSettleTheRetriedReset"] = false
        if resetCommands(restartedReset).count == 2,
           let replacementOperation = resetCommands(restartedReset).last?["operationID"] {
            try resetReply(restartedReset, operationID: oldResetOperation, changed: true)
            checks["deadStorageWriterCannotSettleTheRetriedReset"] = restartedOutcome == nil
            try resetReply(restartedReset, operationID: replacementOperation, changed: true, generation: 8)
        }
        let commandsAfterExit = restartedReset.sent.compactMap { $0["cmd"] as? String }
        checks["retiredStorageWriterHandsResetToTheReplacementBeforeLoad"] =
            resetCommands(restartedReset).count == 2 && restartedReset.pendingRequestID != nil
            && (try? restartedOutcome?.get()) == false
            && commandsAfterExit.lastIndex(of: "resetScriptStorage").map {
                $0 < (commandsAfterExit.lastIndex(of: "loadScene") ?? 0)
            } == true
        let (coldReset, _, _, coldWriter) = active()
        var coldOutcome: Result<Bool, Error>?
        coldReset.stop()
        coldReset.resetScriptStorage(for: "A") { coldOutcome = $0 }
        checks["coldResetWaitsForTheLastWriterToExit"] = SceneScriptLocalStorageSession.cleared.isEmpty
            && resetCommands(coldReset).isEmpty && coldOutcome == nil
        exit(coldReset, coldWriter)
        checks["noReplacementUsesTheExistingColdStorageOwnerExactlyOnce"] =
            SceneScriptLocalStorageSession.cleared == ["A"] && (try? coldOutcome?.get()) == false
        print(String(data:try JSONSerialization.data(withJSONObject:checks,options:.sortedKeys),encoding:.utf8)!)
    }
}
'''

class SceneDaemonSwitchCancellationTests(unittest.TestCase):

    def test_request_retirement_idle_adoption_queue_and_physical_exit(self):
        client = (IPC / "SceneDaemonClient.swift").read_text()
        events = (IPC / "SceneDaemonClient+Events.swift").read_text()
        script_storage = IPC / "SceneDaemonClient+ScriptStorage.swift"
        protocol = (IPC / "SceneDaemonProtocol.swift").read_text()
        support = SUPPORT.replace("// PROTOCOL_BOOLEAN", method(protocol, "static func boolean(_ raw: Any?) -> Bool?"))
        support = support.replace("// PROTOCOL_QUALITY",
            method(protocol, "static func writeRenderQuality(_ quality: SceneRenderQuality, to payload: inout [String: Any])"))
        support = support.replace("// PROTOCOL_CADENCE", "\n".join(method(protocol, signature) for signature in (
            "static func animationCadenceEvent(_ payload: [String: Any]) -> (\n"
            "        requestID: UUID, requestedFPS: AnimationFrameRate, effectiveFPS: Double\n    )?",
            "private static func animationFrameRate(_ raw: Any?) -> AnimationFrameRate?",
            "private static func finiteDouble(_ raw: Any?) -> Double?",
            "private static func integer(_ raw: Any?) -> Int?",
            "private static func unsignedInteger(_ raw: Any?) -> UInt64?",
            "static func rasterDisplayStatuses(_ raw: Any?) -> [SceneRasterDisplayStatus]?",
            "private static func shadowUse(_ raw: Any?) -> SceneShadowUse?",
            "private static func volumeUse(_ raw: Any?) -> SceneVolumeUse?",
            "private static func textureUse(_ raw: Any?) -> SceneTextureUse?",
            "private static func textureBinding(_ raw: Any?) -> SceneTextureUse.Binding?",
            "private static func postProcessingUse(_ raw: Any?) -> ScenePostProcessingUse?",
        )))
        support = support.replace("    var activeRequestID:UUID?", "\n".join((
            "    var activeRequestID:UUID?",
            method(client, "nonisolated struct ActiveAnimationCadence: Equatable, Sendable"),
            "    var activeAnimationCadence:ActiveAnimationCadence?",
            "    var activeRasterDisplayStatuses: [SceneRasterDisplayStatus] = []",
        )))
        for signature in ("func ensureSession()->Bool", "func replayPendingIntent()"):
            support = support.replace(signature + " " + function_body(support, signature), "")
        support = support.replace("func stop() " + function_body(support, "func stop()"),
                                  "func stop(){stopped=true;stop(postsLaunchState:false)}")
        signature = "func revokeAudioSpectrumDemand(generation:UInt64)"
        support = support.replace(signature + " " + function_body(support, signature), "")
        support = support.replace("@MainActor final class SceneDaemonClient", r'''
struct SceneAudioSpectrumCaptureDemand:Equatable,Sendable {
    let requiresSpectrum:Bool
    let includesCurrentProcessOutput:Bool
    let scopeEpoch:UInt64
    static let none=Self(requiresSpectrum:false,includesCurrentProcessOutput:false,scopeEpoch:0)
}
@MainActor final class WallpaperEngine {
    static let shared=WallpaperEngine()
    var demands:[(SceneAudioSpectrumCaptureDemand,UInt64)]=[]
    func setSceneDaemonAudioSpectrumDemand(_ demand:SceneAudioSpectrumCaptureDemand,generation:UInt64) {
        demands.append((demand,generation))
    }
}
extension Notification.Name {
    static let sceneDaemonAudioSpectrumDemandDidChange=Notification.Name("audio-demand")
}
@MainActor final class SceneDaemonClient''')
        support = support.replace("    var sourceSchemaVersion:Int?",
            "    var audioSpectrumDemand=SceneAudioSpectrumCaptureDemand.none\n"
            "    var audioSpectrumDemandGeneration:UInt64?\n    var sourceSchemaVersion:Int?")
        support = support.replace("    var isPaused=false",
            "    var sceneRenderQuality = SceneRenderQuality()\n    var isPaused=false")
        support = support.replace("    var pendingIntent:ScenePlaybackLoadRequest?",
            method(client, "var pendingIntent: ScenePlaybackLoadRequest?")
            + "\n    var scriptStorageResets: [String: ScriptStorageReset] = [:]")
        support = support.replace("@MainActor final class SceneDaemonClient", """
@MainActor enum SceneScriptLocalStorageSession {
    static var cleared: [String] = []
    static func reset(recordID: String, owner: SceneScriptLocalStorageSession?) throws -> Bool {
        cleared.append(recordID)
        return true
    }
}
@MainActor final class SceneDaemonClient""")
        topology = (IPC / "SceneDaemonClient+DisplayConfiguration.swift").read_text()
        screen = (IPC.parent / "Frame/SceneScreenTopology.swift").read_text()
        support = support.replace("@MainActor final class SceneDaemonClient", r"""
@MainActor struct NSScreen {
    let displayID: UInt32
    let modeRefreshRate: Double
    static var screens = [Self(displayID: 1, modeRefreshRate: 120)]
}
struct SceneScreenTopology: Equatable {
    let displayID: UInt32
    let modeRefreshRate: Double?
    let frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let backingScaleFactor: CGFloat = 1
    let unknownModeRefreshLimit: Double? = nil
    static let conservativeCadenceLimit: Double = 60
    @MainActor static func capture(screens: [NSScreen]) -> [Self] {
        screens.map { .init(displayID: $0.displayID, modeRefreshRate: $0.modeRefreshRate) }
    }
    // DISPLAY_POLICY
}
@MainActor final class SceneDaemonClient""")
        support = support.replace("// DISPLAY_POLICY", "\n".join(method(screen, signature) for signature in (
            "static func hasSameGeometry(_ lhs: [Self], _ rhs: [Self]) -> Bool",
            "static func cadenceLimit(for screens: [Self]) -> Double",
        )))
        support = support.replace("func flushDeferredDisplayConfigurationUpdate() {}", """
    var deferredDisplayConfigurationUpdate = false, multiDisplayEnabled = true
    var displayConfiguration = SceneScreenTopology.capture(screens: NSScreen.screens)
    var configuredAnimationCadenceLimit: Double { SceneScreenTopology.cadenceLimit(for: displayConfiguration) }
    var cadenceNotifications = 0
    func notifyAnimationCadenceChanged() { cadenceNotifications += 1 }
""")
        support = support.replace("func sendDisplayConfiguration(){}", "")
        support += "\n" + "\n".join(method(topology, signature) for signature in (
            "var configuredWallpaperScreens: [NSScreen]",
            "func updateDisplayConfiguration(multiDisplayEnabled: Bool)",
            "func flushDeferredDisplayConfigurationUpdate()",
            "func adoptDeferredDisplayConfigurationForNewEndpoint()",
            "private func installDisplayConfiguration(_ configuration: [SceneScreenTopology])",
            "func sendDisplayConfiguration()",
        )) + "\n"
        double_stub = "    static func double(_ raw:Any?)->Double? { raw as? Double }"
        support = support.replace(double_stub,
            method(events, "private static func double(_ raw: Any?) -> Double?"))
        launch_models = (IPC.parent / "Session/SceneDesktopWallpaperLaunchModels.swift").read_text()
        support = support.replace("struct Reachability {}", method(launch_models,
            "nonisolated struct ScenePreparedCallbackPropertyReachability: Codable, Equatable, Sendable")
            + "\ntypealias Reachability = ScenePreparedCallbackPropertyReachability")
        support = support.replace("struct SceneWallpaperLaunchState " + function_body(support, "struct SceneWallpaperLaunchState"),
            method(launch_models, "nonisolated struct SceneWallpaperLaunchState: Equatable, Sendable"))
        signature = "func handleLaunchState(_ value:[String:Any])"
        support = support.replace("    " + signature + " " + function_body(support, signature), """
    func bindDeferredTextureUpdates(recordID: String?, requestID: UUID) {}
    func finishTextureReload(recordID: String?, outcome: Outcome) {}
""")
        actual = [method(client, signature) for signature in (
            "func cancelPreparationForRuntimeSwitch()",
            "func requestLaunch(_ request: ScenePlaybackLoadRequest)",
            "func startLaunch(_ request: ScenePlaybackLoadRequest, ticket: PlaybackSwitchTicket?)",
            "func warmSession()", "func ensureSession() -> Bool", "func replayPendingIntent()",
            "func stop(postsLaunchState: Bool)",
        )]
        actual += [method(events, signature) for signature in (
            "func handleTermination(status: Int32, generation: UInt64)",
            "func handleLaunchState(_ payload: [String: Any])",
            "func consumeOutput(_ data: Data, generation: UInt64)",
            "private func handleFirstFrame(_ payload: [String: Any])",
            "private var activeEventAdmission: SceneDaemonEventAdmission",
            "private static func integer(_ raw: Any?) -> Int?",
            "static func unsignedInteger(_ raw: Any?) -> UInt64?",
            "static func debugStartupUptimes(_ raw: Any?) -> [String: UInt64]?",
            "private func handleAudioSpectrumDemand(\n        _ payload: [String: Any],\n        generation: UInt64\n    )",
            "func revokeAudioSpectrumDemand(generation: UInt64)",
        )]
        for name in ("handleCandidatePrepared", "handleFrameStats",
                     "handlePropertyUpdateResult", "handleTextureUpdateResult", "handleShortcutUpdateResult",
                     "handleFrameCaptured", "handleFrameCaptureFailure"):
            actual.append(f"func {name}(_ payload:[String:Any]){{fatalError(\"unexpected event\")}}")
        for name in ("handleSystemMediaDemand", "handleSystemMediaAcknowledgement", "handleSystemMediaReplayRequest",
                     "handleAudioSpectrumPublication"):
            actual.append(f"func {name}(_ payload:[String:Any],generation:UInt64){{fatalError(\"unexpected event\")}}")
        actual.append("func publishFailure(code:String,message:String){fatalError(message)}")
        admission = method(protocol, "nonisolated struct SceneDaemonEventAdmission: Equatable, Sendable")
        with tempfile.TemporaryDirectory(prefix="mwx-scene-idle-retirement-") as directory:
            root = Path(directory)
            source = root / "Harness.swift"
            raster = method(protocol, "nonisolated struct SceneRasterDisplayStatus: Equatable, Sendable")
            source.write_text(admission + "\n" + raster + "\n" + support + "\n".join(actual) + IDLE_TAIL)
            binary = root / "idle"
            shared = [str(ROOT / "MyWallpaperX/Core/PlaybackControl" / name) for name in (
                "WallpaperRuntimeSwitch.swift", "PlaybackSwitchTransaction.swift", "PlaybackPerformanceProfile.swift")]
            built = subprocess.run(
                ["xcrun", "swiftc", "-swift-version", "6", "-D", "DEBUG", "-parse-as-library",
                 *shared, str(ROOT / "MyWallpaperX/Core/SteamWorkshopStorage/ScenePlaybackSource.swift"),
                 str(ROOT / "MyWallpaperX/Core/DaemonKit/DaemonNewlineJSON.swift"),
                 str(IPC / "SceneDaemonClient+SwitchEndpoint.swift"), str(script_storage), str(source), "-o", str(binary)],
                capture_output=True, text=True, timeout=60)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            checks = json.loads(result.stdout)
            for name, passed in checks.items():
                with self.subTest(name=name):
                    self.assertTrue(passed)

    def test_pending_revoke_before_hello_after_commit_and_real_presentation(self):
        client = (IPC / "SceneDaemonClient.swift").read_text()
        events = (IPC / "SceneDaemonClient+Events.swift").read_text()
        methods = [
            method(client, "func cancelPreparationForRuntimeSwitch()"),
            method(client, "func requestLaunch(_ request: ScenePlaybackLoadRequest)"),
            method(client, "func startLaunch(_ request: ScenePlaybackLoadRequest, ticket: PlaybackSwitchTicket?)"),
            method(events, "private func handleCandidatePrepared(_ payload: [String: Any])"),
            method(events, "private func handleFirstFrame(_ payload: [String: Any])"),
            method(events, "static func debugStartupUptimes(_ raw: Any?) -> [String: UInt64]?"),
            method(events, "static func unsignedInteger(_ raw: Any?) -> UInt64?"),
        ]
        with tempfile.TemporaryDirectory(prefix="mwx-scene-switch-cancel-") as directory:
            root = Path(directory)
            source = root / "Harness.swift"
            protocol = (IPC / "SceneDaemonProtocol.swift").read_text()
            support = SUPPORT.replace("// PROTOCOL_BOOLEAN", method(protocol, "static func boolean(_ raw: Any?) -> Bool?"))
            support = support.replace("// PROTOCOL_QUALITY", "\n".join(method(protocol, signature) for signature in (
                "static func renderPreparation(_ payload: [String: Any]) -> SceneRenderPreparation?",
                "private static func renderQuality(_ payload: [String: Any], fallback: SceneRenderQuality? = nil) -> SceneRenderQuality?",
            )))
            source.write_text(support + "\n".join(methods) + TAIL)
            binary = root / "harness"
            shared = []
            for name in ("WallpaperRuntimeSwitch.swift", "PlaybackSwitchTransaction.swift", "PlaybackPerformanceProfile.swift"):
                path = root / name
                path.write_bytes((ROOT / "MyWallpaperX/Core/PlaybackControl" / name).read_bytes())
                shared.append(str(path))
            compilation = subprocess.run(
                ["xcrun", "swiftc", "-D", "DEBUG", "-parse-as-library",
                 *shared,
                 str(ROOT / "MyWallpaperX/Core/SteamWorkshopStorage/ScenePlaybackSource.swift"),
                 str(ROOT / "MyWallpaperX/Core/DaemonKit/DaemonNewlineJSON.swift"),
                 str(IPC / "SceneDaemonClient+SwitchEndpoint.swift"), str(source), "-o", str(binary)],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(compilation.returncode, 0, compilation.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            checks = json.loads(result.stdout)
            for name, passed in checks.items():
                with self.subTest(name=name):
                    self.assertTrue(passed)


if __name__ == "__main__":
    unittest.main()
