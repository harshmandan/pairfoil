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
        let plugin = TelephonyPlugin(pauser: pauser, card: card, removeBanners: { removed += $0 })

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

    @Test func aDropLeavesOtherPhonesCallsAlone() {
        let pauser = FakeMedia(.unknown).pauser()
        let card = FakeCallCard()
        let plugin = TelephonyPlugin(pauser: pauser, card: card, removeBanners: { _ in })
        pauser.callStarted("a")
        pauser.callStarted("b")
        card.ringing(deviceId: "a", caller: Self.caller)
        card.ringing(deviceId: "b", caller: Self.caller)

        plugin.endCalls(on: "a")

        #expect(card.open == ["b"])
        #expect(pauser.activeCalls == ["b"])
    }
}
