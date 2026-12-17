//
//  SMSLinkTests.swift
//  PairfoilTests
//
//  Reading `sms:` links and what opening one shows.
//

import Foundation
import Testing
@testable import Pairfoil

struct SMSLinkTests {
    private func link(_ string: String) -> SMSLink? {
        URL(string: string).flatMap(SMSLink.init(url:))
    }

    @Test func oneNumber() {
        #expect(link("sms:+15551234567") == SMSLink(recipients: ["+15551234567"], body: nil))
        #expect(link("SMS:5551234") == SMSLink(recipients: ["5551234"], body: nil))
        #expect(link("sms://+15551234567") == SMSLink(recipients: ["+15551234567"], body: nil))
    }

    @Test func severalNumbersMakeAGroup() {
        #expect(link("sms:+1555000111,+1555000222")?.recipients == ["+1555000111", "+1555000222"])
        #expect(link("sms:+1555000111;+1555000222")?.recipients == ["+1555000111", "+1555000222"])
        // Empty entries and spaces left by careless links are dropped.
        #expect(link("sms:+1555000111,,%20+1555000222%20")?.recipients == ["+1555000111", "+1555000222"])
    }

    @Test func theBodyComesAfterAQuestionMarkOrAnAmpersand() {
        #expect(link("sms:+123?body=hi") == SMSLink(recipients: ["+123"], body: "hi"))
        // As iOS writes it.
        #expect(link("sms:+123&body=hi") == SMSLink(recipients: ["+123"], body: "hi"))
        #expect(link("sms:+1,+2?body=Dinner%20at%208%3F") == SMSLink(recipients: ["+1", "+2"], body: "Dinner at 8?"))
        #expect(link("sms:+123?subject=x&body=Caf%C3%A9") == SMSLink(recipients: ["+123"], body: "Café"))
        #expect(link("sms:+123?BODY=hi")?.body == "hi")
    }

    @Test func plusSignsStayPlusSigns() {
        // A "+" starts international numbers; RFC 5724 writes spaces as %20.
        #expect(link("sms:+44?body=1+1")?.body == "1+1")
    }

    @Test func aLinkMayNameNobody() {
        #expect(link("sms:?body=hello") == SMSLink(recipients: [], body: "hello"))
        #expect(link("sms:+123?body=") == SMSLink(recipients: ["+123"], body: nil))
    }

    @Test func otherLinksAreNotSMSLinks() {
        #expect(link("sms:") == nil)
        #expect(link("sms:?body=") == nil)
        #expect(link("tel:+123") == nil)
        #expect(link("https://example.com/sms:+123") == nil)
    }
}

/// What the Messages page does with a link.
@MainActor
struct SMSLinkPageTests {
    private let alex = SMSConversation(threadId: 5, addresses: ["+33612345678"])
    private let group = SMSConversation(threadId: 6, addresses: ["+33612345678", "+33698765432"])

    @Test func aLinkToSomeoneYouTextOpensTheirConversationWithTheText() {
        let device = DeviceViewModel(id: "link-phone-1", name: "Phone", smsThreads: [alex, group])
        defer { MessageDrafts.forget(deviceId: device.id) }
        device.messages.open(SMSLink(recipients: ["06 12 34 56 78"], body: "On my way"))
        device.messages.showLink(in: device)

        #expect(device.messages.selectedThreadId == 5)
        #expect(device.messages.isSelectionChosen)
        #expect(!device.messages.isComposing)
        #expect(device.messages.link == nil)
        #expect(MessageDrafts.text(for: MessageDrafts.key(deviceId: device.id, threadId: 5)) == "On my way")
    }

    @Test func aLinkToAGroupOpensTheGroup() {
        let device = DeviceViewModel(id: "link-phone-2", name: "Phone", smsThreads: [alex, group])
        device.messages.open(SMSLink(recipients: ["+33698765432", "+33612345678"], body: nil))
        device.messages.showLink(in: device)
        #expect(device.messages.selectedThreadId == 6)
    }

    @Test func aLinkToSomeoneNewStartsANewMessage() {
        let device = DeviceViewModel(id: "link-phone-3", name: "Phone", smsThreads: [alex])
        defer { MessageDrafts.forget(deviceId: device.id) }
        device.messages.choose(5)
        let revision = device.messages.composeRevision
        device.messages.open(SMSLink(recipients: ["+15550001111", "+15550002222"], body: "Hi both"))
        device.messages.showLink(in: device)

        #expect(device.messages.isComposing)
        #expect(device.messages.selectedThreadId == MessagesState.draftTag)
        #expect(device.messages.threadBeforeComposing == 5)
        #expect(device.messages.composeRevision == revision + 1)
        #expect(MessageDrafts.text(for: MessageDrafts.key(deviceId: device.id, threadId: nil)) == "Hi both")
        // The new message takes the people once.
        #expect(device.messages.takeComposeRecipients() == ["+15550001111", "+15550002222"])
        #expect(device.messages.takeComposeRecipients().isEmpty)
    }

    @Test func nothingIsShownTwice() {
        let device = DeviceViewModel(id: "link-phone-4", name: "Phone", smsThreads: [alex])
        device.messages.showLink(in: device)
        #expect(device.messages.selectedThreadId == nil)
        #expect(device.messages.prefillRevision == 0)
    }

    @Test func linksGoToPhonesBeforeOtherDevices() {
        let phone = DeviceViewModel(id: "p", name: "Pixel", deviceType: .phone)
        let tablet = DeviceViewModel(id: "t", name: "Tab", deviceType: .tablet)
        let offline = DeviceViewModel(id: "o", name: "Old", deviceType: .phone, status: .offline)
        #expect(SMSLinkRouter.phones(in: [tablet, phone, offline]).map(\.id) == ["p"])
        #expect(SMSLinkRouter.phones(in: [tablet, offline]).map(\.id) == ["t"])
    }
}
