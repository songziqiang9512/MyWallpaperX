import Foundation

@MainActor
func checkWebAuthorPreparationRecovery() {
    for mode in ["cancel", "expired", "exited", "scheduled", "transfer", "start-failed", "stop"] {
        let trace = WebExitRecoveryTrace(), host = trace.adapter
        let a = trace.start("A")
        trace.present(a)
        if mode == "scheduled" { a.transport.end() }
        let work = host.recoveryWorkItem
        let (ticket, effects) = trace.tx.begin(.web)
        trace.apply(effects)
        let id = UUID()
        host.prepareProcess(requestID: id, ticket: ticket)
        let empty = host.preparedProcess!
        if mode != "scheduled" { a.transport.end() }
        if mode == "expired" { empty.timeout!.perform() }
        if ["expired", "exited", "start-failed"].contains(mode) { empty.transport.end() }
        work?.perform()
        precondition(host.hasPendingRequest && host.pendingRecovery?.session === a
            && host.candidate == nil && host.recoveryWorkItem == nil, mode)
        if mode == "stop" {
            trace.apply(trace.tx.stop())
            host.handle(.stop)
            empty.transport.end()
            precondition(host.pendingRecovery == nil && host.recoveryWorkItem == nil && !host.hasPendingRequest)
            continue
        }
        if mode == "transfer" || mode == "start-failed" {
            let root = URL(fileURLWithPath: "/fixture/B", isDirectory: true)
            DaemonProcessTransport.failNextStart = mode == "start-failed"
            host.prepareSwitch(ticket: ticket, request: .init(id: id, entryURL: root.appendingPathComponent("index.html"),
                rootURL: root, propertiesJSON: "{}", source: .steamWorkshop, recordID: "B",
                language: "en", runtimeProfile: .standard, multiDisplayEnabled: false), runtimeState: a.state)
            if mode == "transfer" {
                let b = host.candidate!
                precondition(b.transport === empty.transport && host.recoveryWorkItem == nil)
                host.receive(.hello, from: b)
                trace.present(b)
                precondition(host.active === b && host.pendingRecovery == nil)
                continue
            }
            precondition(trace.failed == [ticket], "No exit callback follows a failed start")
        } else {
            trace.apply(trace.tx.withdraw(ticket))
        }
        let recovery = host.recoveryWorkItem!
        empty.transport.end()
        precondition(host.recoveryWorkItem === recovery && !host.hasPendingRequest)
        recovery.perform(); recovery.cancel()
        precondition(host.candidate?.ticket == a.ticket && host.candidate?.recoveryAttempt == 1)
    }

    // Process.isRunning can become false before the transport drains its last
    // error or dispatches onTermination. Do not retain B from the test itself.
    for mode in ["failure", "direct", "stop"] {
        let trace = WebExitRecoveryTrace(), host = trace.adapter
        let a = trace.start("A")
        trace.present(a)
        let transport = trace.start("B").transport
        transport.process.isRunning = false
        if mode == "failure" {
            a.transport.end()
            transport.onOutput?(Data("invalid-tail\n".utf8))
        } else {
            let c = trace.start("C")
            a.transport.end()
            c.transport.end()
        }
        if mode == "stop" {
            trace.apply(trace.tx.stop())
            host.handle(.stop)
        }
        precondition(host.candidate == nil && host.recoveryWorkItem == nil, mode)
        transport.end()
        let recovery = host.recoveryWorkItem
        transport.end()
        precondition(host.recoveryWorkItem === recovery)
        if mode == "stop" {
            precondition(recovery == nil && host.pendingRecovery == nil)
        } else {
            guard let recovery else { preconditionFailure("B's exit was lost") }
            recovery.perform(); recovery.cancel()
            precondition(host.candidate?.ticket == a.ticket && host.candidate?.recoveryAttempt == 1)
        }
    }
}
