//
//  UIStateTests.swift
//  PairfoilTests
//
//  State the views read, kept in the view models so the views that show it
//  redraw only when it changes.
//

import Foundation
import AppKit
import SwiftUI
import Testing
@testable import Pairfoil

@MainActor
struct UIStateTests {
    @Test func countsWhatsWaitingAcrossConnectedPhones() throws {
        let model = PairfoilAppModel.mock()
        let phone = try #require(model.connectedDevices.first { $0.id == "mock_phone" })
        // A texting app's notification is the unread text: counted once.
        let expected = phone.windowNotifications.count + phone.unreadMessageCount
        #expect(expected > 0)
        #expect(model.waitingCount == expected)

        phone.notifications = []
        model.recountWaiting()
        #expect(model.waitingCount == phone.unreadMessageCount)
    }

    @Test func stopsWaitingForPairingWithNoPageOpen() async throws {
        let nearby = DeviceViewModel(id: "n", name: "Nearby", status: .available)
        nearby.pairingTimeout = .milliseconds(50)
        nearby.pair()
        #expect(nearby.isAwaitingPairing)
        // Waits for the timeout instead of a fixed time: under load the timer
        // can fire well after 50 ms.
        let deadline = ContinuousClock.now + .seconds(5)
        while nearby.isAwaitingPairing, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!nearby.isAwaitingPairing)

        // Asking again starts the wait again, and an answer ends it early
        // without the old timer ending a later wait.
        nearby.pairingTimeout = .milliseconds(200)
        nearby.pair()
        nearby.isAwaitingPairing = false
        nearby.pairingTimeout = .seconds(30)
        nearby.pair()
        try await Task.sleep(for: .milliseconds(400))
        #expect(nearby.isAwaitingPairing)
    }

    /// The phone declining takes its key away, well before the wait's end.
    @Test func decliningEndsTheWaitAtOnce() {
        let nearby = DeviceViewModel(id: "n", name: "Nearby", status: .available)
        nearby.pair()
        // No key yet: the request is still on its way.
        nearby.pairingKeyChanged(to: nil)
        #expect(nearby.isAwaitingPairing)
        nearby.pairingKeyChanged(to: "54DC916E")
        #expect(nearby.isAwaitingPairing)
        nearby.pairingKeyChanged(to: nil)
        #expect(!nearby.isAwaitingPairing)
        #expect(nearby.pairingVerificationKey == nil)
    }

    @Test func settingsFollowsPairingsMadeWhileOpen() async throws {
        let suite = "UIStateTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TrustStore(defaults: defaults)
        let settings = SettingsViewModel(isMock: true)
        settings.follow(store)
        #expect(settings.pairedDevices.isEmpty)

        let id = "settings_follow_device_0123456789ab"
        store.add(device: PairedDevice(deviceId: id, deviceName: "Pixel", deviceType: .phone, certificateFingerprint: "AA"))
        try await waitUntil { settings.pairedDevices.map(\.deviceId) == [id] }
        #expect(settings.pairedDevices.map(\.deviceId) == [id])

        store.remove(deviceId: id, reason: "test")
        try await waitUntil { settings.pairedDevices.isEmpty }
        #expect(settings.pairedDevices.isEmpty)
    }

    @Test func cleansThisMacsNameAsThePhoneWould() {
        #expect(SettingsViewModel.cleanedDeviceName("  Harsh's MacBook (Pro)!  ") == "Harshs MacBook Pro")
        #expect(SettingsViewModel.cleanedDeviceName(String(repeating: "a", count: 40))?.count == 32)
        // A space left at the cut isn't kept.
        #expect(SettingsViewModel.cleanedDeviceName(String(repeating: "a", count: 31) + " b") == String(repeating: "a", count: 31))
        #expect(SettingsViewModel.cleanedDeviceName("   ") == nil)
        #expect(SettingsViewModel.cleanedDeviceName("?!.") == nil)

        let settings = SettingsViewModel.mock()
        #expect(settings.saveDeviceName("...") == "MacBook Air")
        #expect(settings.saveDeviceName(" Studio: Desk ") == "Studio Desk")
        #expect(settings.deviceName == "Studio Desk")
    }

    @Test func sidebarToggleHasItsShortcut() throws {
        let items = (NSApp.mainMenu?.items ?? []).flatMap { $0.submenu?.items ?? [] }
        let toggle = try #require(items.first { $0.action == #selector(NSSplitViewController.toggleSidebar(_:)) })
        #expect(toggle.keyEquivalent == "s")
        #expect(toggle.keyEquivalentModifierMask == [.control, .command])
    }

    @Test func saysHowADeviceIsDoingTheSameWayEverywhere() {
        let phone = DeviceViewModel.mockConnectedPhone()
        #expect(phone.statusItems == [.connection(viaTailscale: false), .battery(percent: 82, charging: true), .network("5G")])
        #expect(DeviceStatusItem.summary(phone.statusItems) == "Wi-Fi · 82% · 5G")
        #expect(DeviceStatusItem.battery(percent: 82, charging: true).tint == .green)
        #expect(DeviceStatusItem.battery(percent: 12, charging: false).tint == .red)
        #expect(DeviceStatusItem.battery(percent: 50, charging: false).tint == .secondary)

        phone.isViaTailscale = true
        #expect(phone.statusItems.first == .connection(viaTailscale: true))

        // A tablet on Wi-Fi reports Wi-Fi as its network; it's said once.
        let tablet = DeviceViewModel.mockConnectedTablet()
        #expect(DeviceStatusItem.summary(tablet.statusItems) == "Wi-Fi · 47%")

        let away = DeviceViewModel.mockOfflinePhone()
        #expect(away.statusItems == [.lastSeen(away.lastSeen!)])
        away.lastSeen = nil
        #expect(away.statusItems == [.note("Not nearby")])

        let nearby = DeviceViewModel.mockAvailablePhone()
        #expect(nearby.statusItems == [.note("Ready to pair")])
        nearby.isAwaitingPairing = true
        #expect(nearby.statusItems == [.note("Waiting for phone…")])
    }

    @Test func keepsWhereTheWindowPointsInOnePlace() {
        let model = PairfoilAppModel.mock()
        #expect(model.route == .device("mock_phone"))

        model.show(.files, of: "mock_phone")
        #expect(model.route == .section("mock_phone", .files))
        // Choosing the device it's already on keeps the section.
        model.selectedDeviceId = "mock_phone"
        #expect(model.route == .section("mock_phone", .files))

        // Choosing another device, as the popover's switcher does, shows
        // its overview.
        model.selectedDeviceId = "mock_tablet"
        #expect(model.route == .device("mock_tablet"))
        #expect(model.primaryDevice?.id == "mock_tablet")

        model.show(.overview, of: "mock_phone")
        #expect(model.route == .device("mock_phone"))
    }

    @Test func remembersWhereTheWindowPointsAcrossLaunches() throws {
        let suite = "UIStateTests.route.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }

        let first = PairfoilAppModel.mock()
        first.routeStore = store
        first.show(.messages, of: "mock_phone")
        #expect(SidebarItem(storedValue: try #require(store.string(forKey: PairfoilAppModel.routeKey)))
                == .section("mock_phone", .messages))

        // Next launch: the phone is paired but not connected yet, so the
        // window shows it, and goes on to Messages once it connects.
        let next = PairfoilAppModel.mock()
        next.routeStore = store
        next.restoreSavedRoute()
        next.settleRoute(connectedIds: [])
        #expect(next.route == .device("mock_phone"))
        next.settleRoute(connectedIds: ["mock_phone"])
        #expect(next.route == .section("mock_phone", .messages))

        // A phone that drops and comes back returns to its section too,
        // and nothing saved changes while it's away.
        next.settleRoute(connectedIds: [])
        #expect(next.route == .device("mock_phone"))
        #expect(store.string(forKey: PairfoilAppModel.routeKey) == "messages:mock_phone")
        next.settleRoute(connectedIds: ["mock_phone"])
        #expect(next.route == .section("mock_phone", .messages))

        // Choosing elsewhere while it's away ends the wait.
        next.settleRoute(connectedIds: [])
        next.selectedDeviceId = "mock_tablet"
        next.settleRoute(connectedIds: ["mock_phone", "mock_tablet"])
        #expect(next.route == .device("mock_tablet"))
    }

    @Test func fallsBackWhenTheSavedDeviceIsGone() throws {
        let suite = "UIStateTests.route.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        store.set("files:unpaired_phone", forKey: PairfoilAppModel.routeKey)

        let model = PairfoilAppModel.mock()
        model.route = nil
        model.routeStore = store
        model.restoreSavedRoute()
        model.settleRoute(connectedIds: ["mock_phone", "mock_tablet"])
        #expect(model.route == .device("mock_phone"))

        #expect(SidebarItem(storedValue: "nonsense") == nil)
        #expect(SidebarItem(storedValue: "settings:mock_phone") == nil)
        #expect(SidebarItem(storedValue: "overview:a:b") == .device("a:b"))
    }

    @Test func keepsTheRunningTransferApartFromTheList() {
        let phone = DeviceViewModel(id: "p", name: "Phone")
        #expect(phone.activeTransferCount == 0)
        #expect(phone.activeTransfer == nil)

        var running = TransferItem(deviceId: "p", deviceName: "Phone", filename: "a.jpg", totalBytes: 100,
                                   transferredBytes: 10, direction: .incoming, status: .transferring, progress: 0.1)
        let done = TransferItem(deviceId: "p", deviceName: "Phone", filename: "b.pdf", totalBytes: 100,
                                transferredBytes: 100, direction: .outgoing, status: .completed, progress: 1)
        phone.transfers = [done, running]
        #expect(phone.activeTransferCount == 1)
        #expect(phone.activeTransfer?.filename == "a.jpg")

        running.progress = 0.5
        phone.transfers = [done, running]
        #expect(phone.activeTransfer?.progress == 0.5)

        phone.transfers = [done]
        #expect(phone.activeTransferCount == 0)
        #expect(phone.activeTransfer == nil)
    }
}

/// Waits for `condition` instead of a fixed time, so a busy machine doesn't
/// fail tests whose work hops through the main actor.
@MainActor
func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
}
