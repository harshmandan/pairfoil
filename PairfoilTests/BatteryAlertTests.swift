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

@Suite struct ChargeAlertTests {
    private static func report(_ charge: Int, charging: Bool = true) -> DeviceBatteryInfo {
        DeviceBatteryInfo(currentCharge: charge, isCharging: charging)
    }

    /// Which of `reports`, in order, would show the "charged" banner at `level`.
    private static func alerts(_ reports: [(String, DeviceBatteryInfo)], level: Int = 80,
                               from start: ChargeAlerts = .init()) -> [Bool] {
        var alerts = start
        return reports.map { alerts.shouldAlert(deviceId: $0.0, info: $0.1, level: level) }
    }

    @Test func alertsOnceWhenAChargingPhoneCrossesTheLevel() {
        #expect(Self.alerts([
            ("a", Self.report(78)),
            ("a", Self.report(79)),
            ("a", Self.report(80)),
            ("a", Self.report(81)),
            ("a", Self.report(81)),
        ]) == [false, false, true, false, false])
    }

    @Test func aJumpPastTheLevelStillCounts() {
        // Reports come when the charge changes, which can skip a percent.
        #expect(Self.alerts([("a", Self.report(78)), ("a", Self.report(83))]) == [false, true])
    }

    @Test func notChargingIsNeverAnnounced() {
        // Above the level but unplugged: nothing to tell.
        #expect(Self.alerts([
            ("a", Self.report(79, charging: false)),
            ("a", Self.report(80, charging: false)),
        ]) == [false, false])
    }

    @Test func pluggingInAboveTheLevelSaysNothing() {
        #expect(Self.alerts([
            ("a", Self.report(90, charging: false)),
            ("a", Self.report(90)),
            ("a", Self.report(91)),
        ]) == [false, false, false])
    }

    @Test func theFirstReportIsNeverACrossing() {
        // Right after Pairfoil starts, nothing is known about before.
        #expect(Self.alerts([("a", Self.report(85))]) == [false])
    }

    @Test func reconnectingAboveTheLevelDoesNotAlert() {
        var alerts = ChargeAlerts()
        #expect(alerts.shouldAlert(deviceId: "a", info: Self.report(75), level: 80) == false)
        alerts.disconnected(deviceId: "a")
        // It charged past the level while away; on return it repeats its report.
        #expect(Self.alerts([("a", Self.report(85)), ("a", Self.report(85))], from: alerts) == [false, false])
    }

    @Test func rearmsOnlyAfterDroppingBelowTheLevel() {
        #expect(Self.alerts([
            ("a", Self.report(79)),
            ("a", Self.report(80)),            // alert
            ("a", Self.report(82, charging: false)),
            ("a", Self.report(82)),            // replugged above: no crossing
            ("a", Self.report(78, charging: false)),
            ("a", Self.report(78)),            // replugged below
            ("a", Self.report(80)),            // alert again
        ]) == [false, true, false, false, false, false, true])
    }

    @Test func fullyChargedAtAHundred() {
        #expect(Self.alerts([("a", Self.report(99)), ("a", Self.report(100))], level: 100) == [false, true])
        #expect(BatteryPlugin.chargedText(deviceName: "Pixel", level: 100).contains("fully charged"))
        #expect(BatteryPlugin.chargedText(deviceName: "Pixel", level: 80).contains("80%"))
    }

    @Test func eachPhoneIsTrackedSeparately() {
        #expect(Self.alerts([
            ("a", Self.report(79)),
            ("b", Self.report(85)),
            ("a", Self.report(80)),
            ("b", Self.report(86)),
        ]) == [false, false, true, false])

        var forgotten = ChargeAlerts()
        _ = forgotten.shouldAlert(deviceId: "a", info: Self.report(79), level: 80)
        forgotten.forget(deviceId: "a")
        #expect(Self.alerts([("a", Self.report(80))], from: forgotten) == [false])
    }

    @Test func levelsKeepToTheStepsSettingsOffers() {
        #expect(BatteryPlugin.clampedChargeLevel(80) == 80)
        #expect(BatteryPlugin.clampedChargeLevel(82) == 80)
        #expect(BatteryPlugin.clampedChargeLevel(83) == 85)
        #expect(BatteryPlugin.clampedChargeLevel(10) == 50)
        #expect(BatteryPlugin.clampedChargeLevel(150) == 100)
    }
}
