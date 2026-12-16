//
//  WindowNotificationsTests.swift
//  PairfoilTests
//
//  Texts listed under Messages and not again under Notifications, the
//  Notifications page's groups, and the overview's status line.
//

import Foundation
import SwiftUI
import Testing
@testable import Pairfoil

@MainActor
struct WindowNotificationsTests {
    private let now = Date()

    private func notification(_ id: String, app: String, ago: TimeInterval) -> PhoneNotification {
        PhoneNotification(id: id, deviceId: "pixel", appName: app, title: "Title", text: "Text",
                          date: now.addingTimeInterval(-ago), replyId: nil, isDismissable: true)
    }

    @Test func leavesTextsToMessagesOnlyWhileThatPageIsThere() {
        let text = notification("0|com.google.android.apps.messaging|1|tag|10123", app: "Messages", ago: 10)
        // A chat app called Messages, but not a texting app by its package.
        let chat = notification("0|com.example.chat|2|tag|10124", app: "Messages", ago: 20)
        let mail = notification("0|com.google.android.gm|3|tag|10125", app: "Gmail", ago: 30)
        let all = [text, chat, mail]

        #expect(WindowNotifications.listed(all, textsHaveOwnPage: true).map(\.id) == [chat.id, mail.id])
        #expect(WindowNotifications.listed(all, textsHaveOwnPage: false).map(\.id) == all.map(\.id))
    }

    @Test func countsTextsOnceInTheSidebar() {
        let phone = DeviceViewModel(id: "pixel", name: "Pixel")
        phone.notifications = [
            notification("0|com.google.android.apps.messaging|1|tag|10123", app: "Messages", ago: 10),
            notification("0|com.whatsapp|2|tag|10124", app: "WhatsApp", ago: 20),
        ]
        #expect(phone.windowNotifications.map(\.appName) == ["WhatsApp"])
        phone.disabledPlugins = [.sms]
        #expect(phone.windowNotifications.count == 2)
    }

    @Test func groupsByAppWithTheNewestFirst() {
        let groups = WindowNotifications.groups([
            notification("a", app: "Calendar", ago: 3600),
            notification("b", app: "WhatsApp", ago: 120),
            notification("c", app: "Calendar", ago: 360),
            notification("d", app: "Gmail", ago: 1800),
        ])
        #expect(groups.map(\.app) == ["WhatsApp", "Calendar", "Gmail"])
        #expect(groups[1].items.map(\.id) == ["c", "a"])
    }

    @Test func keepsAppsThatCameAtOnceInOneOrder() {
        let groups = WindowNotifications.groups([
            notification("a", app: "Zoom", ago: 60),
            notification("b", app: "Asana", ago: 60),
        ])
        #expect(groups.map(\.app) == ["Asana", "Zoom"])
    }

    @Test func saysTheBatteryIsCharging() {
        let charging = DeviceStatusItem.battery(percent: 82, charging: true)
        #expect(ToolbarStatusLine.words(for: charging) == "82%, charging")
        #expect(ToolbarStatusLine.words(for: .battery(percent: 40, charging: false)) == "40%")
        #expect(ToolbarStatusLine.words(for: .network("5G")) == "5G")
        #expect(ToolbarStatusLine.tint(for: .connection(viaTailscale: false)) == .secondary)
        #expect(ToolbarStatusLine.tint(for: charging) == .green)
    }
}
