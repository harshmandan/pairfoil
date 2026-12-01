//
//  MenuBarMessagesTests.swift
//  PairfoilTests
//
//  Unread conversations in the menu bar, their quick replies, and hiding
//  who texted and what they said.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct MenuBarMessagesTests {
    @Test func hidesWhoAndWhatWhenAsked() {
        let hidden = MenuBarMessages.preview(sender: "Alex Rivera", snippet: "Your code is 739104",
                                             unreadCount: 1, hidesPreviews: true)
        #expect(hidden == MenuBarMessages.Preview(title: "New Message", snippet: "1 unread message"))
        #expect(MenuBarMessages.preview(sender: "+1 555 234 5678", snippet: "Meet at 4?",
                                        unreadCount: 3, hidesPreviews: true).snippet == "3 unread messages")

        let shown = MenuBarMessages.preview(sender: " Alex Rivera ", snippet: "Are we still on for 4?",
                                            unreadCount: 1, hidesPreviews: false)
        #expect(shown == MenuBarMessages.Preview(title: "Alex Rivera", snippet: "Are we still on for 4?"))
        #expect(MenuBarMessages.preview(sender: "Sam", snippet: "", unreadCount: 1, hidesPreviews: false).snippet == "Attachment")
    }

    @Test func listsUnreadNewestFirstAndKeepsADraftPerConversation() {
        let now = Date()
        func thread(_ id: Int64, _ address: String, ago: TimeInterval, read: Bool) -> SMSConversation {
            SMSConversation(threadId: id, addresses: [address], messages: [
                SMSMessage(body: "Text \(id)", addresses: [address], date: now.addingTimeInterval(-ago),
                           type: 1, threadId: id, read: read)
            ])
        }
        // Newest first, as the app model keeps them.
        let phone = DeviceViewModel(id: "pixel", name: "Pixel", smsThreads: [
            thread(12, "+15550002222", ago: 10, read: true),
            thread(13, "+15550003333", ago: 60, read: false),
            thread(11, "+15550001111", ago: 300, read: false)
        ])
        var sent: [(addresses: [String], text: String, threadId: Int64?)] = []
        phone.onSendSMS = { addresses, text, threadId, _ in sent.append((addresses, text, threadId)) }

        #expect(phone.recentUnreadThreads(limit: 3).map(\.threadId) == [13, 11])
        #expect(phone.recentUnreadThreads(limit: 1).map(\.threadId) == [13])

        let model = PairfoilAppModel(isMock: true)
        model.connectedDevices = [phone]
        model.setQuickReplyDraft("On my way", deviceId: "pixel", threadId: 13)
        model.setQuickReplyDraft("Call later", deviceId: "pixel", threadId: 11)
        #expect(!model.sendQuickReply(deviceId: "pixel", threadId: 12), "no draft, nothing sent")

        #expect(model.sendQuickReply(deviceId: "pixel", threadId: 13))
        #expect(sent.count == 1)
        #expect(sent.first?.addresses == ["+15550003333"])
        #expect(sent.first?.text == "On my way")
        #expect(sent.first?.threadId == 13)
        #expect(model.quickReplyDraft(deviceId: "pixel", threadId: 13).isEmpty)
        #expect(model.quickReplyDraft(deviceId: "pixel", threadId: 11) == "Call later")
        // Answering it reads it.
        #expect(phone.recentUnreadThreads(limit: 3).map(\.threadId) == [11])
    }
}
