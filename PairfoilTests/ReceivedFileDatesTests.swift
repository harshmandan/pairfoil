//
//  ReceivedFileDatesTests.swift
//  PairfoilTests
//
//  A file from the phone keeps its dates (KDE bug 503297), and a packet
//  without them, or with nonsense ones, leaves the file alone.
//

import Foundation
import Testing
@testable import Pairfoil

struct ReceivedFileDatesTests {
    private let photoTaken: Int64 = 1_560_000_000_123 // June 2019, in milliseconds
    private let photoEdited: Int64 = 1_600_000_000_456

    @Test func usesBothDatesWhenSent() {
        let attributes = ReceivedFileDates.attributes(lastModified: photoEdited, creationTime: photoTaken)
        #expect(attributes[.modificationDate] as? Date == Date(timeIntervalSince1970: 1_600_000_000.456))
        #expect(attributes[.creationDate] as? Date == Date(timeIntervalSince1970: 1_560_000_000.123))
    }

    @Test func createdFallsBackToModifiedWhenOnlyThatIsSent() {
        let attributes = ReceivedFileDates.attributes(lastModified: photoEdited, creationTime: nil)
        #expect(attributes[.creationDate] as? Date == attributes[.modificationDate] as? Date)
    }

    @Test(arguments: [Int64(0), -5])
    func ignoresUnknownDates(value: Int64) {
        #expect(ReceivedFileDates.attributes(lastModified: value, creationTime: value).isEmpty)
        #expect(ReceivedFileDates.attributes(lastModified: nil, creationTime: nil).isEmpty)
    }

    @Test func setsTheDatesOnTheSavedFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilDates-\(UUID().uuidString).jpg")
        try Data([1, 2, 3]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let packet = NetworkPacket(type: PacketType.shareRequest,
                                   body: ["filename": "IMG.jpg", "lastModified": photoEdited, "creationTime": photoTaken])
        ReceivedFileDates.apply(from: packet, to: file)

        let values = try file.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        // The file system keeps whole microseconds at best; compare to the millisecond.
        #expect(abs(values.contentModificationDate!.timeIntervalSince1970 - 1_600_000_000.456) < 0.001)
        #expect(abs(values.creationDate!.timeIntervalSince1970 - 1_560_000_000.123) < 0.001)
    }

    @Test func leavesTheFileAloneWithoutDates() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilDates-\(UUID().uuidString).txt")
        try Data([1]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let before = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate

        ReceivedFileDates.apply(from: NetworkPacket(type: PacketType.shareRequest, body: ["filename": "a.txt"]), to: file)

        #expect(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == before)
    }
}
