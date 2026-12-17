//
//  DownloadDestinationTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct DownloadDestinationTests {
    @Test func aPhonesDestinationIsWorkedOutWithoutMakingIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "DownloadDestinationTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let trust = TrustStore(defaults: defaults)
        var device = PairedDevice(deviceId: "phone", deviceName: "Pixel", deviceType: .phone, certificateFingerprint: "AA")
        device.savesInDeviceFolder = true
        trust.add(device: device)
        let folders = DownloadFolder(defaults: defaults, trustStore: trust)

        #expect(folders.destination(for: "other", deviceName: "Tab") == .init(folder: folders.downloads, unavailable: nil))
        folders.choose(root, for: "phone")
        let named = folders.destination(for: "phone", deviceName: "Pixel").folder
        #expect(named.lastPathComponent == "Pixel")
        #expect(named.deletingLastPathComponent().resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path)
        #expect(!FileManager.default.fileExists(atPath: named.path))
        // Saving goes to the same place, and makes it.
        #expect(folders.folderForReceivedFile(deviceId: "phone", deviceName: "Pixel") == named)
        #expect(FileManager.default.fileExists(atPath: named.path))

        // Its own folder gone: the one for all phones, saying which is missing.
        try FileManager.default.removeItem(at: root)
        let without = folders.destination(for: "phone", deviceName: "Pixel")
        #expect(without.folder.deletingLastPathComponent().path == folders.downloads.path)
        #expect(without.unavailable?.lastPathComponent == root.lastPathComponent)
    }
}
