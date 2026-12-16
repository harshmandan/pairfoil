//
//  WidgetSnapshotTests.swift
//  PairfoilTests
//
//  The snapshot the desktop widgets read, how often it's rewritten, and that
//  the widget extension ships inside the app.
//

import Foundation
import Testing
@testable import Pairfoil

private typealias Device = WidgetSnapshot.Device

private let pixel = Device(
    id: "pixel", name: "Pixel", symbol: "iphone",
    battery: WidgetSnapshot.Battery(level: 80, isCharging: false),
    unread: WidgetSnapshot.Unread(count: 2, latestSender: "Alex"),
    nowPlaying: WidgetSnapshot.NowPlaying(title: "Song", artist: "Band", player: "Spotify", isPlaying: true)
)

private func with(_ device: Device, _ change: (inout Device) -> Void) -> Device {
    var copy = device
    change(&copy)
    return copy
}

struct WidgetSnapshotCodingTests {
    @Test func aSnapshotSurvivesTheTripThroughJSON() throws {
        let snapshot = WidgetSnapshot(updated: Date(timeIntervalSince1970: 1_800_000_000), device: pixel)
        let data = try WidgetShared.encode(snapshot)
        #expect(WidgetShared.decode(data) == snapshot)

        let empty = WidgetSnapshot(updated: Date(timeIntervalSince1970: 1_800_000_000), device: nil)
        #expect(WidgetShared.decode(try WidgetShared.encode(empty)) == empty)
    }

    @Test func optionalFieldsCanBeMissing() throws {
        let bare = with(pixel) { $0.battery = nil; $0.nowPlaying = nil; $0.unread = .init(count: 0, latestSender: nil) }
        let snapshot = WidgetSnapshot(updated: Date(timeIntervalSince1970: 0), device: bare)
        #expect(WidgetShared.decode(try WidgetShared.encode(snapshot))?.device == bare)
    }

    @Test func aNewerOrBrokenSnapshotIsIgnored() throws {
        var future = WidgetSnapshot(updated: .now, device: pixel)
        future.version = WidgetSnapshot.currentVersion + 1
        #expect(WidgetShared.decode(try WidgetShared.encode(future)) == nil)
        #expect(WidgetShared.decode(Data("not json".utf8)) == nil)
        #expect(WidgetShared.decode(Data("{}".utf8)) == nil)
    }

    @Test func readingAMissingFileGivesNothing() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(WidgetShared.read(from: url) == nil)
    }

    @Test func theFileIsWhereTheEntitlementLetsTheWidgetRead() {
        // PairfoilWidgets.entitlements allows "/Library/Application Support/Pairfoil/Widgets/".
        let home = WidgetShared.realHomeDirectory.path
        #expect(WidgetShared.snapshotURL.path == home + "/Library/Application Support/Pairfoil/Widgets/snapshot.json")
    }

    @Test func commandsHaveDistinctNotificationNames() {
        let names = Set(WidgetShared.Command.allCases.map(\.notificationName))
        #expect(names.count == WidgetShared.Command.allCases.count)
    }
}

struct WidgetReloadThrottleTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    @Test func theFirstSnapshotGoesOutAtOnce() {
        let throttle = WidgetReloadThrottle()
        #expect(throttle.decide(published: nil, new: pixel, now: start) == .now)
        #expect(throttle.decide(published: nil, new: nil, now: start) == .now)
    }

    @Test func nothingChangedIsSkipped() {
        let throttle = WidgetReloadThrottle(lastReload: start)
        #expect(throttle.decide(published: .some(pixel), new: pixel, now: start + 1) == .skip)
        #expect(throttle.decide(published: .some(nil), new: nil, now: start + 1) == .skip)
    }

    @Test func batteryOnlyWaitsUntilThirtySecondsHavePassed() {
        let throttle = WidgetReloadThrottle(lastReload: start)
        let lower = with(pixel) { $0.battery?.level = 79 }
        #expect(throttle.decide(published: .some(pixel), new: lower, now: start + 10) == .after(20))
        #expect(throttle.decide(published: .some(pixel), new: lower, now: start + 30) == .now)
        let charging = with(pixel) { $0.battery?.isCharging = true }
        #expect(throttle.decide(published: .some(pixel), new: charging, now: start + 5) == .after(25))
    }

    @Test func textsTracksAndThePhoneComingOrGoingGoOutAtOnce() {
        let throttle = WidgetReloadThrottle(lastReload: start)
        let now = start + 1
        let newText = with(pixel) { $0.unread = .init(count: 3, latestSender: "Sam") }
        let paused = with(pixel) { $0.nowPlaying?.isPlaying = false }
        let stopped = with(pixel) { $0.nowPlaying = nil }
        let renamed = with(pixel) { $0.name = "Work Pixel" }
        #expect(throttle.decide(published: .some(pixel), new: newText, now: now) == .now)
        #expect(throttle.decide(published: .some(pixel), new: paused, now: now) == .now)
        #expect(throttle.decide(published: .some(pixel), new: stopped, now: now) == .now)
        #expect(throttle.decide(published: .some(pixel), new: renamed, now: now) == .now)
        #expect(throttle.decide(published: .some(pixel), new: nil, now: now) == .now)
        #expect(throttle.decide(published: .some(nil), new: pixel, now: now) == .now)
        // A text along with a battery change still goes at once.
        let both = with(newText) { $0.battery?.level = 10 }
        #expect(throttle.decide(published: .some(pixel), new: both, now: now) == .now)
    }
}

@MainActor
struct WidgetBridgeTests {
    final class Clock { var now = Date(timeIntervalSince1970: 1_000) }

    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("WidgetBridgeTests-\(UUID().uuidString)", isDirectory: true)
    private var url: URL { folder.appendingPathComponent("Widgets/snapshot.json") }

    @Test func writesAtOnceThenHoldsBackBatteryOnlyChanges() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = Clock()
        var reloads = 0
        let bridge = WidgetBridge(snapshotURL: url, now: { clock.now }, reload: { reloads += 1 })

        bridge.publish(pixel)
        #expect(reloads == 0, "Nothing is written before the bridge starts")
        #expect(WidgetShared.read(from: url) == nil)

        bridge.startPublishingOnly()
        bridge.publish(pixel)
        #expect(reloads == 1)
        #expect(WidgetShared.read(from: url)?.device == pixel)
        #expect(WidgetShared.read(from: url)?.updated == clock.now)

        clock.now += 10
        bridge.publish(pixel)
        #expect(reloads == 1)

        let lower = with(pixel) { $0.battery?.level = 79 }
        bridge.publish(lower)
        #expect(reloads == 1, "A battery change within 30 seconds waits")
        #expect(WidgetShared.read(from: url)?.device?.battery?.level == 80)

        clock.now += 1
        let newText = with(lower) { $0.unread = .init(count: 3, latestSender: "Sam") }
        bridge.publish(newText)
        #expect(reloads == 2, "A new text goes out at once, with the waiting battery change")
        #expect(WidgetShared.read(from: url)?.device == newText)

        clock.now += 1
        bridge.publish(nil)
        #expect(reloads == 3)
        let written = try #require(WidgetShared.read(from: url))
        #expect(written.device == nil)
    }

    @Test func aDeviceBecomesASnapshotWithoutMessageText() throws {
        let phone = DeviceViewModel.mockConnectedPhone()
        phone.currentMediaPlayer = "Spotify"
        let device = WidgetSnapshot.Device(phone)
        #expect(device.id == "mock_phone")
        #expect(device.name == "Pixel 9 Pro")
        #expect(device.battery == WidgetSnapshot.Battery(level: 82, isCharging: true))
        #expect(device.unread.count == phone.unreadMessageCount)
        #expect(device.unread.count > 0)
        #expect(device.unread.latestSender == "NORTHWIND")
        #expect(device.nowPlaying == WidgetSnapshot.NowPlaying(title: "Midnight City", artist: "M83", player: "Spotify", isPlaying: true))

        // Only names and counts leave the app: no message bodies.
        let json = String(decoding: try WidgetShared.encode(WidgetSnapshot(updated: .now, device: device)), as: UTF8.self)
        #expect(!json.contains("Are we still on"))
        #expect(!json.contains("739104"))

        phone.nowPlayingTitle = "  "
        phone.batteryPercent = nil
        let quiet = WidgetSnapshot.Device(phone)
        #expect(quiet.nowPlaying == nil)
        #expect(quiet.battery == nil)
    }
}

struct WidgetEmbeddingTests {
    /// The test host is the built Pairfoil.app; the widget must be inside it
    /// for macOS to offer it.
    @Test func theAppEmbedsTheWidgetExtension() throws {
        let plugIns = try #require(Bundle.main.builtInPlugInsURL)
        let appex = plugIns.appendingPathComponent("PairfoilWidgets.appex")
        let bundle = try #require(Bundle(url: appex))
        #expect(bundle.bundleIdentifier == "com.harshmandan.Pairfoil.Widgets")
        let ext = bundle.object(forInfoDictionaryKey: "NSExtension") as? [String: Any]
        #expect(ext?["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension")
    }
}
