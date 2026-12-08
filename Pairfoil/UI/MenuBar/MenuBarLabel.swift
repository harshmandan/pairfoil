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
    @AppStorage(MenuBarIcon.batterySettingKey) private var showsBattery = false

    var body: some View {
        Image(nsImage: MenuBarIcon.cachedImage(count: appModel.waitingCount,
                                               isConnected: !appModel.connectedDevices.isEmpty,
                                               battery: battery))
    }

    /// The charge of the phone the menu bar acts on, when the user wants it
    /// shown. Read only when it's on, so the label doesn't redraw for every
    /// battery report nobody sees.
    private var battery: Int? {
        guard showsBattery else { return nil }
        return appModel.primaryDevice?.batteryPercent
    }
}

extension MenuBarIcon {
    /// Each look has its own image, drawn once rather than replaced on every
    /// redraw. There are few: counts to 9, charges to 100.
    private static var cache: [Key: NSImage] = [:]

    private struct Key: Hashable {
        let count: Int
        let isConnected: Bool
        let battery: Int?
    }

    static func cachedImage(count: Int, isConnected: Bool, battery: Int? = nil) -> NSImage {
        // Past 9 the image is the same "*", but its spoken description
        // gives the real count, so it isn't shared.
        guard (0...9).contains(count) else { return image(count: count, isConnected: isConnected, battery: battery) }
        let key = Key(count: count, isConnected: isConnected, battery: battery)
        if let image = cache[key] { return image }
        let image = image(count: count, isConnected: isConnected, battery: battery)
        cache[key] = image
        return image
    }
}
