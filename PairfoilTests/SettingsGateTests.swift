//
//  SettingsGateTests.swift
//  PairfoilTests
//
//  Each setting really stops what it says it stops.
//

import AppKit
import Foundation
import Testing
@testable import Pairfoil

@MainActor
@Suite struct SettingsGateTests {
    // MARK: - Phone drive

    @Test func theDriveFollowsShowPhonesInFinderAndEachPhonesPhoneFilesSwitch() {
        let all: Set<String> = ["a", "b", "c"]
        #expect(PhoneFilesController.wantedMounts(isEnabled: true, connected: all, paired: all, ejected: [], filesOff: []) == all)
        #expect(PhoneFilesController.wantedMounts(isEnabled: false, connected: all, paired: all, ejected: [], filesOff: []).isEmpty)
        // Phone Files off: no drive, whichever way it would reach the phone.
        #expect(PhoneFilesController.wantedMounts(isEnabled: true, connected: all, paired: all, ejected: ["c"], filesOff: ["b"]) == ["a"])
        // Not paired, no drive.
        #expect(PhoneFilesController.wantedMounts(isEnabled: true, connected: all, paired: ["a"], ejected: [], filesOff: []) == ["a"])
    }

    @Test func showInFinderOffTakesAwayOnlyThatPhonesDrive() {
        let all: Set<String> = ["a", "b"]
        // Phone Files stays on for "b", so its photos still load; it just
        // gets no drive.
        #expect(PhoneFilesController.wantedMounts(isEnabled: true, connected: all, paired: all, ejected: [], filesOff: [],
                                                  notInFinder: ["b"]) == ["a"])
    }

    private func phone(_ change: (inout PairedDevice) -> Void = { _ in }) -> PairedDevice {
        var device = PairedDevice(deviceId: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", deviceName: "Pixel 9 Pro",
                                  deviceType: .phone, certificateFingerprint: "")
        change(&device)
        return device
    }

    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "SettingsGateTests-\(UUID().uuidString)")!
    }

    // MARK: - Clipboard

    @Test func passwordManagerCopiesGoOnlyToPhonesSetToIncludeThem() {
        #expect(ClipboardPlugin.sendsAutomatically(isPrivate: false, to: phone()))
        #expect(!ClipboardPlugin.sendsAutomatically(isPrivate: true, to: phone()))
        #expect(ClipboardPlugin.sendsAutomatically(isPrivate: true, to: phone { $0.sendsPasswordManagerCopies = true }))
        // Sending off, or the plugin off, sends nothing either way.
        #expect(!ClipboardPlugin.sendsAutomatically(isPrivate: false, to: phone { $0.sendsClipboardAutomatically = false }))
        #expect(!ClipboardPlugin.sendsAutomatically(isPrivate: true, to: phone {
            $0.sendsPasswordManagerCopies = true
            $0[plugin: .clipboard] = false
        }))
        #expect(!ClipboardPlugin.sendsAutomatically(isPrivate: false, to: nil))
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        #expect(ClipboardPlugin.connectPacket(content: "hunter2", types: [.string, concealed], timestamp: 1) == nil)
        #expect(ClipboardPlugin.connectPacket(content: "hunter2", types: [.string, concealed], timestamp: 1,
                                              includesPrivate: true) != nil)
    }

    @Test func clipboardHistoryOffKeepsNothing() {
        let store = TrustStore(defaults: freshDefaults())
        let device = phone()
        store.add(device: device)
        let plugin = ClipboardPlugin(defaults: freshDefaults(), trustStore: store)
        plugin.remember("first", from: device.deviceId)
        #expect(plugin.received[device.deviceId] == ["first"])
        store.updateSetting(deviceId: device.deviceId, \.keepsClipboardHistory, to: false)
        plugin.remember("second", from: device.deviceId)
        #expect(plugin.received[device.deviceId] == ["first"])
        plugin.clearHistory(of: device.deviceId)
        #expect(plugin.received[device.deviceId] == nil)
    }

    @Test func clipboardOptionsSurviveSavingAndOlderPairingsGetTheDefaults() throws {
        let saved = phone {
            $0.sendsPasswordManagerCopies = true
            $0.keepsClipboardHistory = false
            $0.opensLinksAutomatically = false
            $0.savesInDeviceFolder = true
        }
        let read = try JSONDecoder().decode(PairedDevice.self, from: JSONEncoder().encode(saved))
        #expect(read.sendsPasswordManagerCopies && !read.keepsClipboardHistory && !read.opensLinksAutomatically && read.savesInDeviceFolder)
        let old = #"{"deviceId":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","deviceName":"Old","deviceType":"phone","certificateFingerprint":""}"#
        let older = try JSONDecoder().decode(PairedDevice.self, from: Data(old.utf8))
        #expect(!older.sendsPasswordManagerCopies && older.keepsClipboardHistory && older.opensLinksAutomatically && !older.savesInDeviceFolder)
    }

    // MARK: - Share

    @Test func linksOpenOnlyWhenThePhoneIsSetToOpenThem() throws {
        let link = try #require(URL(string: "https://example.com"))
        #expect(SharePlugin.opensAutomatically(link, from: phone()))
        #expect(!SharePlugin.opensAutomatically(link, from: phone { $0.opensLinksAutomatically = false }))
        #expect(!SharePlugin.opensAutomatically(try #require(URL(string: "file:///etc/hosts")), from: phone()))
    }

    @Test func eachPhoneCanHaveItsOwnReceivedFolderAndASubfolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SettingsGateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = DownloadFolder(defaults: freshDefaults())
        #expect(folders.chosen(for: "phone") == nil)
        folders.choose(root, for: "phone")
        #expect(folders.chosen(for: "phone")?.standardizedFileURL.path == root.standardizedFileURL.path)
        #expect(folders.chosen(for: "tablet") == nil)
        // A phone's folder that's gone falls back to the shared one.
        let shared = URL(fileURLWithPath: "/tmp/shared", isDirectory: true)
        #expect(DownloadFolder.resolve(chosen: root, downloads: shared).folder == root)
        #expect(DownloadFolder.resolve(chosen: root.appendingPathComponent("gone"), downloads: shared).folder == shared)
        #expect(DownloadFolder.receivedFolder(base: root, deviceName: nil) == root)
        #expect(DownloadFolder.receivedFolder(base: root, deviceName: "Pixel/9").lastPathComponent == "Pixel-9")
        folders.useSharedFolder(for: "phone")
        #expect(folders.chosen(for: "phone") == nil)
    }

    // MARK: - Network

    @Test func aSavedAddressCanBeRemoved() {
        let defaults = freshDefaults()
        let discovery = UDPDiscoveryService(defaults: defaults)
        discovery.addKnownTarget(ip: "10.0.0.5")
        discovery.addKnownTarget(ip: "10.0.0.6")
        discovery.removeKnownTarget(ip: "10.0.0.5")
        #expect(UDPDiscoveryService.savedAddresses(in: defaults) == ["10.0.0.6"])
        discovery.removeKnownTarget(ip: "10.0.0.6")
        #expect(UDPDiscoveryService.savedAddresses(in: defaults).isEmpty)
    }

    private static let owners = "pairfoil_host_owners", lastPeer = "pairfoil_last_peer_ip"

    @Test func unpairingForgetsThePhonesAddressesButNotSavedOnes() {
        let defaults = freshDefaults()
        defaults.set(["10.0.0.5": "gone", "10.0.0.6": "gone", "10.0.0.7": "kept"], forKey: Self.owners)
        defaults.set("10.0.0.5", forKey: Self.lastPeer)
        let discovery = UDPDiscoveryService(defaults: defaults)
        discovery.addKnownTarget(ip: "10.0.0.6")
        discovery.forgetHosts(of: "gone")
        #expect(defaults.dictionary(forKey: Self.owners) as? [String: String] == ["10.0.0.7": "kept"])
        #expect(defaults.string(forKey: Self.lastPeer) == nil)
        #expect(UDPDiscoveryService.savedAddresses(in: defaults) == ["10.0.0.6"])
    }

    /// Older versions kept the address of every phone heard.
    @Test func launchDropsAddressesOfPhonesNeverPaired() {
        let defaults = freshDefaults()
        defaults.set(["10.0.0.5": "stranger", "10.0.0.7": "kept"], forKey: Self.owners)
        defaults.set("10.0.0.5", forKey: Self.lastPeer)
        UDPDiscoveryService(defaults: defaults).forgetHosts(exceptOf: ["kept"])
        #expect(defaults.dictionary(forKey: Self.owners) as? [String: String] == ["10.0.0.7": "kept"])
        #expect(defaults.string(forKey: Self.lastPeer) == nil)

        defaults.set("10.0.0.7", forKey: Self.lastPeer)
        UDPDiscoveryService(defaults: defaults).forgetHosts(exceptOf: ["kept"])
        #expect(defaults.string(forKey: Self.lastPeer) == "10.0.0.7")
    }

    @Test func tailscaleIsntRunWithItsSettingOff() {
        if case .running = TailscaleDiscovery.currentStatus(isEnabled: false) {
            Issue.record("the CLI was run")
        }
    }

    // MARK: - Restore Defaults

    @Test func restoringATabPutsBackOnlyItsSettings() {
        let defaults = freshDefaults()
        defaults.set(true, forKey: AwayLock.settingKey)
        defaults.set(false, forKey: CallMediaPauser.resumesKey)
        defaults.set("/System/Library/Sounds/Glass.aiff", forKey: MacRinger.soundKey)
        defaults.set(true, forKey: OneTimeCode.autoCopyKey)
        defaults.set("Pairfoil Mac", forKey: DeviceIdentity.deviceNameKey)
        SettingsReset.restore(.general, defaults: defaults)
        #expect(defaults.object(forKey: AwayLock.settingKey) == nil)
        #expect(defaults.object(forKey: CallMediaPauser.resumesKey) == nil)
        #expect(defaults.object(forKey: MacRinger.soundKey) == nil)
        // Another tab's setting, and this Mac's name, stay.
        #expect(defaults.bool(forKey: OneTimeCode.autoCopyKey))
        #expect(defaults.string(forKey: DeviceIdentity.deviceNameKey) == "Pairfoil Mac")
    }

    @Test func restoringAPhoneKeepsItsPairingAndCommands() {
        let defaults = freshDefaults()
        let store = TrustStore(defaults: freshDefaults())
        let device = phone {
            $0[plugin: .lockdevice] = false
            $0.sendsPasswordManagerCopies = true
            $0.opensLinksAutomatically = false
        }
        store.add(device: device)
        let id = device.deviceId
        defaults.set(["pairfoil:sleep": true], forKey: BuiltInCommandSettings.key(for: id))
        defaults.set(Data("[]".utf8), forKey: RunCommandPlugin.commandsKey(for: id))
        SettingsReset.restore(deviceId: id, trustStore: store, defaults: defaults)
        let restored = store.pairedDevice(for: id)
        #expect(restored?.isPluginEnabled(.lockdevice) == true)
        #expect(restored?.sendsPasswordManagerCopies == false)
        #expect(restored?.opensLinksAutomatically == true)
        #expect(restored?.deviceName == device.deviceName)
        #expect(restored?.certificateFingerprint == device.certificateFingerprint)
        #expect(defaults.object(forKey: BuiltInCommandSettings.key(for: id)) == nil)
        #expect(defaults.data(forKey: RunCommandPlugin.commandsKey(for: id)) != nil)
    }

    /// Every setting stored under a phone's own key, found in the app's
    /// source, is either put back by Restore Defaults or listed as kept. A
    /// new one fails here until it's in one of the lists.
    @Test func everySettingStoredForAPhoneIsRestoredOrKeptOnPurpose() throws {
        let reset = SettingsReset.deviceKeys(for: "ID"), kept = SettingsReset.keptDeviceKeys(for: "ID")
        #expect(Set(reset).isDisjoint(with: kept))

        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Pairfoil", isDirectory: true)
        let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
        let key = /"(pairfoil_\w*_)\\\((?:deviceId|device\.id|device\.deviceId|id)\)"/
        var found = Set<String>()
        for case let url as URL in files where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            for match in source.matches(of: key) { found.insert("\(match.1)ID") }
        }
        #expect(found.contains("pairfoil_files_finder_ID")) // else this found nothing
        #expect(found == Set(reset + kept))
    }

    @Test func restoringAPhoneRemovesItsSettingsAndLeavesTheRest() {
        let defaults = freshDefaults()
        let store = TrustStore(defaults: freshDefaults())
        let device = phone()
        store.add(device: device)
        let id = device.deviceId
        let reset = SettingsReset.deviceKeys(for: id), kept = SettingsReset.keptDeviceKeys(for: id)
        for key in reset + kept { defaults.set("x", forKey: key) }
        defaults.set("x", forKey: "pairfoil_files_finder_another")
        SettingsReset.restore(deviceId: id, trustStore: store, defaults: defaults)
        #expect(reset.filter { defaults.object(forKey: $0) != nil } == [])
        #expect(kept.filter { defaults.object(forKey: $0) == nil } == [])
        #expect(defaults.object(forKey: "pairfoil_files_finder_another") != nil)
    }
}
