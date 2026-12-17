//
//  LowBatteryTests.swift
//  PairfoilTests
//

import SwiftUI
import Testing
@testable import Pairfoil

@MainActor
struct LowBatteryTests {
    @Test(arguments: [(0, true), (19, true), (20, true), (21, false), (100, false)])
    func theRingAndTheStatusLineAgree(percent: Int, isLow: Bool) {
        #expect(LowBattery.isLow(percent, charging: false) == isLow)
        #expect((DeviceStatusItem.battery(percent: percent, charging: false).tint == .red) == isLow)
        #expect((GlassStatusRing.batteryStyle(percent, charging: false) == .red) == isLow)
    }

    @Test func aChargingPhoneIsNeverLow() {
        #expect(!LowBattery.isLow(5, charging: true))
        #expect(DeviceStatusItem.battery(percent: 5, charging: true).tint == .green)
        #expect(GlassStatusRing.batteryStyle(5, charging: true) == .green)
    }

    @Test func theRingSaysHowThePhoneIsReached() {
        let phone = DeviceViewModel.mockConnectedPhone()
        #expect(GlassStatusRing(device: phone, size: 40).spoken.hasPrefix(String(localized: "Wi-Fi")))
        phone.isViaTailscale = true
        #expect(GlassStatusRing(device: phone, size: 40).spoken.hasPrefix("Tailscale"))
    }
}
