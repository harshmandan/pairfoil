//
//  IncomingBatchTests.swift
//  PairfoilTests
//
//  The figures shown for several files shared at once: which file of how
//  many, and how many bytes of the whole.
//

import Foundation
import Testing
@testable import Pairfoil

struct IncomingBatchTests {
    @Test func aSingleFileIsNoBatch() {
        #expect(IncomingBatch.announced(numberOfFiles: 1, totalPayloadSize: 500) == nil)
        #expect(IncomingBatch.announced(numberOfFiles: nil, totalPayloadSize: 500) == nil)
        #expect(IncomingBatch.announced(numberOfFiles: 3, totalPayloadSize: nil)?.numberOfFiles == 3)
    }

    @Test func countsFilesAndBytesAcrossTheBatch() throws {
        let mb: Int64 = 1_000_000
        var batch = try #require(IncomingBatch.announced(numberOfFiles: 10, totalPayloadSize: 120 * mb))
        let first = UUID(), second = UUID(), third = UUID()

        batch.add(first)
        #expect(batch.currentFile == 1)
        batch.progress(first, bytes: 5 * mb)
        #expect(batch.receivedBytes == 5 * mb)
        batch.finish(first, bytes: 15 * mb, savedTo: URL(fileURLWithPath: "/tmp/a"))

        batch.add(second)
        batch.finish(second, bytes: 15 * mb, savedTo: URL(fileURLWithPath: "/tmp/b"))
        batch.add(third)
        batch.progress(third, bytes: 10 * mb)

        #expect(batch.finishedFiles == 2)
        #expect(batch.currentFile == 3)
        #expect(batch.receivedBytes == 40 * mb)
        #expect(abs(batch.fraction - 1.0 / 3) < 0.0001)
        #expect(batch.savedFiles.map(\.lastPathComponent) == ["a", "b"])
        #expect(batch.isOpen)
        #expect(batch.summary == "3 of 10, \((40 * mb).formatted(.byteCount(style: .file))) of \((120 * mb).formatted(.byteCount(style: .file)))")
    }

    @Test func closesWhenTheLastFileIsIn() throws {
        var batch = try #require(IncomingBatch.announced(numberOfFiles: 2, totalPayloadSize: 20))
        let a = UUID(), b = UUID()
        batch.add(a); batch.finish(a, bytes: 10, savedTo: nil)
        #expect(batch.isOpen)
        batch.add(b); batch.finish(b, bytes: 10, savedTo: nil)
        #expect(!batch.isOpen)
        // Never "3 of 2".
        #expect(batch.currentFile == 2)
        #expect(batch.fraction == 1)
    }

    @Test func finishingTwiceCountsOnce() throws {
        var batch = try #require(IncomingBatch.announced(numberOfFiles: 3, totalPayloadSize: 30))
        let a = UUID()
        batch.add(a)
        batch.finish(a, bytes: 10, savedTo: URL(fileURLWithPath: "/tmp/a"))
        batch.finish(a, bytes: 10, savedTo: URL(fileURLWithPath: "/tmp/a"))
        #expect(batch.finishedFiles == 1)
        #expect(batch.savedFiles.count == 1)
        // A file the batch never announced changes nothing.
        batch.finish(UUID(), bytes: 99, savedTo: nil)
        #expect(batch.receivedBytes == 10)
    }

    @Test func theFiguresCanGrowButNotBelowWhatArrived() throws {
        var batch = try #require(IncomingBatch.announced(numberOfFiles: 2, totalPayloadSize: 100))
        let a = UUID()
        batch.add(a); batch.finish(a, bytes: 80, savedTo: nil)
        // More files joined the share (a share.request.update).
        batch.update(numberOfFiles: 5, totalPayloadSize: 500)
        #expect(batch.numberOfFiles == 5)
        #expect(batch.totalPayloadSize == 500)
        // Nonsense figures can't make the done part exceed the whole.
        batch.update(numberOfFiles: 0, totalPayloadSize: 10)
        #expect(batch.numberOfFiles == 1)
        #expect(batch.totalPayloadSize == 80)
        #expect(batch.fraction == 1)
    }

    @Test func withoutASizeProgressGoesByFiles() throws {
        var batch = try #require(IncomingBatch.announced(numberOfFiles: 4, totalPayloadSize: 0))
        let a = UUID()
        batch.add(a); batch.finish(a, bytes: 0, savedTo: nil)
        #expect(batch.fraction == 0.25)
    }

    @Test func readsTheFiguresFromAPacket() {
        let packet = NetworkPacket(type: PacketType.shareRequest,
                                   body: ["filename": "a.jpg", "numberOfFiles": 7, "totalPayloadSize": Int64(9_000_000_000)])
        #expect(SharePlugin.numberOfFiles(in: packet) == 7)
        #expect(SharePlugin.totalPayloadSize(in: packet) == 9_000_000_000)
        let bare = NetworkPacket(type: PacketType.shareRequest, body: ["filename": "a.jpg"])
        #expect(SharePlugin.numberOfFiles(in: bare) == nil)
        #expect(SharePlugin.totalPayloadSize(in: bare) == nil)
    }
}
