//
//  MenuBarIconTests.swift
//  PairfoilTests
//

import AppKit
import Observation
import Testing
@testable import Pairfoil

@MainActor
@Suite struct MenuBarIconTests {
    @Test func theBatteryIsShownOnlyWhenGiven() {
        let plain = MenuBarIcon.image(count: 0, isConnected: true)
        let withBattery = MenuBarIcon.image(count: 0, isConnected: true, battery: 82)
        #expect(plain.size == MenuBarIcon.size)
        #expect(withBattery.size.width > MenuBarIcon.size.width)
        #expect(withBattery.size.height == MenuBarIcon.size.height)
        #expect(withBattery.isTemplate)
        #expect(withBattery.accessibilityDescription?.contains(MenuBarIcon.batteryText(82)) == true)
    }

    @Test func theChargeIsKeptBetweenNoneAndFull() {
        #expect(MenuBarIcon.batteryText(-5) == MenuBarIcon.batteryText(0))
        #expect(MenuBarIcon.batteryText(140) == MenuBarIcon.batteryText(100))
        #expect(MenuBarIcon.batteryText(82).contains("82"))
    }

    @Test func pausedHasItsOwnLookAndName() {
        let paused = MenuBarIcon.cachedImage(count: 3, isConnected: true, isPaused: true)
        #expect(paused !== MenuBarIcon.cachedImage(count: 3, isConnected: true))
        #expect(paused.accessibilityDescription == String(localized: "Pairfoil paused"))
    }

    @Test func eachChargeHasItsOwnCachedImage() {
        let a = MenuBarIcon.cachedImage(count: 1, isConnected: true, battery: 50)
        let b = MenuBarIcon.cachedImage(count: 1, isConnected: true, battery: 51)
        #expect(a !== b)
        #expect(a === MenuBarIcon.cachedImage(count: 1, isConnected: true, battery: 50))
    }

    @Test func theBatteryIsFollowedOnceItsSettingIsTurnedOn() throws {
        let name = "MenuBarIconTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let phone = DeviceViewModel.mockConnectedPhone()
        phone.batteryPercent = 50
        let appModel = PairfoilAppModel.mockEmpty()
        appModel.connectedDevices = [phone]
        let icon = MenuBarIconState(appModel: appModel, defaults: defaults)

        /// Whether the icon would be drawn again after `change`.
        func redraws(_ change: () -> Void) -> Bool {
            let changed = ChangeFlag()
            withObservationTracking { _ = icon.look } onChange: { changed.isSet = true }
            change()
            return changed.isSet
        }
        #expect(icon.look.battery == nil)
        #expect(!redraws { phone.batteryPercent = 49 })
        #expect(redraws {
            defaults.set(true, forKey: MenuBarIcon.batterySettingKey)
            icon.readSetting()
        })
        #expect(icon.look.battery == 49)
        #expect(redraws { phone.batteryPercent = 48 })
        #expect(icon.look.battery == 48)
    }
}

/// Set from an observation's callback, which runs on this same thread.
private final class ChangeFlag: @unchecked Sendable {
    var isSet = false
}
