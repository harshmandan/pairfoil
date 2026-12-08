//
//  MenuBarLabel.swift
//  Pairfoil
//
//  The menu bar icon as a view of its own, so only it redraws when the count
//  changes: drawn in the app's scene body, every change rebuilt the scenes.
//

import SwiftUI
import AppKit

struct MenuBarLabel: View {
    let appModel: PairfoilAppModel

    var body: some View {
        Image(nsImage: MenuBarIcon.cachedImage(count: appModel.waitingCount,
                                               isConnected: !appModel.connectedDevices.isEmpty))
    }
}

extension MenuBarIcon {
    /// Counts up to 9 each have their own image, drawn once rather than
    /// replaced on every redraw.
    private static var cache: [Key: NSImage] = [:]

    private struct Key: Hashable {
        let count: Int
        let isConnected: Bool
    }

    static func cachedImage(count: Int, isConnected: Bool) -> NSImage {
        // Past 9 the image is the same "*", but its spoken description
        // gives the real count, so it isn't shared.
        guard (0...9).contains(count) else { return image(count: count, isConnected: isConnected) }
        let key = Key(count: count, isConnected: isConnected)
        if let image = cache[key] { return image }
        let image = image(count: count, isConnected: isConnected)
        cache[key] = image
        return image
    }
}
