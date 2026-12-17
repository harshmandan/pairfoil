//
//  ReceivedNameTests.swift
//  PairfoilTests
//
//  Names of files the phone sends: short enough for the file system in
//  bytes, not characters; no characters that make a name read backwards;
//  and two files of one name arriving together both kept.
//

import Foundation
import Testing
@testable import Pairfoil

struct ReceivedNameTests {
    @Test(arguments: [
        String(repeating: "文", count: 150) + ".jpg",        // 3 bytes each
        String(repeating: "😀", count: 150) + ".mp4",        // 4 bytes each
        String(repeating: "👩‍👩‍👧‍👦", count: 40) + ".png",  // 25 bytes each
        String(repeating: "é", count: 300),                  // no extension
        String(repeating: "a", count: 300) + "." + String(repeating: "x", count: 40), // a long "extension"
    ])
    func cutsLongNamesByBytesOnCharacterBoundaries(name: String) throws {
        let clean = SafeFilename.sanitize(name)
        #expect(clean.utf8.count <= SafeFilename.maxNameBytes)
        #expect(!clean.isEmpty)
        // Only whole characters were kept: what's left is a prefix of the
        // original's characters (plus the extension).
        let base = (clean as NSString).deletingPathExtension
        #expect(name.hasPrefix(base) || name.hasPrefix(clean))
        let ext = (name as NSString).pathExtension
        if ext.utf8.count <= 20, !ext.isEmpty { #expect((clean as NSString).pathExtension == ext) }

        // And the file system takes it, with room for a " (n)".
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilNames-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data([1]).write(to: directory.appendingPathComponent(clean))
        let second = SafeFilename.uniqueURL(in: directory, for: clean)
        try Data([2]).write(to: second)
    }

    @Test func leavesShortNamesAlone() {
        #expect(SafeFilename.sanitize("写真 2024.jpg") == "写真 2024.jpg")
        #expect(SafeFilename.sanitize("🎉 party.mov") == "🎉 party.mov")
        let exactly = String(repeating: "b", count: SafeFilename.maxNameBytes)
        #expect(SafeFilename.sanitize(exactly) == exactly)
    }

    @Test func stripsBidiControlsAnywhereInTheName() {
        // Drawn with the override, this name reads "invoiceppa.pdf".
        #expect(SafeFilename.sanitize("invoice\u{202E}fdp.app") == "invoicefdp.app")
        #expect(SafeFilename.sanitize("a\u{202A}b\u{202B}c\u{202C}d\u{202D}e.txt") == "abcde.txt")
        #expect(SafeFilename.sanitize("\u{2066}x\u{2067}y\u{2068}z\u{2069}.pdf") == "xyz.pdf")
        #expect(SafeFilename.sanitize("\u{200F}\u{200E}\u{061C}name.txt") == "name.txt")
        // A dot that was hidden behind a control is still a leading dot.
        #expect(SafeFilename.sanitize("\u{202E}.hidden") == "hidden")
        #expect(SafeFilename.sanitize("\u{202E}") == "ReceivedFile")
        // Other control characters inside go too.
        #expect(SafeFilename.sanitize("line\nbreak\u{7}.txt") == "linebreak.txt")
        // Right-to-left text itself is fine.
        #expect(SafeFilename.sanitize("مرحبا.txt") == "مرحبا.txt")
    }

    @Test func movesIntoAFreeNameAndNeverOverwrites() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("PairfoilNames-\(UUID().uuidString)")
        let incoming = directory.appendingPathComponent("incoming")
        try fm.createDirectory(at: incoming, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }

        try Data("existing".utf8).write(to: directory.appendingPathComponent("photo.jpg"))
        let source = incoming.appendingPathComponent("a")
        try Data("new".utf8).write(to: source)

        let moved = try SafeFilename.moveToUniqueURL(source, in: directory, for: "../photo.jpg")
        #expect(moved.lastPathComponent == "photo (1).jpg")
        #expect(try Data(contentsOf: moved) == Data("new".utf8))
        #expect(try Data(contentsOf: directory.appendingPathComponent("photo.jpg")) == Data("existing".utf8))
        #expect(!fm.fileExists(atPath: source.path))
    }

    /// Many files of one name finishing at the same moment: each gets its own
    /// name, and none is lost or overwritten.
    @Test func sameNameArrivalsAllKeepTheirFiles() async throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("PairfoilNames-\(UUID().uuidString)")
        let incoming = directory.appendingPathComponent("incoming")
        try fm.createDirectory(at: incoming, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }

        let count = 24
        var sources: [URL] = []
        for index in 0..<count {
            let url = incoming.appendingPathComponent("payload-\(index)")
            try Data("file \(index)".utf8).write(to: url)
            sources.append(url)
        }
        let moved = try await withThrowingTaskGroup(of: URL.self) { group in
            for source in sources {
                group.addTask { try SafeFilename.moveToUniqueURL(source, in: directory, for: "IMG_0001.HEIC") }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }

        #expect(Set(moved.map(\.lastPathComponent)).count == count)
        let contents = Set(try moved.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) })
        #expect(contents == Set((0..<count).map { "file \($0)" }))
        #expect(try fm.contentsOfDirectory(atPath: incoming.path).isEmpty)
    }
}
