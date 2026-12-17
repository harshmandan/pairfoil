//
//  ShareFilesPageTests.swift
//  PairfoilTests
//
//  The window's side of sending and receiving files: when a drop is taken,
//  and which folder the Share Files page names.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct ShareFilesPageTests {
    @Test func dropsAreTakenOnlyWhenTheyWouldBeSent() {
        let phone = DeviceViewModel.mockConnectedPhone()
        phone.disabledPlugins = []
        #expect(DeviceDetailView.takesDrops(phone, on: .files))
        #expect(DeviceDetailView.takesDrops(phone, on: .overview))
        // Its own photos, let go over the page, aren't sent back to it.
        #expect(!DeviceDetailView.takesDrops(phone, on: .photos))
        phone.disabledPlugins = [.share]
        #expect(!DeviceDetailView.takesDrops(phone, on: .files))
        #expect(!DeviceDetailView.takesDrops(phone, on: .overview))
    }

    /// The page names the folder a file from the phone would go to.
    @Test func namesThePhonesOwnFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShareFilesPage-\(UUID().uuidString)", isDirectory: true)
        let shared = root.appendingPathComponent("Shared", isDirectory: true)
        let own = root.appendingPathComponent("Own", isDirectory: true)
        for folder in [shared, own] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(FilesPane.savePlace(shared: shared, own: nil, phoneFolder: nil)
            == FilesPane.SavePlace(base: shared, folder: shared, missing: nil))
        #expect(FilesPane.savePlace(shared: shared, own: own, phoneFolder: nil)
            == FilesPane.SavePlace(base: own, folder: own, missing: nil))
        // In a folder named after it, which looking at the page doesn't make.
        let named = FilesPane.savePlace(shared: shared, own: own, phoneFolder: "Pixel/9")
        #expect(named.base == own)
        #expect(named.folder.lastPathComponent == "Pixel-9")
        #expect(!FileManager.default.fileExists(atPath: named.folder.path))
        // Its own folder gone: the one for all phones, saying so.
        let gone = root.appendingPathComponent("Gone", isDirectory: true)
        #expect(FilesPane.savePlace(shared: shared, own: gone, phoneFolder: nil)
            == FilesPane.SavePlace(base: shared, folder: shared, missing: gone))
    }
}
