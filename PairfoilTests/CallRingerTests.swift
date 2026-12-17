//
//  CallRingerTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
@Suite struct CallRingerTests {
    /// Counts rings started and stopped instead of playing a sound.
    final class Sound {
        var started = 0
        var stopped = 0
        var isPlaying: Bool { started > stopped }
    }

    private func ringer(_ sound: Sound, enabled: Bool = true) -> CallRinger {
        CallRinger(isEnabled: { enabled }, play: {
            sound.started += 1
            return { sound.stopped += 1 }
        })
    }

    private func plugin(_ ringer: CallRinger) -> TelephonyPlugin {
        TelephonyPlugin(pauser: FakeMedia(.unknown).pauser(), card: FakeCallCard(), ringer: ringer,
                        removeBanners: { _ in }, postBanner: { _ in }, isPaused: { false })
    }

    private func packet(_ event: String, cancel: Bool = false) -> NetworkPacket {
        var body: [String: Any] = ["event": event, "phoneNumber": "+1555"]
        if cancel { body["isCancel"] = true }
        return NetworkPacket(type: PacketType.telephony, body: body)
    }

    @Test(arguments: [("talking", false), ("missedCall", false), ("ringing", true)])
    func ringsUntilTheCallIsAnsweredMissedOrCancelled(event: String, cancel: Bool) {
        let sound = Sound()
        let plugin = plugin(ringer(sound))

        plugin.handle(packet("ringing"), deviceId: "phone", deviceName: "Pixel")
        #expect(sound.isPlaying)

        plugin.handle(packet(event, cancel: cancel), deviceId: "phone", deviceName: "Pixel")
        #expect(sound.started == 1)
        #expect(!sound.isPlaying)
    }

    @Test func aDroppedPhoneStopsTheRing() {
        let sound = Sound()
        let plugin = plugin(ringer(sound))
        plugin.handle(packet("ringing"), deviceId: "phone", deviceName: "Pixel")

        plugin.endCalls(on: "phone")

        #expect(!sound.isPlaying)
    }

    @Test func offByDefaultSettingMeansNoRing() {
        let sound = Sound()
        let plugin = plugin(ringer(sound, enabled: false))

        plugin.handle(packet("ringing"), deviceId: "phone", deviceName: "Pixel")

        #expect(sound.started == 0)
    }

    @Test func oneRingAtATimeAndOnlyItsPhoneStopsIt() {
        let sound = Sound()
        let ringer = ringer(sound)

        ringer.start(deviceId: "a")
        ringer.start(deviceId: "b")
        #expect(sound.started == 1)

        ringer.stop(deviceId: "b")
        #expect(sound.isPlaying)
        ringer.stop(deviceId: "a")
        #expect(!sound.isPlaying)
        #expect(!ringer.isRinging)
    }

    @Test func pausedMacDoesNotRing() {
        let sound = Sound()
        let plugin = TelephonyPlugin(pauser: FakeMedia(.unknown).pauser(), card: FakeCallCard(), ringer: ringer(sound),
                                     removeBanners: { _ in }, postBanner: { _ in }, isPaused: { true })

        plugin.handle(packet("ringing"), deviceId: "phone", deviceName: "Pixel")

        #expect(sound.started == 0)
    }
}
