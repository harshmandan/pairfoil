//
//  DoNotDisturbControls.swift
//  Pairfoil
//
//  Switching the phone's Do Not Disturb from the overview and the popover.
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

/// The overview's switch, beside Find Phone and the others.
struct DoNotDisturbButton: View {
    let device: DeviceViewModel

    var body: some View {
        if let state = device.shownDoNotDisturb {
            // No local "pending" state: the phone reports the change once
            // it has made it, and that's what the button shows.
            Button(String(localized: "Do Not Disturb"), systemImage: state.isEnabled ? "moon.fill" : "moon") {
                device.setPhoneDoNotDisturb(!state.isEnabled)
            }
            .foregroundStyle(state.isEnabled ? AnyShapeStyle(.indigo) : AnyShapeStyle(.primary))
            .disabled(!state.canControl)
            .help(device.doNotDisturbHelp(state))
            .accessibilityValue(state.isEnabled ? Text("On") : Text("Off"))
        }
    }
}

/// The popover's tile.
struct DoNotDisturbTile: View {
    let device: DeviceViewModel

    var body: some View {
        if let state = device.shownDoNotDisturb {
            ActionTile(title: String(localized: "Do Not Disturb"), systemImage: state.isEnabled ? "moon.fill" : "moon") {
                device.setPhoneDoNotDisturb(!state.isEnabled)
            }
            .disabled(!state.canControl)
            .help(device.doNotDisturbHelp(state))
            .accessibilityValue(state.isEnabled ? Text("On") : Text("Off"))
        }
    }
}
