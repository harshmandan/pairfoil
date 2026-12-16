//
//  DoNotDisturbControls.swift
//  Pairfoil
//
//  Switching the phone's Do Not Disturb from the window, under the
//  overview's More menu. The popover's row is in PopoverDevice.
//  Shown only once the phone has reported it, which needs KDE Connect's
//  proposed Do Not Disturb plugin on the phone (see DoNotDisturbPlugin).
//

import SwiftUI

extension DeviceViewModel {
    /// The phone's Do Not Disturb when there's something to show for it:
    /// connected, the plugin on, and the phone has reported.
    var shownDoNotDisturb: PhoneDoNotDisturb? {
        guard isConnected, isPluginEnabled(.dnd) else { return nil }
        return phoneDoNotDisturb
    }

    /// What the switch's help tag says.
    func doNotDisturbHelp(_ state: PhoneDoNotDisturb) -> String {
        guard state.canControl else {
            return String(localized: "To switch it from this Mac, allow KDE Connect access to Do Not Disturb on \(name).")
        }
        return state.isEnabled
            ? String(localized: "Turn off Do Not Disturb on \(name) (\(state.filterDescription))")
            : String(localized: "Turn on Do Not Disturb on \(name)")
    }
}
