//
//  DeviceForgettingTests.swift
//  PairfoilTests
//
//  Unpairing a device forgets everything stored for it, whichever way the
//  pairing ended, and nothing stored for any other device. Everything runs
//  against a temporary folder and defaults of its own, never the real ones.
//

import Foundation
import Testing
@testable import Pairfoil

/// A daemon with its own trust store and storage, and what each test puts
/// in it for a device.
@MainActor
final class ForgettingFixture {
    let root: URL
    let suite: String
    let defaults: UserDefaults
    let storage: DeviceStorage
    let trustStore: TrustStore
    let service: PairfoilService

    /// `before` runs on the defaults before the daemon reads them.
    init(before: (UserDefaults) -> Void = { _ in }) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilForgetting-\(UUID().uuidString)", isDirectory: true)
        suite = "PairfoilTests.Forgetting.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        storage = DeviceStorage(
            defaults: defaults,
            applicationSupport: root.appendingPathComponent("Application Support/Pairfoil", isDirectory: true),
            caches: root.appendingPathComponent("Caches", isDirectory: true),
            temporary: root.appendingPathComponent("tmp", isDirectory: true)
        )
        before(defaults)
        trustStore = TrustStore(defaults: defaults)
        service = PairfoilService(storage: storage, trustStore: trustStore)
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    func pair(_ deviceId: String, fingerprint: String = "AA:BB") {
        trustStore.add(device: PairedDevice(deviceId: deviceId, deviceName: "Phone \(deviceId.prefix(4))",
                                            deviceType: .phone, certificateFingerprint: fingerprint))
    }

    /// Writes a file, making its folder.
    func file(_ url: URL, _ text: String = "x") throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Every file and setting kept for `deviceId`, as the app would leave them.
    func storeData(for deviceId: String) throws -> [URL] {
        let folder = DeviceStorage.folderName(for: deviceId)
        defaults.set("adb", forKey: "pairfoil_files_method_\(deviceId)")
        defaults.set("192.168.1.9:5555", forKey: "pairfoil_files_adb_\(deviceId)")
        defaults.set("SHA256:pinned", forKey: SFTPTransport.hostKeyDefaultsKey(deviceId))
        defaults.set(["charge": 50, "charging": false], forKey: BatteryPlugin.key(deviceId))
        service.udpDiscovery.noteHost("host-of-\(folder)", belongsTo: deviceId)
        service.smsPlugin.readState.markRead(deviceId: deviceId, threadId: 7, messages: [
            SMSMessage(body: "hi", addresses: ["+15550001111"], date: Date(), type: 1, threadId: 7, read: false),
        ])
        let files = [
            storage.contactsRoot.appendingPathComponent("\(folder)/index.json"),
            storage.contactsRoot.appendingPathComponent("\(folder)/1.vcf"),
            storage.attachmentsRoot.appendingPathComponent("\(folder)/photo.jpg"),
            storage.notificationImagesRoot.appendingPathComponent("\(folder)/abc.png"),
            storage.appGlyphsRoot.appendingPathComponent("\(folder).plist"),
            storage.recentPhotosRoot.appendingPathComponent("\(folder)/Thumbnails/abc.jpg"),
            storage.recentPhotosRoot.appendingPathComponent("\(folder)/Files/abc/PXL_1.jpg"),
            storage.rcsChatsRoot.appendingPathComponent("\(folder).json"),
            storage.finderMetadataRoot.appendingPathComponent("\(folder)/DCIM/.DS_Store"),
            storage.driveStaging(for: deviceId).appendingPathComponent("upload"),
        ]
        for url in files { try file(url) }
        return files
    }

    /// Texts from `deviceId`, as the phone sends them; they land after the
    /// plugin's batching window.
    func receiveTexts(from deviceId: String) {
        let packet = NetworkPacket(type: PacketType.smsMessages, body: ["messages": [[
            "_id": 9, "thread_id": 3, "date": 1_700_000_000_000, "type": 1, "read": 0,
            "body": "secret", "addresses": [["address": "+15550001111"]],
        ]]])
        service.smsPlugin.handleBatchMessages(packet: packet, deviceId: deviceId)
    }

    func hasNoData(for deviceId: String, files: [URL]) -> Bool {
        let keys = ["pairfoil_files_method_", "pairfoil_files_adb_", "pairfoil_files_hostkey_", "pairfoil_battery_"]
        return keys.allSatisfy { defaults.object(forKey: $0 + deviceId) == nil }
            && files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }
            && service.smsPlugin.readState.watermarks(for: deviceId).isEmpty
            && service.smsPlugin.conversations[deviceId] == nil
            && service.clipboardPlugin.received[deviceId] == nil
            && !((defaults.dictionary(forKey: "pairfoil_host_owners") as? [String: String]) ?? [:]).values.contains(deviceId)
            && !(defaults.string(forKey: SIMNames.key) ?? "").contains(deviceId)
            && !(defaults.string(forKey: PairfoilService.foldedDevicesKey) ?? "").contains(deviceId)
    }

    func hasAllData(for deviceId: String, files: [URL]) -> Bool {
        let keys = ["pairfoil_files_method_", "pairfoil_files_adb_", "pairfoil_files_hostkey_", "pairfoil_battery_"]
        return keys.allSatisfy { defaults.object(forKey: $0 + deviceId) != nil }
            && files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
            && !service.smsPlugin.readState.watermarks(for: deviceId).isEmpty
            && service.smsPlugin.conversations[deviceId] != nil
            && service.clipboardPlugin.received[deviceId] != nil
            && ((defaults.dictionary(forKey: "pairfoil_host_owners") as? [String: String]) ?? [:]).values.contains(deviceId)
            && (defaults.string(forKey: SIMNames.key) ?? "").contains(deviceId)
            && (defaults.string(forKey: PairfoilService.foldedDevicesKey) ?? "").contains(deviceId)
    }

    /// Settings that list several devices, and the clipboard history the
    /// clipboard plugin reads at launch.
    static func storeSharedValues(for deviceIds: [String], in defaults: UserDefaults) {
        let names = Dictionary(uniqueKeysWithValues: deviceIds.map { ("\($0)/1", "Work \($0.prefix(4))") })
        defaults.set(String(decoding: try! JSONEncoder().encode(names), as: UTF8.self), forKey: SIMNames.key)
        defaults.set(deviceIds.joined(separator: ","), forKey: PairfoilService.foldedDevicesKey)
        defaults.set(Dictionary(uniqueKeysWithValues: deviceIds.map { ($0, ["copied on \($0.prefix(4))"]) }),
                     forKey: "pairfoil_received_clipboard")
    }
}

/// Polls until `condition` holds, for at most 10 s.
@MainActor
func eventually(_ condition: () -> Bool) async throws -> Bool {
    for _ in 0..<200 {
        if condition() { return true }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    return condition()
}

@MainActor
@Suite(.serialized)
struct DeviceForgettingTests {
    private let gone = "forgotten_phone_0000000000000001"
    private let kept = "kept_phone_000000000000000000002"

    @Test func removingADeviceFromTheTrustStoreForgetsOnlyThatDevice() async throws {
        let (gone, kept) = (gone, kept)
        let fixture = try ForgettingFixture { ForgettingFixture.storeSharedValues(for: [gone, kept], in: $0) }
        defer { fixture.cleanUp() }
        fixture.pair(gone)
        fixture.pair(kept)
        let goneFiles = try fixture.storeData(for: gone)
        let keptFiles = try fixture.storeData(for: kept)
        fixture.receiveTexts(from: gone)
        fixture.receiveTexts(from: kept)
        #expect(try await eventually { fixture.hasAllData(for: gone, files: goneFiles) })
        #expect(fixture.hasAllData(for: kept, files: keptFiles))

        // As Settings' Unpair does once the connection has said goodbye.
        fixture.trustStore.remove(deviceId: gone, reason: "unit test")

        #expect(try await eventually { fixture.hasNoData(for: gone, files: goneFiles) })
        #expect(fixture.hasAllData(for: kept, files: keptFiles))
        #expect(!fixture.trustStore.isTrusted(deviceId: gone))
        #expect(fixture.trustStore.isTrusted(deviceId: kept))

        // Texts parsed before the unpairing and landing after it stay out.
        fixture.receiveTexts(from: gone)
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(fixture.service.smsPlugin.conversations[gone] == nil)

        // Forgetting again, as a second removal does, changes nothing.
        fixture.trustStore.remove(deviceId: gone, reason: "unit test, again")
        fixture.service.forgetDevice(gone)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(fixture.hasNoData(for: gone, files: goneFiles))
        #expect(fixture.hasAllData(for: kept, files: keptFiles))

        // Pairing again starts from nothing, and is kept from then on.
        fixture.pair(gone)
        #expect(fixture.service.smsPlugin.readState.watermarks(for: gone).isEmpty)
        fixture.receiveTexts(from: gone)
        #expect(try await eventually { fixture.service.smsPlugin.conversations[gone] != nil })
    }

    /// Attachments and notification pictures from before they were kept per
    /// device can't be told apart, so they go; per-device folders stay.
    @Test func dropsCachesThatSayNothingOfTheirDevice() async throws {
        let fixture = try ForgettingFixture()
        defer { fixture.cleanUp() }
        let loose = fixture.storage.attachmentsRoot.appendingPathComponent("old.jpg")
        let sorted = fixture.storage.attachmentsRoot.appendingPathComponent("\(kept)/new.jpg")
        try fixture.file(loose)
        try fixture.file(sorted)
        SMSPlugin.removeUnsortedAttachments(in: fixture.storage.attachmentsRoot)
        #expect(!FileManager.default.fileExists(atPath: loose.path))
        #expect(FileManager.default.fileExists(atPath: sorted.path))

        let images = fixture.root.appendingPathComponent("images", isDirectory: true)
        let loosePicture = images.appendingPathComponent("0123.png")
        let sortedPicture = images.appendingPathComponent("\(kept)/4567.png")
        try fixture.file(loosePicture)
        try fixture.file(sortedPicture)
        _ = NotificationImages(directory: images)
        #expect(try await eventually { !FileManager.default.fileExists(atPath: loosePicture.path) })
        #expect(FileManager.default.fileExists(atPath: sortedPicture.path))
    }

    @Test func recognisesEveryBannerFromTheDevice() {
        let other = kept
        let fromDevice: [(String, [AnyHashable: Any])] = [
            (NotificationPlugin.identifier(deviceId: gone, id: "0|com.whatsapp|1"), [:]),
            ("pairfoil-telephony-\(gone)-missedCall", [:]),
            ("kde_pair_\(gone)", [:]),
            ("kde_mismatch_\(gone)", [:]),
            (UUID().uuidString, ["deviceId": gone]),
        ]
        for (identifier, userInfo) in fromDevice {
            #expect(PairfoilService.isBanner(identifier, userInfo: userInfo, from: gone))
            #expect(!PairfoilService.isBanner(identifier, userInfo: userInfo, from: other))
        }
        #expect(!PairfoilService.isBanner("pairfoil-update-1.4", userInfo: [:], from: gone))
        #expect(!PairfoilService.isBanner(UUID().uuidString, userInfo: ["deviceId": other], from: gone))
    }
}
