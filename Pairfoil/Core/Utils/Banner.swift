//
//  Banner.swift
//  Pairfoil
//
//  A plain notification from Pairfoil itself.
//

import UserNotifications

nonisolated enum Banner {
    /// `deviceId` names the phone it's about, so unpairing that phone can
    /// take it down; leave it out only when there's none. A banner with the
    /// same `identifier` replaces the last.
    static func post(title: String, body: String, deviceId: String?, identifier: String = UUID().uuidString, sounds: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sounds { content.sound = .default }
        if let deviceId { content.userInfo = ["deviceId": deviceId] }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        // @Sendable: UserNotifications calls this on its own queue.
        UNUserNotificationCenter.current().add(request) { @Sendable error in
            if let error { PairfoilLog("[Banner] Couldn't show a notification: \(error)") }
        }
    }
}
