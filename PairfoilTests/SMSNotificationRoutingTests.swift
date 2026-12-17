//
//  SMSNotificationRoutingTests.swift
//  PairfoilTests
//
//  Clicking a text's notification opens its conversation in Messages, or
//  the list when it can't be told which.
//

import Foundation
import Testing
import UserNotifications
@testable import Pairfoil

@MainActor
struct SMSNotificationRoutingTests {
    @Test func recognisesTextMessageAppsByPackage() {
        #expect(SMSNotificationMatcher.isSMSApp(appName: "Messages", notificationId: "0|com.google.android.apps.messaging|1|null|101"))
        #expect(SMSNotificationMatcher.isSMSApp(appName: "Localised", notificationId: "0|com.samsung.android.messaging|2|null|102"))
        #expect(SMSNotificationMatcher.isSMSApp(appName: "Textra", notificationId: "0|com.textra|4|null|104"))
        // An ID with no package: the name is all there is.
        #expect(SMSNotificationMatcher.isSMSApp(appName: "Messages", notificationId: "legacy-opaque-id"))

        #expect(!SMSNotificationMatcher.isSMSApp(appName: "WhatsApp", notificationId: "0|com.whatsapp|5|null|105"))
        #expect(!SMSNotificationMatcher.isSMSApp(appName: "Messages", notificationId: "0|org.thoughtcrime.securesms|6|null|106"))
        #expect(!SMSNotificationMatcher.isSMSApp(appName: "Slack", notificationId: "legacy-slack"))
    }

    @Test func findsTheConversationOrNoneWhenUnsure() {
        var contacts = ContactBook()
        contacts.set(Contact(name: "Alex Rivera", numbers: ["+1 555 234 5678"], photo: nil), for: "c1")
        contacts.set(Contact(name: "Chris Taylor", numbers: ["+1 555 111 0001"], photo: nil), for: "c2")
        contacts.set(Contact(name: "Chris Taylor", numbers: ["+1 555 222 0002"], photo: nil), for: "c3")

        let now = Date()
        func thread(_ id: Int64, _ address: String, _ body: String) -> SMSConversation {
            SMSConversation(threadId: id, addresses: [address], messages: [
                SMSMessage(body: body, addresses: [address], date: now, type: 1, threadId: id, read: false)
            ])
        }
        let threads = [
            thread(10, "+15552345678", "See you at 5"),
            thread(20, "+15551110001", "Dinner tonight?"),
            thread(30, "+15552220002", "Sending the slides"),
            thread(40, "bluedart_yftwsowo_agent@rbm.goog", "Your parcel is out for delivery")
        ]
        func match(_ title: String, _ text: String) -> Int64? {
            SMSNotificationMatcher.threadId(title: title, text: text, threads: threads, contacts: contacts)
        }

        #expect(match("(555) 234-5678", "See you at 5") == 10)
        #expect(match("Alex Rivera", "Anything") == 10)
        #expect(match("Bluedart", "Your parcel") == 40)
        // Two contacts of the same name: the text decides.
        #expect(match("Chris Taylor", "Sending the slides") == 30)
        #expect(match("Chris Taylor", "New message") == nil)
        #expect(match("Unknown Sender", "Hello") == nil)
    }

    @Test func readsTheRouteFromANotification() throws {
        let phone = try #require(NotificationPlugin.messagesRoute(for: [
            "deviceId": "pixel", "notifId": "0|com.google.android.apps.messaging|1|null|101",
            "appName": "Messages", "title": "Alex Rivera", "text": "See you at 5"
        ], body: ""))
        #expect(phone.deviceId == "pixel")
        #expect(phone.title == "Alex Rivera")
        #expect(phone.text == "See you at 5")

        // The telephony plugin's banner, found by the number.
        let content = try #require(TelephonyPlugin.banner(for: "sms", who: "Alex Rivera", number: "+15552345678",
                                                          deviceId: "pixel", messageBody: "On my way"))
        let telephony = try #require(NotificationPlugin.messagesRoute(for: content.userInfo, body: content.body))
        #expect(telephony.title == "+15552345678")
        #expect(telephony.text == "On my way")

        #expect(NotificationPlugin.messagesRoute(for: [
            "deviceId": "pixel", "notifId": "0|com.whatsapp|5|null|105", "appName": "WhatsApp", "title": "Alex"
        ], body: "") == nil)
    }

    /// A banner has room for one button: a code's or a reply's goes first.
    @Test func onlyATextWithNoCodeOrReplyOffersMarkAsRead() {
        func category(code: Bool = false, reply: Bool = false, text: Bool) -> String {
            NotificationPlugin.category(hasCode: code, hasReply: reply, isText: text)
        }
        #expect(category(text: true) == NotificationPlugin.textCategory)
        #expect(category(text: false) == NotificationPlugin.plainCategory)
        #expect(category(reply: true, text: true) == NotificationPlugin.replyCategory)
        #expect(category(code: true, text: true) == NotificationPlugin.codeCategory)
        #expect(category(code: true, reply: true, text: true) == NotificationPlugin.codeReplyCategory)
    }

    @Test func openingMessagesAsksForTheSectionAndConversation() throws {
        let model = PairfoilAppModel.mock()
        model.openMessages(deviceId: "mock_phone", threadId: 102)
        #expect(model.selectedDeviceId == "mock_phone")
        #expect(model.route == .section("mock_phone", .messages))
        let phone = try #require(model.connectedDevices.first { $0.id == "mock_phone" })
        #expect(phone.requestedThreadId == 102)
    }
}
