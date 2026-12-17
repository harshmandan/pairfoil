//
//  MenuBarLabel.swift
//  Pairfoil
//
//  The menu bar icon's images, each drawn once and kept.
//

import AppKit

extension MenuBarIcon {
    /// Each look has its own image, drawn once rather than replaced on every
    /// redraw. There are few: counts to 9, charges to 100.
    private static var cache: [Key: NSImage] = [:]

    private struct Key: Hashable {
        let count: Int
        let isConnected: Bool
        let battery: Int?
        let isPaused: Bool
    }

    static func cachedImage(count: Int, isConnected: Bool, battery: Int? = nil, isPaused: Bool = false) -> NSImage {
        // Past 9 the image is the same "*", but its spoken description
        // gives the real count, so it isn't shared.
        guard (0...9).contains(count) else {
            return image(count: count, isConnected: isConnected, battery: battery, isPaused: isPaused)
        }
        let key = Key(count: count, isConnected: isConnected, battery: battery, isPaused: isPaused)
        if let image = cache[key] { return image }
        let image = image(count: count, isConnected: isConnected, battery: battery, isPaused: isPaused)
        // Charges make it thousands over weeks: only the recent few matter.
        if cache.count > 64 { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
        return image
    }
}
