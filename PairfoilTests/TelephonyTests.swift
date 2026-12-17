//
//  TelephonyTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
final class FakeCallCard: CallCardShowing {
    var open: Set<String> = []
    func ringing(deviceId: String, caller: CallCard.Caller) { open.insert(deviceId) }
    func talking(deviceId: String, caller: CallCard.Caller) { open.insert(deviceId) }
    func ended(deviceId: String) { open.remove(deviceId) }
    func missed(deviceId: String) { open.remove(deviceId) }
}

@MainActor
@Suite struct TelephonyTests {
    private static let caller = CallCard.Caller(name: "Ada", isContact: true, number: nil, photo: nil, deviceName: "Pixel")

    @Test func aDroppedPhoneEndsItsCall() async throws {
        let media = FakeMedia(.playing(app: "com.apple.Music"))
        let pauser = media.pauser()
        let card = FakeCallCard()
        var removed: [String] = []
        let plugin = TelephonyPlugin(pauser: pauser, card: card, removeBanners: { removed += $0 }, postBanner: { _ in })

        // The phone rings: media pauses and the card opens.
        pauser.callStarted("phone")
        card.ringing(deviceId: "phone", caller: Self.caller)
        #expect(media.status == .notPlaying(app: "com.apple.Music"))

        // Then it drops off the network, which is what onDisconnected runs.
        plugin.endCalls(on: "phone")

        #expect(card.open.isEmpty)
        #expect(pauser.activeCalls.isEmpty)
        #expect(Set(removed) == ["pairfoil-telephony-phone-ringing", "pairfoil-telephony-phone-talking"])
        try await Task.sleep(for: .milliseconds(150))
        #expect(media.status == .playing(app: "com.apple.Music"))
        #expect(pauser.pausedApp == nil)

        // The next call pauses again.
        pauser.callStarted("phone")
        #expect(media.status == .notPlaying(app: "com.apple.Music"))
    }

    @Test func aNumberIsNotAContactName() {
        // Android without contacts permission sends the number as the name.
        #expect(TelephonyPlugin.contactName(reported: "+15550109999", number: "+15550109999") == nil)
        // Formatted differently from phoneNumber, still the same number.
        #expect(TelephonyPlugin.contactName(reported: "+1 (555) 010-9999", number: "5550109999") == nil)
        #expect(TelephonyPlugin.contactName(reported: "06 12 34 56 78", number: "+33612345678") == nil)
        // A number with no phoneNumber beside it.
        #expect(TelephonyPlugin.contactName(reported: "555-0109", number: nil) == nil)
        #expect(TelephonyPlugin.contactName(reported: "  ", number: "555") == nil)
        #expect(TelephonyPlugin.contactName(reported: nil, number: "555") == nil)
    }

    @Test func aRealNameIsKept() {
        #expect(TelephonyPlugin.contactName(reported: "Ada Lovelace", number: "+15550109999") == "Ada Lovelace")
        #expect(TelephonyPlugin.contactName(reported: "Mum 2", number: "+15550109999") == "Mum 2")
        #expect(TelephonyPlugin.contactName(reported: "近藤", number: "09012345678") == "近藤")
        #expect(TelephonyPlugin.isNumberText("+44 20 7946 0958"))
        #expect(TelephonyPlugin.isNumberText("٠١٢٣٤٥٦٧٨٩"))
        #expect(!TelephonyPlugin.isNumberText("Bank"))
        #expect(!TelephonyPlugin.isNumberText("AX-HDFCBK"))
    }

    @Test func aDropLeavesOtherPhonesCallsAlone() {
        let pauser = FakeMedia(.unknown).pauser()
        let card = FakeCallCard()
        let plugin = TelephonyPlugin(pauser: pauser, card: card, removeBanners: { _ in }, postBanner: { _ in })
        pauser.callStarted("a")
        pauser.callStarted("b")
        card.ringing(deviceId: "a", caller: Self.caller)
        card.ringing(deviceId: "b", caller: Self.caller)

        plugin.endCalls(on: "a")

        #expect(card.open == ["b"])
        #expect(pauser.activeCalls == ["b"])
    }
}
