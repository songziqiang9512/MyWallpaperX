import Foundation

private final class DeadlineTransport: SteamServiceTransporting {
    var isRunning = false
    var onOutput: ((Data) -> Void)?
    var onError: ((String) -> Void)?
    var onTermination: ((Int32) -> Void)?
    var commands: [String] = []
    var forcedDelay: TimeInterval?
    func start() throws {
        isRunning = true
        emit(["v": 1, "type": "ready", "protocol": 1, "helperVersion": "fixture", "capabilities": [] as [String]])
    }
    func send(_ data: Data) -> Bool {
        let request = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        commands.append(request["command"] as! String)
        emit(["v": 1, "type": "result", "requestId": request["requestId"]!, "ok": true])
        return true
    }
    func closeInput() {}
    func terminate() {} // A stop signal is not proof of process exit.
    func scheduleForcedTermination(after delay: TimeInterval) { forcedDelay = delay }
    func exit() { isRunning = false; onTermination?(0) }
    private func emit(_ frame: [String: Any]) {
        var bytes = try! JSONSerialization.data(withJSONObject: frame)
        bytes.append(10)
        onOutput?(bytes)
    }
}

@main private enum SteamIdleRetirementDeadlineChecks {
    @MainActor static func main() async throws {
        // Leave the physical process observation separate from its scheduled
        // signal, especially at the deadline. The normal case still recovers.
        for exitsBeforeDeadline in [true, false] {
            let timeout: TimeInterval = exitsBeforeDeadline ? 2 : 0.20
            let old = DeadlineTransport(), next = DeadlineTransport()
            var starts = 0
            let client = SteamServiceClient(executablePath: "/fake", transportFactory: { _ in
                starts += 1
                return starts == 1 ? old : next
            })
            let original = try await client.start()
            let retired = Task { await client.reapIdleHelper(shutdownTimeout: timeout) }
            while old.commands.isEmpty { await Task.yield() }
            precondition(old.commands == ["shutdown"] && old.forcedDelay == timeout && old.isRunning)
            var waiting = false
            let query = Task { waiting = true; return try await client.request(command: "queryBrowse", timeout: 1) }
            while !waiting { await Task.yield() }
            // Let the owner's request suspend inside the original waiter before
            // independently delivering the physical-exit observation.
            precondition(starts == 1 && old.isRunning)
            if exitsBeforeDeadline { old.exit() }
            await retired.value
            let result = await query.result
            if exitsBeforeDeadline {
                let frame = try result.get()
                precondition(frame.ok == true && starts == 2 && !old.isRunning
                    && client.currentIdentity?.sessionGeneration == original.sessionGeneration + 1
                    && next.commands == ["queryBrowse"])
            } else {
                guard case .failure(let error) = result else { preconditionFailure("A live predecessor was bypassed") }
                precondition(error as? SteamServiceClient.RequestError == .notReady && old.isRunning
                    && starts == 1 && next.commands.isEmpty && client.state == .terminated)
                old.exit()
            }
            await client.stop(shutdownTimeout: 0)
            print("STEAM EXIT DEADLINE \(exitsBeforeDeadline ? "physical exit" : "live predecessor")")
        }
    }
}
