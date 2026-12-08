//
//  PairfoilWidgetsBundle.swift
//  PairfoilWidgets
//
//  Desktop and Notification Center widgets on macOS 15 and later, and, on
//  macOS 26 and later, Control Center and menu bar controls.
//

import AppIntents
import SwiftUI
import WidgetKit

@main
struct PairfoilWidgetsBundle: WidgetBundle {
    var body: some Widget {
        PhoneBatteryWidget()
        UnreadTextsWidget()
        PhoneNowPlayingWidget()
        if #available(macOS 26.0, *) {
            RingPhoneControl()
        }
        if #available(macOS 26.0, *) {
            PlayPausePhoneControl()
        }
    }
}

// Third-party controls arrived in macOS 26; on 15 the bundle has widgets only.

@available(macOS 26.0, *)
struct RingPhoneControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WidgetShared.Kind.ringControl) {
            ControlWidgetButton(action: RingPhoneFromControlIntent()) {
                Label("Ring Phone", systemImage: "iphone.radiowaves.left.and.right")
            }
        }
        .displayName("Ring Phone")
        .description("Rings your phone so you can find it.")
    }
}

@available(macOS 26.0, *)
struct PlayPausePhoneControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WidgetShared.Kind.playPauseControl) {
            ControlWidgetButton(action: PlayPausePhoneMediaIntent(deviceId: nil)) {
                Label("Play/Pause Phone", systemImage: "playpause.fill")
            }
        }
        .displayName("Play/Pause Phone")
        .description("Plays or pauses what's playing on your phone.")
    }
}
