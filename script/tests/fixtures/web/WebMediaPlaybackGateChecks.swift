import Foundation

@MainActor private final class Native {
    var writes: [Bool] = []
    private(set) var pending: (@MainActor @Sendable () -> Void)?

    func apply(_ suspended: Bool, then done: @escaping @MainActor @Sendable () -> Void) {
        precondition(pending == nil, "never overlap native calls")
        writes.append(suspended)
        pending = done
    }

    func finish() {
        let current = pending
        pending = nil
        current?()
    }
}

@main struct WebMediaPlaybackGateChecks {
    @MainActor static func main() {
        let native = Native()
        let gate = WebMediaPlaybackGate(apply: native.apply)
        var receipts: [String] = []
        gate.setSuspended(false) { value in
            receipts.append("old:\(value)")
            gate.setSuspended(false) { receipts.append("nested:\($0)") }
        }
        gate.setSuspended(true) { receipts.append("outer:\($0)") }
        gate.setSuspended(false) { receipts.append("same:\($0)") }
        native.finish()
        precondition(receipts == ["old:false", "outer:false", "nested:true", "same:true"]
                     && native.writes == [false], "a nested resume must not acknowledge an unexecuted pause")

        let retiredNative = Native()
        let retired = WebMediaPlaybackGate(apply: retiredNative.apply)
        var cancelled: [String] = []
        retired.setSuspended(false) { value in
            cancelled.append("old:\(value)")
            retired.invalidate()
        }
        retired.setSuspended(true) { cancelled.append("outer:\($0)") }
        retiredNative.finish()
        retired.setSuspended(true) { cancelled.append("late:\($0)") }
        precondition(cancelled == ["old:false", "outer:false", "late:false"]
                     && retiredNative.writes == [false], "invalidating the surface must settle the current request")

        let replacedNative = Native()
        let replaced = WebMediaPlaybackGate(apply: replacedNative.apply)
        var document: [String] = []
        replaced.setSuspended(true) { value in
            document.append("old:\(value)")
            replaced.setSuspended(true) { document.append("new:\($0)") }
        }
        let stale = replacedNative.pending
        replaced.resetForNavigation()
        replacedNative.finish()
        stale?()
        precondition(document == ["old:false"] && replacedNative.writes == [true, true])
        replacedNative.finish()
        replaced.setSuspended(true) { document.append("applied:\($0)") }
        precondition(document == ["old:false", "new:true", "applied:true"]
                     && replacedNative.writes == [true, true], "only the current document can reuse its native result")
        print("web-native-media-policy-pass")
    }
}
