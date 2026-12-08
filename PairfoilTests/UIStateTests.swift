//
//  UIStateTests.swift
//  PairfoilTests
//
//  State the views read, kept in the view models so the views that show it
//  redraw only when it changes.
//

import Foundation
import AppKit
import Testing
@testable import Pairfoil

@MainActor
struct UIStateTests {
    @Test func countsWhatsWaitingAcrossConnectedPhones() throws {
        let model = PairfoilAppModel.mock()
        let phone = try #require(model.connectedDevices.first { $0.id == "mock_phone" })
        let expected = phone.notifications.count + phone.unreadMessageCount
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
        try await Task.sleep(for: .milliseconds(400))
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
        try await Task.sleep(for: .milliseconds(200))
        #expect(settings.pairedDevices.map(\.deviceId) == [id])

        store.remove(deviceId: id, reason: "test")
        try await Task.sleep(for: .milliseconds(200))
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
