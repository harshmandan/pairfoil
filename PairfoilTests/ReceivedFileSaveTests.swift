//
//  ReceivedFileSaveTests.swift
//  PairfoilTests
//
//  A received file is moved into place in the background, after the plugin
//  has returned and its caller has deleted the download.
//

import Foundation
import Testing
@testable import Pairfoil

struct ReceivedFileSaveTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-save-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func survivesItsDownloadBeingDeletedBeforeTheMove() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let download = root.appendingPathComponent("payload")
        try Data("photo".utf8).write(to: download)

        let claimed = try SharePlugin.claim(download)
        // What the service does once handlePayload returns.
        try? FileManager.default.removeItem(at: download)

        let target = root.appendingPathComponent("Received", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let packet = NetworkPacket(type: "kdeconnect.share.request", body: [:])
        let (saved, size) = try await SharePlugin.save(claimed, as: "a.txt", in: target, deviceName: "Pixel", packet: packet).get()
        #expect(try Data(contentsOf: saved) == Data("photo".utf8))
        #expect(size == 5)
        #expect(!FileManager.default.fileExists(atPath: claimed.path))
    }

    @Test func aFailedSaveLeavesNothingBehind() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let download = root.appendingPathComponent("payload")
        try Data("photo".utf8).write(to: download)
        let claimed = try SharePlugin.claim(download)
        let packet = NetworkPacket(type: "kdeconnect.share.request", body: [:])
        let missing = root.appendingPathComponent("gone/away", isDirectory: true)
        let result = await SharePlugin.save(claimed, as: "a.txt", in: missing, deviceName: "Pixel", packet: packet)
        #expect(throws: (any Error).self) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: claimed.path))
    }
}
