//
//  ReceivedNotificationTests.swift
//  PairfoilTests
//
//  "Show in Finder" on a received-file notification finds the files it
//  names, one or a batch, and skips any that have since gone.
//

import Foundation
import Testing
@testable import Pairfoil

struct ReceivedNotificationTests {
    @Test func findsTheSingleFileAndTheBatchFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilReceivedNote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = directory.appendingPathComponent("a.jpg"), b = directory.appendingPathComponent("b.jpg")
        try Data([1]).write(to: a)
        try Data([2]).write(to: b)
        let gone = directory.appendingPathComponent("moved-away.jpg")

        #expect(SharePlugin.receivedFiles(in: ["filePath": a.path]).map(\.lastPathComponent) == ["a.jpg"])
        #expect(SharePlugin.receivedFiles(in: ["filePaths": [a.path, gone.path, b.path]]).map(\.lastPathComponent) == ["a.jpg", "b.jpg"])
        #expect(SharePlugin.receivedFiles(in: ["deviceId": "phone"]).isEmpty)
    }
}
