//
//  SettingsLayoutTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
@Suite struct SettingsLayoutTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }

    private static func date(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: hour, minute: minute))!
    }

    // A phone's page must keep every switch reachable after regrouping.
    @Test func everyPluginIsInExactlyOneGroup() {
        let listed = DeviceSettingsSide.allCases.flatMap { DeviceSettingsGroup.groups($0) }.flatMap(\.plugins)
        #expect(listed.count == PluginID.allCases.count)
        #expect(Set(listed) == Set(PluginID.allCases))
    }

    @Test func phoneActingOnTheMacIsOnItsOwnSide() {
        let onMac = Set(DeviceSettingsGroup.groups(.onThisMac).flatMap(\.plugins))
        #expect(onMac == [.mpriscontrol, .systemvolume, .findthisdevice, .mousepad, .presenter, .runcommand, .lockdevice])
    }

    @Test func filtersSummary() {
        #expect(DevicesSettings.filtersSummary(filters: 0, muted: 0) == "None")
        #expect(DevicesSettings.filtersSummary(filters: 1, muted: 0) == "1 filter")
        #expect(DevicesSettings.filtersSummary(filters: 2, muted: 1) == "2 filters and 1 muted app")
    }

    @Test func chargeAlertChoicesFollowTheSteps() {
        #expect(GeneralSettings.chargeAlertChoices.first == 50)
        #expect(GeneralSettings.chargeAlertChoices.last == 100)
        #expect(GeneralSettings.chargeAlertChoices.contains(BatteryPlugin.defaultChargeAlertLevel))
    }

    @Test func pauseChoicesEnd() {
        let morning = Self.date(10)
        #expect(PauseChoice.oneHour.end(after: morning, calendar: Self.calendar) == Self.date(11))
        #expect(PauseChoice.thisEvening.end(after: morning, calendar: Self.calendar) == Self.date(PauseChoice.eveningHour))
        let resumed = PauseChoice.untilResumed.end(after: morning, calendar: Self.calendar)!
        #expect(PauseChoice.isUntilResumed(resumed, now: morning))
        #expect(!PauseChoice.isUntilResumed(Self.date(11), now: morning))
    }

    @Test func thisEveningIsGoneOnceItsEvening() {
        let late = Self.date(19, 30)
        #expect(PauseChoice.thisEvening.end(after: late, calendar: Self.calendar) == nil)
        #expect(PauseChoice.available(at: late, calendar: Self.calendar) == [.oneHour, .tomorrowMorning, .untilResumed])
        #expect(PauseChoice.available(at: Self.date(9), calendar: Self.calendar) == PauseChoice.allCases)
    }
}
