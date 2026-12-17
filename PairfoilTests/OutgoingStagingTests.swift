//
//  OutgoingStagingTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

struct OutgoingStagingTests {
    @Test func oldStagedCopiesAreCleared() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pairfoil-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = OutgoingStaging.newFolder(in: root), new = OutgoingStaging.newFolder(in: root)
        for url in [old, new] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -2 * 24 * 3600)], ofItemAtPath: old.path)
        OutgoingStaging.removeOld(in: root)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [new.lastPathComponent])
    }
}
