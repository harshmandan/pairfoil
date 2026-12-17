//
//  ReceivedFilePreviewTests.swift
//  PairfoilTests
//

import AppKit
import Testing
@testable import Pairfoil

@MainActor
@Suite struct ReceivedFilePreviewTests {
    @Test func aReceivedPhotoGetsAPictureInItsBanner() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let photo = folder.appendingPathComponent("photo.png")
        try #require(rep.representation(using: .png, properties: [:])).write(to: photo)

        let attachment = await ReceivedFilePreview.attachment(for: photo)

        #expect(attachment != nil)
        // The banner's picture is a copy; the received file stays put.
        #expect(FileManager.default.fileExists(atPath: photo.path))
    }

    @Test func aMissingFileHasNoPicture() async {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        #expect(await ReceivedFilePreview.attachment(for: missing) == nil)
    }
}
