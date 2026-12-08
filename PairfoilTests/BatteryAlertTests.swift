//
//  BatteryAlertTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

@Suite struct BatteryAlertTests {
    private static func report(_ charge: Int, charging: Bool = false, low: Bool) -> DeviceBatteryInfo {
        DeviceBatteryInfo(currentCharge: charge, isCharging: charging, thresholdBatteryEvent: low ? 1 : 0)
    }

    /// Which of `reports`, in order, would show the banner.
    private static func alerts(_ reports: [(String, DeviceBatteryInfo)], from start: LowBatteryAlerts = .init()) -> [Bool] {
        var alerts = start
        return reports.map { alerts.shouldAlert(deviceId: $0.0, info: $0.1) }
    }

    @Test func warnsOnceWhenTheBatteryGoesLow() {
        // Still low, then the same report again on a reconnect: no second banner.
        #expect(Self.alerts([
            ("a", Self.report(20, low: false)),
            ("a", Self.report(14, low: true)),
            ("a", Self.report(13, low: true)),
            ("a", Self.report(13, low: true)),
        ]) == [false, true, false, false])
    }

    @Test func warnsAgainAfterCharging() {
        #expect(Self.alerts([
            ("a", Self.report(14, low: true)),
            ("a", Self.report(15, charging: true, low: false)),
            ("a", Self.report(14, low: true)),
        ]) == [true, false, true])
    }

    @Test func aChargingPhoneIsNeverWarnedAbout() {
        // KDE desktop's rule: low but plugged in is no news.
        #expect(Self.alerts([("a", Self.report(5, charging: true, low: true))]) == [false])
    }

    @Test func eachPhoneIsWarnedAboutSeparately() {
        #expect(Self.alerts([
            ("a", Self.report(10, low: true)),
            ("b", Self.report(10, low: true)),
        ]) == [true, true])

        var forgotten = LowBatteryAlerts()
        _ = forgotten.shouldAlert(deviceId: "a", info: Self.report(10, low: true))
        forgotten.forget(deviceId: "a")
        #expect(Self.alerts([("a", Self.report(10, low: true))], from: forgotten) == [true])
    }

    @Test func aReportWithoutAThresholdIsNotLow() {
        #expect(Self.alerts([("a", DeviceBatteryInfo(currentCharge: 3, isCharging: false))]) == [false])
    }
}
