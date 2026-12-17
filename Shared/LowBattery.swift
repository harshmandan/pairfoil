//
//  LowBattery.swift
//  Pairfoil and PairfoilWidgets
//
//  When a phone's battery is drawn as low, the same in the window, both
//  menus, the status ring and the widget: some began at 20 % and some just
//  under it. The banner goes by the phone's own warning instead.
//

import Foundation

nonisolated enum LowBattery {
    /// The last percentage that counts as low, as Android's own warning.
    static let threshold = 20

    /// Low and not charging: a charging phone needs nothing done.
    static func isLow(_ percent: Int, charging: Bool) -> Bool {
        percent <= threshold && !charging
    }
}
