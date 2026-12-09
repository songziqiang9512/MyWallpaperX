import Foundation

/// Seeded checks for command routing: registration binds one handler per engine
/// kind, targeted dispatch reaches only its target, broadcast reaches every
/// registered engine, and the pause snapshot is the OR of independent intents.
final class MultiplexerMockEngine: PlaybackEngineControlling {
    let engineKind: PlaybackEngineKind
    var isPlaying = false
    var handled: [WallpaperEngineCommand] = []

    init(_ kind: PlaybackEngineKind) { engineKind = kind }

    func handle(_ command: WallpaperEngineCommand) -> Bool {
        handled.append(command)
        return true
    }
}

@main struct PlaybackCommandMultiplexerProperties {
    static func main() {
        var random = MultiplexerSeededRandom(seed: 0x5EED_2033)
        var registerBreaks = 0
        var targetedBreaks = 0
        var broadcastBreaks = 0
        var pauseBreaks = 0
        var revisionBreaks = 0
        for _ in 0..<200 {
            let multiplexer = PlaybackCommandMultiplexer()
            var engines: [PlaybackEngineKind: MultiplexerMockEngine] = [:]
            for kind in PlaybackEngineKind.allCases {
                let engine = MultiplexerMockEngine(kind)
                engines[kind] = engine
                multiplexer.register(engine)
                if multiplexer.handler(for: kind) !== engine { registerBreaks += 1 }
            }
            for engine in engines.values { engine.handled.removeAll() }

            let target = PlaybackEngineKind.allCases[random.int(3)]
            // Pause/resume is a global intent; targeted routing uses a per-engine command.
            _ = multiplexer.dispatch(.setVolume(0.5), to: target)
            for (kind, engine) in engines {
                let expected = kind == target ? 1 : 0
                if engine.handled.count != expected { targetedBreaks += 1 }
            }
            for engine in engines.values { engine.handled.removeAll() }

            let results = multiplexer.dispatch(.pause)
            for engine in engines.values where engine.handled.count != 1 { broadcastBreaks += 1 }
            if results.count != engines.count { broadcastBreaks += 1 }

            let before = multiplexer.pauseSnapshot.revision
            let systemPaused = random.int(2) == 0
            multiplexer.setSystemPaused(systemPaused)
            if multiplexer.isSystemPaused != systemPaused { pauseBreaks += 1 }
            if multiplexer.isPlaybackPaused != (multiplexer.isUserPaused || systemPaused) { pauseBreaks += 1 }
            let after = multiplexer.pauseSnapshot.revision
            if after < before || after > before + 1 { revisionBreaks += 1 }
        }
        let checks = [
            "multiplexerRegisterBindsHandler": registerBreaks == 0,
            "multiplexerTargetedDispatchReachesOnlyTarget": targetedBreaks == 0,
            "multiplexerBroadcastReachesEveryHandler": broadcastBreaks == 0,
            "multiplexerPauseSnapshotIsOrOfIntents": pauseBreaks == 0,
            "multiplexerPauseRevisionIsMonotonic": revisionBreaks == 0,
        ]
        print(String(data: try! JSONSerialization.data(withJSONObject: checks, options: [.sortedKeys]), encoding: .utf8)!)
        if checks.values.contains(false) { exit(1) }
    }
}

private struct MultiplexerSeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func int(_ bound: Int) -> Int {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        value ^= value >> 31
        return Int(value % UInt64(bound))
    }
}
