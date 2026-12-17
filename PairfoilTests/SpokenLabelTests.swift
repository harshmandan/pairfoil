//
//  SpokenLabelTests.swift
//  PairfoilTests
//
//  What VoiceOver says for rows whose label is put together in code rather
//  than read off the screen.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct SpokenLabelTests {
    @Test func threadRowSaysWhoHowManyAndWhat() {
        #expect(ThreadSummary.spokenLabel(title: "Alex", unreadCount: 2, snippet: "See you at 8")
                == "Alex, 2 unread, last message: See you at 8")
    }

    @Test func readThreadLeavesOutTheCount() {
        #expect(ThreadSummary.spokenLabel(title: "Alex", unreadCount: 0, snippet: "Thanks")
                == "Alex, last message: Thanks")
    }

    @Test func threadWithNoTextIsJustItsName() {
        #expect(ThreadSummary.spokenLabel(title: "+1 415 555 0134", unreadCount: 0, snippet: "") == "+1 415 555 0134")
    }

    @Test func bubbleSaysWhoSentIt() {
        #expect(MessageSpeech.label(body: "On my way", from: nil) == "You: On my way")
        #expect(MessageSpeech.label(body: "See you at 8", from: "Alex") == "Alex: See you at 8")
    }

    @Test func attachmentSaysWhoSentIt() {
        #expect(MessageSpeech.attachmentLabel(kind: "Photo", from: "Alex") == "Photo from Alex")
        #expect(MessageSpeech.attachmentLabel(kind: "Photo", from: nil) == "Photo you sent")
    }

    @Test func bubbleValueSaysWhenAndWhetherItWentOut() {
        let date = Date(timeIntervalSince1970: 1_796_000_000)
        let when = date.formatted(date: .abbreviated, time: .shortened)
        #expect(MessageSpeech.value(date: date, isFailed: false, isDraft: false) == when)
        #expect(MessageSpeech.value(date: date, isFailed: true, isDraft: false) == "\(when), not delivered")
        #expect(MessageSpeech.value(date: date, isFailed: false, isDraft: true) == "\(when), draft")
    }

    @Test func statusLineIsSpokenWithPausesNotDots() {
        let items: [DeviceStatusItem] = [.connection(viaTailscale: false), .battery(percent: 82, charging: false), .network("5G")]
        #expect(DeviceStatusItem.summary(items) == "Wi-Fi · 82% · 5G")
        #expect(DeviceStatusItem.spokenSummary(items) == "Wi-Fi, 82%, 5G")
    }
}
