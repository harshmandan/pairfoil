//
//  PairfoilPauseTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
@Suite struct PairfoilPauseTests {
    private static func defaults() -> UserDefaults {
        let name = "PairfoilPauseTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }

    private static func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    // MARK: - Timing

    @Test func pausesUntilTheEndAndNoLonger() {
        let defaults = Self.defaults()
        let start = Self.date(8, 14)
        var now = start
        let pause = PairfoilPause(defaults: defaults, now: { now })
        #expect(!pause.isPaused)
        #expect(!PauseState.isPaused(in: defaults, now: now))

        pause.pause(for: 3600)
        #expect(pause.until == start.addingTimeInterval(3600))
        #expect(PauseState.isPaused(in: defaults, now: now))

        // The gates read the end time, so they open on time without the timer.
        now = start.addingTimeInterval(3601)
        #expect(!PauseState.isPaused(in: defaults, now: now))

        // The timer's wake-up (or a relaunch) clears the saved time.
        pause.refresh()
        #expect(!pause.isPaused)
        #expect(defaults.object(forKey: PauseState.untilKey) == nil)
    }

    @Test func resumeEndsThePauseAtOnce() {
        let defaults = Self.defaults()
        let pause = PairfoilPause(defaults: defaults)
        pause.pauseUntilTomorrow()
        #expect(pause.isPaused)
        pause.resume()
        #expect(!pause.isPaused)
        #expect(!PauseState.isPaused(in: defaults))
    }

    @Test func aPauseSurvivesARelaunch() {
        let defaults = Self.defaults()
        PairfoilPause(defaults: defaults).pause(for: 3600)
        #expect(PairfoilPause(defaults: defaults).isPaused)
    }

    @Test func resumesByItself() async throws {
        let defaults = Self.defaults()
        let pause = PairfoilPause(defaults: defaults)
        pause.pause(for: 0.2)
        #expect(pause.isPaused)
        // The wake-up waits at least half a second.
        try await Task.sleep(for: .seconds(1.5))
        #expect(!pause.isPaused)
        #expect(defaults.object(forKey: PauseState.untilKey) == nil)
    }

    @Test func tomorrowMeansEightInTheMorning() {
        let calendar = Self.calendar
        #expect(PauseState.tomorrowMorning(after: Self.date(8, 14, 30), calendar: calendar) == Self.date(9, 8))
        #expect(PauseState.tomorrowMorning(after: Self.date(8, 23, 50), calendar: calendar) == Self.date(9, 8))
        // After midnight, tomorrow is the coming morning, not the one after.
        #expect(PauseState.tomorrowMorning(after: Self.date(9, 1), calendar: calendar) == Self.date(9, 8))
        // Once the day has started, it's the next one.
        #expect(PauseState.tomorrowMorning(after: Self.date(9, 7), calendar: calendar) == Self.date(10, 8))
    }

    @Test func thisEveningMeansSixUntilItHasCome() {
        let calendar = Self.calendar
        #expect(PauseState.thisEvening(after: Self.date(8, 14, 30), calendar: calendar) == Self.date(8, 18))
        // Once it's evening, there's no "this evening" left to offer.
        #expect(PauseState.thisEvening(after: Self.date(8, 18), calendar: calendar) == nil)
        #expect(PauseState.thisEvening(after: Self.date(8, 22), calendar: calendar) == nil)
    }

    @Test func aPauseWithNoEndLastsUntilResumed() {
        let defaults = Self.defaults()
        var now = Self.date(8, 14)
        let pause = PairfoilPause(defaults: defaults, now: { now })
        pause.pauseIndefinitely()
        #expect(pause.isPaused)
        #expect(pause.isIndefinite)
        // Years later, after relaunches, still paused.
        now = Self.date(8, 14).addingTimeInterval(3 * 365 * 24 * 3600)
        pause.refresh()
        #expect(PairfoilPause(defaults: defaults, now: { now }).isPaused)
        pause.resume()
        #expect(!pause.isPaused)
        #expect(!pause.isIndefinite)
    }

    // MARK: - What pauses

    @Test func batteryAlertsWaitAndDontPileUp() {
        let defaults = Self.defaults()
        defaults.set(true, forKey: BatteryPlugin.chargeAlertKey)
        let plugin = BatteryPlugin(defaults: defaults)
        var posted: [String] = []
        plugin.postLowBattery = { _, _, charge in posted.append("low \(charge)") }
        plugin.postCharged = { _, _, level in posted.append("charged \(level)") }

        defaults.set(Date.now.addingTimeInterval(3600).timeIntervalSinceReferenceDate, forKey: PauseState.untilKey)
        plugin.receive(DeviceBatteryInfo(currentCharge: 79, isCharging: true), deviceId: "a", deviceName: "Pixel")
        plugin.receive(DeviceBatteryInfo(currentCharge: 80, isCharging: true), deviceId: "a", deviceName: "Pixel")
        plugin.receive(DeviceBatteryInfo(currentCharge: 10, isCharging: false, thresholdBatteryEvent: 1),
                       deviceId: "b", deviceName: "Pixel")
        // The battery itself is still shown.
        #expect(plugin.deviceBatteries["a"]?.currentCharge == 80)
        #expect(posted.isEmpty)

        // Resumed: what happened while paused isn't announced late.
        defaults.removeObject(forKey: PauseState.untilKey)
        plugin.receive(DeviceBatteryInfo(currentCharge: 81, isCharging: true), deviceId: "a", deviceName: "Pixel")
        plugin.receive(DeviceBatteryInfo(currentCharge: 9, isCharging: false, thresholdBatteryEvent: 1),
                       deviceId: "b", deviceName: "Pixel")
        #expect(posted.isEmpty)

        // The next real crossing is.
        plugin.receive(DeviceBatteryInfo(currentCharge: 79, isCharging: true), deviceId: "a", deviceName: "Pixel")
        plugin.receive(DeviceBatteryInfo(currentCharge: 80, isCharging: true), deviceId: "a", deviceName: "Pixel")
        #expect(posted == ["charged 80"])
    }

    @Test func aCallWhilePausedNeitherRingsNorStopsTheMusic() {
        let media = FakeMedia(.playing(app: "com.apple.Music"))
        let pauser = media.pauser()
        let card = FakeCallCard()
        let plugin = TelephonyPlugin(pauser: pauser, card: card, removeBanners: { _ in }, postBanner: { _ in }, isPaused: { true })

        plugin.handle(NetworkPacket(type: PacketType.telephony, body: ["event": "ringing", "phoneNumber": "+1555"]),
                      deviceId: "phone", deviceName: "Pixel")
        #expect(card.open.isEmpty)
        #expect(pauser.activeCalls.isEmpty)
        #expect(media.status == .playing(app: "com.apple.Music"))

        // The call ending is still handled, and harmless.
        plugin.handle(NetworkPacket(type: PacketType.telephony, body: ["event": "ringing", "isCancel": true]),
                      deviceId: "phone", deviceName: "Pixel")
        #expect(media.status == .playing(app: "com.apple.Music"))
    }
}
