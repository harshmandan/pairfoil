//
//  MenuBarLabel.swift
//  Pairfoil
//
//  What the menu bar icon shows, and its images, each drawn once and kept.
//

import AppKit
import Observation

/// What the icon shows. Everything it reads is observed, the battery setting
/// too: with the setting read from UserDefaults alone, turning it on after
/// launch drew the battery once and then never followed it.
@MainActor @Observable
final class MenuBarIconState {
    struct Look: Equatable {
        let count: Int
        let isConnected: Bool
        let battery: Int?
        let isPaused: Bool
        /// Says where a drop on the icon will go.
        let title: String
    }

    @ObservationIgnored private let appModel: PairfoilAppModel
    @ObservationIgnored private let defaults: UserDefaults
    private var showsBattery: Bool

    init(appModel: PairfoilAppModel, defaults: UserDefaults = .standard) {
        self.appModel = appModel
        self.defaults = defaults
        showsBattery = defaults.bool(forKey: MenuBarIcon.batterySettingKey)
    }

    /// The battery setting changed: Observation doesn't see UserDefaults.
    func readSetting() {
        let isOn = defaults.bool(forKey: MenuBarIcon.batterySettingKey)
        if showsBattery != isOn { showsBattery = isOn }
    }

    /// The charge is read only when it's shown, so the icon isn't drawn
    /// again for battery reports nobody sees.
    var look: Look {
        Look(count: appModel.waitingCount,
             isConnected: !appModel.connectedDevices.isEmpty,
             battery: showsBattery ? appModel.primaryDevice?.batteryPercent : nil,
             isPaused: PairfoilPause.shared.isPaused,
             title: MenuBarDropState.shared.targetName.map { String(localized: "Send to \($0)") } ?? "")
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
