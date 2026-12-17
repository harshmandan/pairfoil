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

    /// A bank's text breaks its lines; the preview runs them together so it
    /// doesn't stop at the first break.
    @Test func runsATextsLinesTogether() {
        let preview = MenuBarMessages.preview(sender: "AD-HDFCBK-T", snippet: "Sent Rs.2150.00\nFrom HDFC Bank A/C *5093\n\n To NEOMACRO",
                                              unreadCount: 1, hidesPreviews: false)
        #expect(preview.snippet == "Sent Rs.2150.00 From HDFC Bank A/C *5093 To NEOMACRO")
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
        let actions = SentTexts()
        phone.actions = actions

        #expect(phone.recentUnreadThreads(limit: 3).map(\.threadId) == [13, 11])
        #expect(phone.recentUnreadThreads(limit: 1).map(\.threadId) == [13])

        let model = PairfoilAppModel(isMock: true)
        model.connectedDevices = [phone]
        model.setQuickReplyDraft("On my way", deviceId: "pixel", threadId: 13)
        model.setQuickReplyDraft("Call later", deviceId: "pixel", threadId: 11)
        #expect(!model.sendQuickReply(deviceId: "pixel", threadId: 12), "no draft, nothing sent")

        #expect(model.sendQuickReply(deviceId: "pixel", threadId: 13))
        #expect(actions.sent.count == 1)
        #expect(actions.sent.first?.addresses == ["+15550003333"])
        #expect(actions.sent.first?.text == "On my way")
        #expect(actions.sent.first?.threadId == 13)
        #expect(model.quickReplyDraft(deviceId: "pixel", threadId: 13).isEmpty)
        #expect(model.quickReplyDraft(deviceId: "pixel", threadId: 11) == "Call later")
        // Not sent: said so, and the words are kept.
        actions.refusal = .pluginOff(plugin: "Messages", name: "Pixel")
        model.setQuickReplyDraft("Still here", deviceId: "pixel", threadId: 13)
        #expect(!model.sendQuickReply(deviceId: "pixel", threadId: 13))
        #expect(actions.sent.count == 1)
        #expect(model.quickReplyDraft(deviceId: "pixel", threadId: 13) == "Still here")
        // Answering it reads it.
        #expect(phone.recentUnreadThreads(limit: 3).map(\.threadId) == [11])
    }
}

/// Records the texts sent; every other action does nothing.
@MainActor
private final class SentTexts: DeviceActions {
    var sent: [(addresses: [String], text: String, threadId: Int64?)] = []
    /// What every send answers, when it isn't sent.
    var refusal: ShareRefusal?

    func sendSMS(_ text: String, to addresses: [String], threadId: Int64?, subId: Int64?,
                 attachments: [OutgoingAttachment], from deviceId: String) -> ShareRefusal? {
        guard refusal == nil else { return refusal }
        sent.append((addresses, text, threadId))
        return nil
    }

    func retrySMS(_ messageId: String, threadId: Int64, on deviceId: String) {}
    func canRetrySMS(_ message: SMSMessage, on deviceId: String) -> Bool { false }
    func sendPing(to deviceId: String) {}
    func sendClipboard(to deviceId: String) -> ShareRefusal? { refusal }
    func copyReceivedClipboard(_ text: String) {}
    func cancelTransfer(_ transferId: UUID) {}
    func sendFiles(_ urls: [URL], to deviceId: String) -> ShareRefusal? { refusal }
    func ringPhone(_ deviceId: String) -> ShareRefusal? { refusal }
    func typeOnPhone(_ keys: [RemoteKey], deviceId: String) {}
    func pasteOnPhone(_ deviceId: String) {}
    func sendPointer(_ command: PointerCommand, deviceId: String) {}
    func pair(with deviceId: String) {}
    func unpair(deviceId: String) {}
    func executeCommand(_ commandId: String, on deviceId: String) {}
    func saveCommand(_ command: RemoteCommand, on deviceId: String) {}
    func deleteCommand(_ commandId: String, on deviceId: String) {}
    func refreshMessages(on deviceId: String) {}
    func openThread(_ threadId: Int64, on deviceId: String) {}
    func openAttachment(_ attachment: SMSAttachment, on deviceId: String) {}
    func loadEarlierMessages(_ threadId: Int64, on deviceId: String) {}
    func markThreadRead(_ threadId: Int64, on deviceId: String) {}
    func setPhoneVolume(_ volume: Int, deviceId: String) {}
    func mediaAction(_ action: String, deviceId: String) {}
    func setMediaLoopStatus(_ status: String, deviceId: String) {}
    func setMediaShuffle(_ on: Bool, deviceId: String) {}
    func seekMedia(toMilliseconds position: Int, deviceId: String) {}
    func chooseMediaPlayer(_ player: String?, on deviceId: String) {}
    func reply(to notification: PhoneNotification, text: String) {}
    func dismiss(_ notification: PhoneNotification) {}
    func perform(_ action: String, on notification: PhoneNotification) {}
    func muteApp(of notification: PhoneNotification) {}
    func unmuteApp(of notification: PhoneNotification) {}
}
