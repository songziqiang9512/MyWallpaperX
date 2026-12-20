#if DEBUG
//
//  DebugVideoFixture.swift
//  MyWallpaperX
//

import Foundation

/// Debug runners use caller-supplied media instead of a bundled sample.
/// Set MWX_DEBUG_VIDEO_A / MWX_DEBUG_VIDEO_B before launching the debug run.
enum DebugVideoFixture {
    static func videoURL(named slot: String) -> URL? {
        let key = switch slot {
        case "A": "MWX_DEBUG_VIDEO_A"
        case "B": "MWX_DEBUG_VIDEO_B"
        default: "MWX_DEBUG_VIDEO_\(slot.uppercased())"
        }
        guard let path = ProcessInfo.processInfo.environment[key], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }
}
#endif
