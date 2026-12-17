//
//  FolderSendTests.swift
//  PairfoilTests
//
//  Sending a folder: what the walk picks up, where it goes on the phone,
//  packages as zips, and the batch the files go in when they're sent flat.
//

import Foundation
import Testing
@testable import Pairfoil

private func temporaryFolder(_ name: String = UUID().uuidString) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("pairfoil-folder-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ bytes: Int, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 7, count: bytes).write(to: url)
}

struct FolderWalkTests {
    @Test func walksFilesAndFoldersSkippingHiddenOnes() throws {
        let root = try temporaryFolder("Trip")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try write(100, to: root.appendingPathComponent("a.jpg"))
        try write(50, to: root.appendingPathComponent("Day 1/b.jpg"))
        try write(10, to: root.appendingPathComponent(".DS_Store"))
        try write(10, to: root.appendingPathComponent("Day 1/.hidden"))
        try write(10, to: root.appendingPathComponent(".git/config"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Empty"), withIntermediateDirectories: true)

        let walk = FolderWalk.walk(root)

        #expect(walk.name == "Trip")
        #expect(walk.files.map(\.path) == [["a.jpg"], ["Day 1", "b.jpg"]])
        #expect(walk.folders == [["Day 1"], ["Empty"]])
        #expect(walk.totalBytes == 150)
        #expect(walk.skipped.isEmpty)
    }

    @Test func followsLinksButRefusesOnesThatLoop() throws {
        let root = try temporaryFolder("Root")
        let outside = root.deletingLastPathComponent().appendingPathComponent("Outside", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try write(30, to: outside.appendingPathComponent("o.txt"))
        try write(20, to: root.appendingPathComponent("Sub/real.txt"))
        let fm = FileManager.default
        // A link to a file sends the target under the link's name.
        try fm.createSymbolicLink(at: root.appendingPathComponent("alias.txt"), withDestinationURL: root.appendingPathComponent("Sub/real.txt"))
        // A link to a folder outside is followed.
        try fm.createSymbolicLink(at: root.appendingPathComponent("Linked"), withDestinationURL: outside)
        // Links back up would loop forever.
        try fm.createSymbolicLink(at: root.appendingPathComponent("Sub/up"), withDestinationURL: root)
        try fm.createSymbolicLink(at: root.appendingPathComponent("Sub/self"), withDestinationURL: root.appendingPathComponent("Sub"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("broken"), withDestinationURL: root.appendingPathComponent("gone"))

        let walk = FolderWalk.walk(root)

        #expect(walk.files.map(\.path) == [["alias.txt"], ["Linked", "o.txt"], ["Sub", "real.txt"]])
        #expect(walk.files[0].source.resolvingSymlinksInPath() == root.appendingPathComponent("Sub/real.txt").resolvingSymlinksInPath())
        #expect(walk.files[0].size == 20)
        #expect(walk.folders == [["Linked"], ["Sub"]])
        #expect(Set(walk.skipped) == [["broken"], ["Sub", "self"], ["Sub", "up"]])
        #expect(walk.totalBytes == 70)
    }

    @Test func listsAPackageInsideAsOneFile() throws {
        let root = try temporaryFolder("Work")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try write(40, to: root.appendingPathComponent("Tool.app/Contents/Info.plist"))

        let walk = FolderWalk.walk(root)

        #expect(walk.files.count == 1)
        #expect(walk.files[0].path == ["Tool.app"])
        #expect(walk.files[0].isPackage)
        #expect(walk.folders.isEmpty)
    }
}

struct PackageZipTests {
    @Test func zipsAPackageWithItsFolderInside() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let package = root.appendingPathComponent("Report.pages", isDirectory: true)
        try write(64, to: package.appendingPathComponent("Index/Document.iwa"))

        let zip = try PackageZip.zip(package, into: root.appendingPathComponent("out", isDirectory: true))
        #expect(zip.lastPathComponent == "Report.pages.zip")

        let unpacked = root.appendingPathComponent("unpacked", isDirectory: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, unpacked.path]
        try ditto.run()
        ditto.waitUntilExit()
        // --keepParent: the package itself is in the zip, not just its insides.
        #expect(FileManager.default.fileExists(atPath: unpacked.appendingPathComponent("Report.pages/Index/Document.iwa").path))
    }

    @Test func zipsPackagesInAWalkInTheirPlace() throws {
        let root = try temporaryFolder("Work")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try write(40, to: root.appendingPathComponent("Apps/Tool.app/Contents/Info.plist"))
        try write(5, to: root.appendingPathComponent("notes.txt"))

        let walk = SharePlugin.prepare(FolderWalk.walk(root), zippingInto: root.deletingLastPathComponent().appendingPathComponent("staging"),
                                       job: SendJob())

        #expect(walk.files.map(\.path) == [["Apps", "Tool.app.zip"], ["notes.txt"]])
        #expect(walk.files[0].source.pathExtension == "zip")
        #expect(walk.files[0].size > 0)
        #expect(walk.files[0].size == (try FileManager.default.attributesOfItem(atPath: walk.files[0].source.path)[.size] as? NSNumber)?.int64Value)
    }
}

struct PhoneFolderNameTests {
    @Test func numbersANameThePhoneHasAlready() {
        #expect(PhoneFolderNames.unique("Trip", among: ["Other"]) == "Trip")
        #expect(PhoneFolderNames.unique("Trip", among: ["Trip"]) == "Trip (2)")
        #expect(PhoneFolderNames.unique("Trip", among: ["trip", "TRIP (2)"]) == "Trip (3)")
    }

    @Test func replacesCharactersThePhoneRefuses() {
        #expect(PhoneFolderNames.safe("Notes: 2026?") == "Notes_ 2026_")
        #expect(PhoneFolderNames.safe("a\"b*c<d>e|f\\g") == "a_b_c_d_e_f_g")
        #expect(PhoneFolderNames.safe("Plain name.txt") == "Plain name.txt")
    }

    @Test func findsTheDownloadFolder() {
        let entries = [
            RemoteFile(path: "/s/Downloads", name: "Downloads", isDirectory: true, size: 0, modified: nil),
            RemoteFile(path: "/s/download", name: "download", isDirectory: false, size: 3, modified: nil),
            RemoteFile(path: "/s/DOWNLOAD", name: "DOWNLOAD", isDirectory: true, size: 0, modified: nil),
        ]
        #expect(PhoneFolderNames.downloadFolder(in: entries)?.path == "/s/DOWNLOAD")
        #expect(PhoneFolderNames.downloadFolder(in: Array(entries.prefix(2)))?.path == "/s/Downloads")
        #expect(PhoneFolderNames.downloadFolder(in: []) == nil)
    }

    @Test func buildsPathsUnderTheTopFolder() {
        var walk = FolderWalk(name: "Trip")
        walk.folders = [["Day 1"], ["Day 1", "Night: late"]]
        let top = "/storage/emulated/0/Download/Trip (2)"
        #expect(PhoneFolderNames.folderPaths(for: walk, under: top) == [
            "/storage/emulated/0/Download/Trip (2)/Day 1",
            "/storage/emulated/0/Download/Trip (2)/Day 1/Night_ late",
        ])
        #expect(PhoneFolderNames.path(of: [], under: top) == top)
    }
}

// MARK: - Copying over the phone's file server

/// A phone's storage in memory.
private actor FolderTestPhone: PhoneFileTransport {
    var folders: [String: [RemoteFile]]
    var files: [String: Data] = [:]
    var made: [String] = []

    init(folders: [String: [RemoteFile]]) { self.folders = folders }

    func list(_ path: String) async throws -> [RemoteFile] {
        guard let entries = folders[path] else { throw PhoneFileError.notConnected("no such folder \(path)") }
        return entries
    }
    func info(_ path: String) async throws -> RemoteFile { RemoteFile(path: path, name: "", isDirectory: true, size: 0, modified: nil) }
    func download(_ path: String, to fileDescriptor: Int32) async throws {}
    func read(_ path: String, offset: Int64, length: Int) async throws -> Data { Data() }
    func beginUpload(folder: String, name: String) async throws -> any PhoneFileWriter {
        guard folders[folder] != nil else { throw PhoneFileError.notConnected("no such folder \(folder)") }
        return FolderTestWriter(phone: self)
    }
    func makeDirectory(folder: String, name: String) async throws -> RemoteFile {
        guard folders[folder] != nil else { throw PhoneFileError.notConnected("no such folder \(folder)") }
        let path = joinPath(folder, name)
        let entry = RemoteFile(path: path, name: name, isDirectory: true, size: 0, modified: nil)
        folders[folder, default: []].append(entry)
        folders[path] = []
        made.append(path)
        return entry
    }
    func delete(_ path: String, isDirectory: Bool) async throws {}
    func move(_ path: String, toFolder folder: String, name: String) async throws -> RemoteFile {
        RemoteFile(path: path, name: name, isDirectory: false, size: 0, modified: nil)
    }
    func space(_ path: String) async throws -> PhoneSpace? { nil }
    func close() async {}

    func store(_ data: Data, folder: String, name: String) {
        files[joinPath(folder, name)] = data
        folders[folder, default: []].append(RemoteFile(path: joinPath(folder, name), name: name, isDirectory: false,
                                                       size: Int64(data.count), modified: nil))
    }
}

private actor FolderTestWriter: PhoneFileWriter {
    let phone: FolderTestPhone
    var data = Data()
    init(phone: FolderTestPhone) { self.phone = phone }

    nonisolated var writesAsItGoes: Bool { true }
    func write(_ data: Data, at offset: Int64) async throws {
        #expect(offset == Int64(self.data.count))
        self.data.append(data)
    }
    func finish(from fileDescriptor: Int32, size: Int64, folder: String, name: String, modified: Date?) async throws -> RemoteFile {
        #expect(Int64(data.count) == size)
        await phone.store(data, folder: folder, name: name)
        return RemoteFile(path: joinPath(folder, name), name: name, isDirectory: false, size: size, modified: modified)
    }
    func abort() async {}
}

private func phoneDir(_ path: String) -> RemoteFile {
    RemoteFile(path: path, name: (path as NSString).lastPathComponent, isDirectory: true, size: 0, modified: nil)
}

struct FolderUploadTests {
    @Test func copiesTheTreeIntoDownloadBesideAnEarlierCopy() async throws {
        let root = try temporaryFolder("Trip")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try write(3_000_000, to: root.appendingPathComponent("Day 1/big.mov"))
        try write(10, to: root.appendingPathComponent("a.txt"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        let walk = FolderWalk.walk(root)

        // One storage volume: the top is its contents.
        let phone = FolderTestPhone(folders: [
            PhoneFiles.rootPath: [phoneDir("/sd/DCIM"), phoneDir("/sd/Download")],
            "/sd/Download": [phoneDir("/sd/Download/trip")],
        ])
        let outcome = await FolderUpload.run(walk, over: phone) { _, _ in }

        guard case .done(let top) = outcome else {
            Issue.record("expected done, got \(outcome)")
            return
        }
        #expect(top == "/sd/Download/Trip (2)")
        #expect(await phone.made == ["/sd/Download/Trip (2)", "/sd/Download/Trip (2)/Day 1", "/sd/Download/Trip (2)/Empty"])
        let files = await phone.files
        #expect(files["/sd/Download/Trip (2)/a.txt"]?.count == 10)
        #expect(files["/sd/Download/Trip (2)/Day 1/big.mov"]?.count == 3_000_000)
    }

    @Test func findsDownloadOnOneOfSeveralVolumes() async throws {
        let phone = FolderTestPhone(folders: [
            PhoneFiles.rootPath: [phoneDir("/storage/card"), phoneDir("/storage/emulated/0")],
            "/storage/card": [phoneDir("/storage/card/Music")],
            "/storage/emulated/0": [phoneDir("/storage/emulated/0/Download")],
        ])
        #expect(try await FolderUpload.downloadFolder(on: phone) == "/storage/emulated/0/Download")

        let chosen = FolderTestPhone(folders: [PhoneFiles.rootPath: [phoneDir("/storage/emulated/0/Download"), phoneDir("/storage/emulated/0/DCIM")]])
        #expect(try await FolderUpload.downloadFolder(on: chosen) == "/storage/emulated/0/Download")
    }

    @Test func saysUnavailableWithoutADownloadFolder() async throws {
        let root = try temporaryFolder("Trip")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try write(10, to: root.appendingPathComponent("a.txt"))
        let phone = FolderTestPhone(folders: [PhoneFiles.rootPath: [phoneDir("/sd/DCIM")], "/sd/DCIM": []])

        let outcome = await FolderUpload.run(FolderWalk.walk(root), over: phone) { _, _ in }
        guard case .unavailable = outcome else {
            Issue.record("expected unavailable, got \(outcome)")
            return
        }
        #expect(await phone.made.isEmpty)
    }

    @Test func reportsFilesAndBytesAsItGoes() async throws {
        let root = try temporaryFolder("Trip")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try write(10, to: root.appendingPathComponent("a.txt"))
        try write(20, to: root.appendingPathComponent("b.txt"))
        let phone = FolderTestPhone(folders: [PhoneFiles.rootPath: [phoneDir("/sd/Download")], "/sd/Download": []])
        let seen = Seen()

        _ = await FolderUpload.run(FolderWalk.walk(root), over: phone) { files, bytes in seen.add(files, bytes) }

        #expect(seen.last?.0 == 2)
        #expect(seen.last?.1 == 30)
    }
}

/// Progress reports, collected from whatever thread sends them.
private final class Seen: @unchecked Sendable {
    // @unchecked: `reports` is only touched while holding `lock`.
    private let lock = NSLock()
    private var reports: [(Int, Int64)] = []
    func add(_ files: Int, _ bytes: Int64) { lock.withLock { reports.append((files, bytes)) } }
    var last: (Int, Int64)? { lock.withLock { reports.last } }
}

struct FolderFallbackTests {
    @Test func sendsTheFolderAsOneBatch() throws {
        var walk = FolderWalk(name: "Trip")
        walk.files = [
            .init(source: URL(fileURLWithPath: "/tmp/a"), path: ["a.jpg"], size: 100),
            .init(source: URL(fileURLWithPath: "/tmp/b"), path: ["Day 1", "b.jpg"], size: 250),
        ]
        let batch = SharePlugin.ShareBatch.forFolder(walk)
        #expect(batch == .init(numberOfFiles: 2, totalPayloadSize: 350))

        let body = SharePlugin.fileShareBody(filename: "b.jpg", created: Date(timeIntervalSince1970: 1),
                                             modified: Date(timeIntervalSince1970: 2), batch: batch)
        // Only the name: the phone saves shares flat and would refuse a path.
        #expect(body["filename"] as? String == "b.jpg")
        #expect(body["numberOfFiles"] as? Int == 2)
        #expect(body["totalPayloadSize"] as? Int64 == 350)
        #expect(body["creationTime"] as? Int64 == 1000)
        #expect(body["lastModified"] as? Int64 == 2000)
        #expect(body["open"] as? Bool == false)
    }
}

struct SendJobTests {
    @Test func cancelStopsTheStepRunningAndAnyStartedAfter() {
        let job = SendJob()
        let stopped = Seen()
        job.onCancel { stopped.add(1, 0) }
        job.cancel()
        #expect(job.isCancelled)
        #expect(stopped.last?.0 == 1)
        // Registered after the cancel: runs at once.
        job.onCancel { stopped.add(2, 0) }
        #expect(stopped.last?.0 == 2)
    }
}

@MainActor
struct FolderRowTests {
    @Test func saysWhereASentFolderWent() {
        let copied = FolderProgress(filesDone: 3, filesTotal: 3, route: .phoneFolder("/storage/emulated/0/Download/Trip (2)"))
        #expect(TransferRow.folderOutcome(copied) == "3 files · In Download/Trip (2)")
        let flat = FolderProgress(filesDone: 1, filesTotal: 1, route: .flat, filesSkipped: 2)
        #expect(TransferRow.folderOutcome(flat) == "1 file · Without its folders · 2 left out")
    }
}
