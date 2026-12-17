//
//  DownloadFolderTests.swift
//  PairfoilTests
//
//  Received files go to the folder chosen in Settings › Files, and to
//  Downloads, saying so, when that folder has gone.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct DownloadFolderTests {
    private let downloads = URL(fileURLWithPath: "/Users/someone/Downloads", isDirectory: true)

    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilReceived-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeDefaults() -> UserDefaults {
        let name = "PairfoilDownloadFolderTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func nothingChosenMeansDownloads() {
        #expect(DownloadFolder.resolve(chosen: nil, downloads: downloads) == .init(folder: downloads, unavailable: nil))
    }

    @Test func usesTheChosenFolder() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(DownloadFolder.resolve(chosen: folder, downloads: downloads) == .init(folder: folder, unavailable: nil))
    }

    @Test func fallsBackWhenTheFolderIsGone() throws {
        let folder = try makeFolder()
        try FileManager.default.removeItem(at: folder)
        #expect(DownloadFolder.resolve(chosen: folder, downloads: downloads) == .init(folder: downloads, unavailable: folder))
    }

    @Test func fallsBackWhenItIsAFileNotAFolder() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilNotAFolder-\(UUID().uuidString)")
        try Data([1]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(DownloadFolder.resolve(chosen: file, downloads: downloads).folder == downloads)
    }

    @Test func aFolderInTheTrashCountsAsGone() {
        #expect(DownloadFolder.isInTrash(URL(fileURLWithPath: "/Users/someone/.Trash/Phone", isDirectory: true)))
        #expect(DownloadFolder.isInTrash(URL(fileURLWithPath: "/Volumes/Backup/.Trashes/501/Phone", isDirectory: true)))
        #expect(!DownloadFolder.isInTrash(URL(fileURLWithPath: "/Users/someone/Trash Talk", isDirectory: true)))
    }

    @Test func remembersTheChoiceAndFollowsARename() throws {
        let folder = try makeFolder()
        let renamed = folder.deletingLastPathComponent().appendingPathComponent("PairfoilRenamed-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: renamed)
        }
        let defaults = makeDefaults()
        DownloadFolder(defaults: defaults).choose(folder)

        // A new run reads it back.
        let later = DownloadFolder(defaults: defaults)
        #expect(later.chosen?.resolvingSymlinksInPath() == folder.resolvingSymlinksInPath())
        #expect(later.refresh().resolvingSymlinksInPath() == folder.resolvingSymlinksInPath())

        try FileManager.default.moveItem(at: folder, to: renamed)
        #expect(later.refresh().resolvingSymlinksInPath() == renamed.resolvingSymlinksInPath())
        #expect(later.unavailable == nil)
    }

    @Test func saysSoWhenTheFolderDisappearsAndRecoversWhenBack() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = DownloadFolder(defaults: makeDefaults())
        model.choose(folder)
        #expect(model.unavailable == nil)

        // Removing it entirely: the bookmark can't resolve; the saved path
        // still names it.
        try FileManager.default.removeItem(at: folder)
        #expect(model.refresh() == model.downloads)
        #expect(model.unavailable?.lastPathComponent == folder.lastPathComponent)
        #expect(model.folder == model.downloads)

        // It's back (a drive plugged in again).
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(model.refresh().lastPathComponent == folder.lastPathComponent)
        #expect(model.unavailable == nil)
    }

    @Test func choosingDownloadsClearsTheChoice() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = makeDefaults()
        let model = DownloadFolder(defaults: defaults)
        model.choose(folder)
        model.choose(model.downloads)
        #expect(model.chosen == nil)
        #expect(defaults.data(forKey: DownloadFolder.bookmarkKey) == nil)
        #expect(defaults.string(forKey: DownloadFolder.pathKey) == nil)
    }
}
