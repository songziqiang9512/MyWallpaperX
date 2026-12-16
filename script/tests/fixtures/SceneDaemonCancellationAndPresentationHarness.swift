import Foundation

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
