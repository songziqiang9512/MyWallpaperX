import Foundation

@MainActor extension SceneDaemonClient {
    struct ScriptStorageReset {
        let operationID = UUID()
        var transportGeneration: UInt64?
        var activeRequestID: UUID?
        var completion: (Result<Bool, Error>) -> Void
    }

    func resetScriptStorage(for recordID: String, completion: @escaping (Result<Bool, Error>) -> Void) {
        if var reset = scriptStorageResets[recordID] {
            let previous = reset.completion
            reset.completion = completion
            scriptStorageResets[recordID] = reset
            previous(.failure(CancellationError()))
        } else {
            scriptStorageResets[recordID] = .init(completion: completion)
        }
        advanceScriptStorageResets()
    }

    func advanceScriptStorageResets() {
        guard !scriptStorageResets.isEmpty, retiringTransports.isEmpty else { return }
        for recordID in Array(scriptStorageResets.keys) {
            guard var reset = scriptStorageResets[recordID], reset.transportGeneration == nil else { continue }
            if transport == nil {
                scriptStorageResets.removeValue(forKey: recordID)
                reset.completion(Result { _ = try SceneScriptLocalStorageSession.reset(recordID: recordID, owner: nil); return false })
            } else if endpointReady {
                // A wire candidate can already have read storage in init.
                // Clear after its terminal transition or before sending load.
                if pendingRequestID != nil, pendingIntent?.recordID == recordID || activeIntent?.recordID == recordID { continue }
                reset.transportGeneration = sessionGeneration
                reset.activeRequestID = activeIntent?.recordID == recordID ? activeRequestID : nil
                scriptStorageResets[recordID] = reset
                send(["v": SceneDaemonProtocol.version, "cmd": "resetScriptStorage",
                    "recordID": recordID, "operationID": reset.operationID.uuidString])
            }
        }
    }

    func handleScriptStorageResetResult(_ payload: [String: Any], generation: UInt64) {
        guard let operation = payload["operationID"] as? String, let operationID = UUID(uuidString: operation),
              let entry = scriptStorageResets.first(where: {
                  $0.value.operationID == operationID && $0.value.transportGeneration == generation
              }),
              let reset = scriptStorageResets.removeValue(forKey: entry.key) else { return }
        if let changed = SceneDaemonProtocol.boolean(payload["changed"]) {
            let shouldReload = changed && reset.activeRequestID != nil
                && reset.activeRequestID == activeRequestID && pendingIntent == nil
            reset.completion(.success(shouldReload))
        } else {
            reset.completion(.failure(scriptStorageResetError(payload["message"] as? String)))
        }
    }

    func resumeScriptStorageResets(afterDisconnect generation: UInt64) {
        for (recordID, reset) in scriptStorageResets where reset.transportGeneration == generation {
            // No reply establishes whether this idempotent unlink ran. Keep
            // the accepted reset ahead of reads in the next child.
            scriptStorageResets[recordID] = .init(completion: reset.completion)
        }
        advanceScriptStorageResets()
    }

    private func scriptStorageResetError(_ message: String?) -> Error {
        NSError(domain: "SceneScriptStorageReset", code: 1,
            userInfo: message.map { [NSLocalizedDescriptionKey: $0] } ?? [:])
    }
}
