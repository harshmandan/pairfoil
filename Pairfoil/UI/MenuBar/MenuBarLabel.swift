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
    var pause = PairfoilPause.shared

    var drop = MenuBarDropState.shared

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: MenuBarIcon.cachedImage(count: appModel.waitingCount,
                                                   isConnected: !appModel.connectedDevices.isEmpty,
                                                   battery: battery,
                                                   isPaused: pause.isPaused))
            // Says where a drop on the icon will go, as the popover does.
            if let name = drop.targetName {
                Text("Send to \(name)")
            }
        }
        .task { await installDropTarget() }
    }

    /// The status item's button appears a moment after launch, so look for
    /// it a few times before giving up.
    private func installDropTarget() async {
        for _ in 0..<20 {
            if MenuBarDropView.install(appModel: appModel) { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
        PairfoilLog("[MenuBar] No status item button found for drops")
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
