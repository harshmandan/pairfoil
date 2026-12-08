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
}
