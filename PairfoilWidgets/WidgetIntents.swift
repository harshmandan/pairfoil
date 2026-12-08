//
//  WidgetIntents.swift
//  PairfoilWidgets
//
//  The widget and control buttons. They run in this sandboxed extension,
//  which has no connection to the phone, so each only asks a running
//  Pairfoil to act, with a distributed notification (Shared/WidgetSnapshot.swift).
//  Pairfoil's own Shortcuts actions can't be used here: they need the
//  connection that lives in the app.
//

import AppIntents
import Foundation

private func send(_ command: WidgetShared.Command, deviceId: String?) {
    // A sandboxed sender may not attach userInfo; the device ID is the object.
    DistributedNotificationCenter.default().postNotificationName(
        command.notificationName, object: deviceId, userInfo: nil, deliverImmediately: true
    )
}

struct PlayPausePhoneMediaIntent: AppIntent {
    static var title: LocalizedStringResource { "Play or Pause Phone Media" }
    // Shortcuts has Pairfoil's own "Control Phone Media"; this is for the widget.
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Phone ID") var deviceId: String?

    init() {}
    init(deviceId: String?) { self.deviceId = deviceId }

    func perform() async throws -> some IntentResult {
        send(.playPause, deviceId: deviceId)
        return .result()
    }
}

struct NextPhoneTrackIntent: AppIntent {
    static var title: LocalizedStringResource { "Next Track on Phone" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Phone ID") var deviceId: String?

    init() {}
    init(deviceId: String?) { self.deviceId = deviceId }

    func perform() async throws -> some IntentResult {
        send(.next, deviceId: deviceId)
        return .result()
    }
}

struct RingPhoneFromControlIntent: AppIntent {
    static var title: LocalizedStringResource { "Ring Phone" }
    static var isDiscoverable: Bool { false }

    func perform() async throws -> some IntentResult {
        send(.ring, deviceId: nil)
        return .result()
    }
}
