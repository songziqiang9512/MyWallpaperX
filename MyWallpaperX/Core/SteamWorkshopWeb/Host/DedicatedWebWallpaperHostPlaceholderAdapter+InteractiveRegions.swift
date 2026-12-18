//
//  DedicatedWebWallpaperHostPlaceholderAdapter+InteractiveRegions.swift
//  MyWallpaperX
//

import Foundation
import CoreGraphics

extension DedicatedWebWallpaperHostPlaceholderAdapter {
    func resetInteractiveRegions() {
        interactiveRegionsByScreen.removeAll()
    }

    func interactiveRegionHit(
        normalizedX: CGFloat,
        normalizedY: CGFloat,
        screenID: CGDirectDisplayID
    ) -> InteractiveRegion? {
        let point = CGPoint(x: normalizedX, y: normalizedY)
        return interactiveRegionsByScreen[screenID]?.first { $0.normalizedRect.contains(point) }
    }

    func interactiveRegionPreheatHit(
        normalizedX: CGFloat,
        normalizedY: CGFloat,
        screenID: CGDirectDisplayID
    ) -> InteractiveRegion? {
        let point = CGPoint(x: normalizedX, y: normalizedY)
        return interactiveRegionsByScreen[screenID]?.first { $0.preheatRect.contains(point) }
    }

    func parseInteractiveRegions(from body: Any) -> [InteractiveRegion]? {
        guard let payload = body as? [String: Any],
              let rawRegions = payload["regions"] as? [[String: Any]] else {
            return nil
        }

        let regions = rawRegions.compactMap { rawRegion -> InteractiveRegion? in
            guard let x = normalizedCGFloat(rawRegion["x"]),
                  let y = normalizedCGFloat(rawRegion["y"]),
                  let width = normalizedCGFloat(rawRegion["width"]),
                  let height = normalizedCGFloat(rawRegion["height"]) else {
                return nil
            }
            let rect = CGRect(x: x, y: y, width: width, height: height)
            guard rect.width > 0, rect.height > 0 else { return nil }
            let allowsClick = normalizedBool(rawRegion["allowsClick"], default: true)
            let allowsDrag = normalizedBool(rawRegion["allowsDrag"], default: false)
            return InteractiveRegion(
                normalizedRect: rect,
                preheatRect: rect.insetBy(dx: -Self.hoverPreheatInset, dy: -Self.hoverPreheatInset),
                allowsClick: allowsClick,
                allowsDrag: allowsDrag
            )
        }

        return regions
    }

    func normalizedCGFloat(_ rawValue: Any?) -> CGFloat? {
        if let number = rawValue as? NSNumber {
            return CGFloat(truncating: number)
        }
        if let string = rawValue as? String,
           let doubleValue = Double(string) {
            return CGFloat(doubleValue)
        }
        return nil
    }

    func normalizedBool(_ rawValue: Any?, default defaultValue: Bool) -> Bool {
        if let boolean = rawValue as? Bool {
            return boolean
        }
        if let number = rawValue as? NSNumber {
            return number.boolValue
        }
        if let string = rawValue as? String {
            switch string.lowercased() {
            case "true", "1", "yes":
                return true
            case "false", "0", "no":
                return false
            default:
                return defaultValue
            }
        }
        return defaultValue
    }
}
