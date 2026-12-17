//
//  EmptyStateTests.swift
//  PairfoilTests
//
//  What the window, the menu bar and the widgets show as phones come and
//  go: none paired, nearby, pairing, paired, away, and the last one
//  unpaired. Nothing from a phone that's gone may linger.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct EmptyStateTests {
    private static func defaults() throws -> (UserDefaults, String) {
        let name = "EmptyStateTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        return (defaults, name)
    }

    // MARK: - Pause

    @Test func pauseIsOfferedOnlyWithAPairedPhone() {
        #expect(!PairfoilAppModel.mockEmpty().canPause)
        #expect(PairfoilAppModel.mock().canPause)

        // Nearby isn't paired: still nothing to pause.
        let nearbyOnly = PairfoilAppModel.mockEmpty()
        nearbyOnly.availableDevices = [.mockAvailablePhone()]
        #expect(!nearbyOnly.canPause)

        // Away is paired: pausing holds back its banners when it's back.
        let away = PairfoilAppModel.mockEmpty()
        away.offlineDevices = [.mockOfflinePhone()]
        #expect(away.canPause)
    }

    // MARK: - Paired to unpaired

    @Test func unpairingTheLastPhoneLeavesNothingBehind() throws {
        let (defaults, name) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let pause = PairfoilPause(defaults: defaults)

        let model = PairfoilAppModel.mock()
        model.routeStore = defaults
        model.pause = pause
        model.show(.photos, of: "mock_phone")
        pause.pause(for: 3600)
        #expect(model.waitingCount > 0)
        #expect(defaults.string(forKey: PairfoilAppModel.routeKey) == "photos:mock_phone")

        // Unpairing one of several moves the window to another phone, and
        // the pause stays: phones are still paired.
        model.forget(deviceId: "mock_phone")
        #expect(model.route == .device("mock_tablet"))
        #expect(pause.isPaused)
        #expect(model.waitingCount == model.connectedDevices.reduce(0) { $0 + $1.notifications.count + $1.unreadMessageCount })

        model.forget(deviceId: "mock_tablet")
        #expect(model.route == .device("mock_offline"))
        #expect(model.primaryDevice == nil)
        #expect(model.waitingCount == 0)

        // The last one: a nearby phone is still around, but the window
        // goes back to its first-run page rather than that phone's.
        model.forget(deviceId: "mock_offline")
        #expect(!model.hasPairedPhone)
        #expect(model.route == nil)
        #expect(model.selectedDevice == nil)
        #expect(model.waitingCount == 0)
        #expect(!model.canPause)
        #expect(!pause.isPaused, "A pause doesn't outlive the last pairing")
        #expect(defaults.string(forKey: PairfoilAppModel.routeKey) == nil)
    }

    @Test func anUnpairedPhoneThatStaysNearbyIsNotPointedAt() {
        let model = PairfoilAppModel.mock()
        model.show(.messages, of: "mock_phone")

        // Unpaired on the phone: it stays on the network and comes back
        // as nearby under the same ID.
        let phone = model.connectedDevices.first { $0.id == "mock_phone" }!
        model.forget(deviceId: "mock_phone")
        phone.status = .available
        model.availableDevices.append(phone)
        model.devicesChanged()
        #expect(model.route == .device("mock_tablet"))

        // Paired and connected again: no old Messages page reopens.
        model.availableDevices.removeAll { $0.id == "mock_phone" }
        phone.status = .connected
        model.connectedDevices.append(phone)
        model.devicesChanged()
        #expect(model.route == .device("mock_tablet"))
    }

    // MARK: - None to nearby to pairing to paired

    @Test func firstPairingGoesFromEmptyToThePhone() async throws {
        let model = PairfoilAppModel.mockEmpty()
        #expect(!model.hasPairedPhone)
        #expect(model.route == nil)

        let nearby = DeviceViewModel.mockAvailablePhone()
        model.availableDevices = [nearby]
        model.devicesChanged()
        // Not chosen for the user: the first-run page lists it to pair.
        #expect(model.route == nil)
        #expect(!model.canPause)

        nearby.pair()
        #expect(nearby.isAwaitingPairing)

        // The phone accepted.
        nearby.isAwaitingPairing = false
        nearby.status = .connected
        model.availableDevices = []
        model.connectedDevices = [nearby]
        model.devicesChanged()
        #expect(model.hasPairedPhone)
        #expect(model.canPause)
        #expect(model.route == .device("mock_available"))
        #expect(model.primaryDevice?.id == "mock_available")
    }

    // MARK: - Away

    @Test func aPhoneGoingAwayKeepsItsPlaceButNotItsPage() {
        let model = PairfoilAppModel.mockEmpty()
        let phone = DeviceViewModel.mockConnectedPhone()
        model.connectedDevices = [phone]
        model.devicesChanged()
        model.show(.notifications, of: phone.id)
        model.recountWaiting()
        #expect(model.waitingCount > 0)

        model.connectedDevices = []
        phone.status = .offline
        model.offlineDevices = [phone]
        model.devicesChanged()
        model.recountWaiting()
        #expect(model.route == .device(phone.id))
        #expect(model.primaryDevice == nil)
        #expect(model.waitingCount == 0, "Only connected phones count toward the badge")
        #expect(model.canPause)

        // Back: its page returns.
        model.offlineDevices = []
        phone.status = .connected
        model.connectedDevices = [phone]
        model.devicesChanged()
        #expect(model.route == .section(phone.id, .notifications))
    }

    @Test func withOnePhoneAwayTheMenuBarActsOnTheConnectedOne() {
        let model = PairfoilAppModel.mock()
        model.selectedDeviceId = "mock_offline"
        model.devicesChanged()
        #expect(model.route == .device("mock_offline"))
        #expect(model.primaryDevice?.isConnected == true)
    }

    // MARK: - Spinners

    @Test func lookingStopsAfterItsTimeLimit() async throws {
        let model = PairfoilAppModel.mockEmpty()
        model.lookingDuration = .milliseconds(50)
        #expect(!model.isLooking)
        model.lookForPhones()
        #expect(model.isLooking)
        try await waitUntil { !model.isLooking }
        #expect(!model.isLooking)

        // Looking again restarts the limit rather than ending early.
        model.lookingDuration = .milliseconds(300)
        model.showLooking()
        model.showLooking()
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.isLooking)
        try await waitUntil { !model.isLooking }
        #expect(!model.isLooking)
    }

    // MARK: - Widgets

    @Test func widgetsSayWhenNoPhoneIsPaired() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("EmptyStateTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("snapshot.json")
        var reloads = 0
        let bridge = WidgetBridge(snapshotURL: url, reload: { reloads += 1 })
        bridge.startPublishingOnly()

        bridge.publish(nil, hasPairedPhone: true)
        #expect(WidgetShared.read(from: url)?.hasPairedPhone == true)
        // Same empty device, but the last pairing went: written at once.
        bridge.publish(nil, hasPairedPhone: false)
        #expect(reloads == 2)
        #expect(WidgetShared.read(from: url)?.hasPairedPhone == false)

        // A snapshot from before the field existed still reads.
        let old = Data(#"{"version":1,"updated":0}"#.utf8)
        let decoded = try #require(WidgetShared.decode(old))
        #expect(decoded.hasPairedPhone == nil)
    }
}
