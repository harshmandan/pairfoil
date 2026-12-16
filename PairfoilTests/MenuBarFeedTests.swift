//
//  MenuBarFeedTests.swift
//  PairfoilTests
//
//  What the menu bar's sections list: texts only under Messages, the rest
//  under Notifications, each phone in its own colour, and short times.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct MenuBarFeedTests {
    private static let now = Date()

    private static func text(_ id: String, from title: String, _ body: String, ago: TimeInterval,
                             code: String? = nil) -> PhoneNotification {
        PhoneNotification(id: "0|com.google.android.apps.messaging|\(id)|tag|10", deviceId: "pixel",
                          appName: "Messages", title: title, text: body, date: now.addingTimeInterval(-ago),
                          replyId: nil, isDismissable: true, code: code)
    }

    private static func chat(_ id: String, ago: TimeInterval) -> PhoneNotification {
        PhoneNotification(id: "0|com.whatsapp|\(id)|tag|10", deviceId: "pixel", appName: "WhatsApp",
                          title: "Alex Smith", text: "Are we meeting at 4?", date: now.addingTimeInterval(-ago),
                          replyId: nil, isDismissable: true)
    }

    private static func thread(_ id: Int64, _ address: String, ago: TimeInterval, read: Bool) -> SMSConversation {
        SMSConversation(threadId: id, addresses: [address], messages: [
            SMSMessage(body: "Text \(id)", addresses: [address], date: now.addingTimeInterval(-ago),
                       type: 1, threadId: id, read: read)
        ])
    }

    @Test func aTextShowsOnlyUnderMessagesAndOnlyOnce() {
        let phone = DeviceViewModel(id: "pixel", name: "Pixel 9 Pro", smsThreads: [
            Self.thread(1, "Alex Rivera", ago: 60, read: false),
            Self.thread(2, "Mom", ago: 7200, read: true),
        ])
        phone.notifications = [
            // A code from a sender with no conversation here yet.
            Self.text("a", from: "Northwind", "739104 is your Northwind sign-in code", ago: 10, code: "739104"),
            // A text from Alex, whose conversation is already listed.
            Self.text("b", from: "Alex Rivera", "Text 1", ago: 60, code: "4455"),
            Self.chat("c", ago: 120),
        ]

        let messages = MenuBarFeed.messages(on: [phone])
        #expect(messages.map(\.title) == ["Northwind", "Alex Rivera", "Mom"])
        #expect(messages.map(\.isUnread) == [true, true, false])
        #expect(messages[0].code == "739104")
        // The notification's code goes on the conversation's row.
        #expect(messages[1].code == "4455")
        #expect(messages[1].threadId == 1)
        // One unread text, and the code that no conversation holds.
        #expect(MenuBarFeed.unreadMessages(on: [phone]) == 2)

        let notifications = MenuBarFeed.notifications(on: [phone]).map(\.item.appName)
        #expect(notifications == ["WhatsApp"])
    }

    @Test func hiddenPreviewsListOnlyUnreadAndNoCodes() {
        let phone = DeviceViewModel(id: "pixel", name: "Pixel", smsThreads: [
            Self.thread(1, "Alex Rivera", ago: 60, read: false),
            Self.thread(2, "Mom", ago: 7200, read: true),
        ])
        phone.notifications = [Self.text("a", from: "Northwind", "Your code is 739104", ago: 10, code: "739104")]
        let messages = MenuBarFeed.messages(on: [phone], hidesPreviews: true)
        #expect(messages.count == 2)
        #expect(messages.allSatisfy { $0.title == "New Message" && $0.code == nil })
    }

    @Test func severalPhonesMergeNewestFirst() {
        let pixel = DeviceViewModel(id: "pixel", name: "Pixel", smsThreads: [Self.thread(1, "Alex", ago: 300, read: true)])
        let galaxy = DeviceViewModel(id: "galaxy", name: "Galaxy Tab", smsThreads: [Self.thread(9, "Priya", ago: 30, read: false)])
        let messages = MenuBarFeed.messages(on: [pixel, galaxy])
        #expect(messages.map(\.deviceId) == ["galaxy", "pixel"])
        // Same thread number on two phones stays two rows.
        #expect(Set(messages.map(\.id)).count == 2)
    }

    @Test func eachPhoneKeepsItsColourByWhenItWasPaired() {
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 2_000)
        let colours = MenuBarFeed.colorIndices(for: [(id: "b", pairedDate: late), (id: "a", pairedDate: early),
                                                     (id: "demo", pairedDate: nil)])
        #expect(colours == ["a": 0, "b": 1, "demo": 2])
        // A phone leaving doesn't move the first one's colour.
        #expect(MenuBarFeed.colorIndices(for: [(id: "a", pairedDate: early)]) == ["a": 0])
    }

    @Test func chipsUseTheFirstWord() {
        #expect(MenuBarFeed.shortName("Pixel 9 Pro") == "Pixel")
        #expect(MenuBarFeed.shortName("Galaxy Tab S9") == "Galaxy")
        #expect(MenuBarFeed.shortName("OnePlus") == "OnePlus")
    }

    @Test func timesAreShort() {
        let now = Self.now
        #expect(MenuBarFeed.shortTime(now.addingTimeInterval(-20), now: now) == "now")
        #expect(MenuBarFeed.shortTime(now.addingTimeInterval(-150), now: now) == "2m")
        #expect(MenuBarFeed.shortTime(now.addingTimeInterval(-30 * 60), now: now) == "30m")
        let earlier = now.addingTimeInterval(-3 * 3600)
        #expect(MenuBarFeed.shortTime(earlier, now: now) == MessageDate.short(earlier, now: now))
    }

    @Test func pauseBannerSaysUntilWhenAndHowLongIsLeft() {
        let now = Self.now
        let end = now.addingTimeInterval(48 * 60)
        let detail = MenuBarFeed.pauseDetail(until: end, now: now)
        #expect(detail.contains("48"))
        #expect(detail.hasPrefix("Until "))
        #expect(MenuBarFeed.pauseDetail(until: PauseState.indefinitely, now: now) == "Until you resume")
    }
}
