//
//  PhoneDriveSetupTests.swift
//  PairfoilTests
//
//  Whether the phone drive starts on, and how Pairfoil tells a drive is
//  mounted without looking inside it.
//

import Foundation
import Testing
@testable import Pairfoil

struct PhoneDriveDefaultTests {
    @Test func aSavedChoiceWins() {
        #expect(PhoneFilesController.isEnabledAtLaunch(saved: true, mountedBefore: false))
        #expect(!PhoneFilesController.isEnabledAtLaunch(saved: false, mountedBefore: true))
    }

    @Test func aNewInstallStartsOff() {
        #expect(!PhoneFilesController.isEnabledAtLaunch(saved: nil, mountedBefore: false))
    }

    @Test func someoneWhoKeptTheOldDefaultKeepsTheirDrive() {
        #expect(PhoneFilesController.isEnabledAtLaunch(saved: nil, mountedBefore: true))
    }

    private func storage() throws -> (DeviceStorage, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilDriveSetup-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("Application Support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let storage = DeviceStorage(defaults: .standard, applicationSupport: support,
                                    caches: root.appendingPathComponent("Caches"), temporary: root)
        return (storage, root)
    }

    @Test func nothingLeftBehindMeansNeverMounted() throws {
        let (storage, root) = try storage()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!PhoneFilesController.hasMountedBefore(in: storage))
    }

    @Test func theMountsFolderMeansMountedBefore() throws {
        let (storage, root) = try storage()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: storage.mountsRoot, withIntermediateDirectories: true)
        #expect(PhoneFilesController.hasMountedBefore(in: storage))
    }

    @Test func finderMetadataMeansMountedBefore() throws {
        let (storage, root) = try storage()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: storage.finderMetadataRoot, withIntermediateDirectories: true)
        #expect(PhoneFilesController.hasMountedBefore(in: storage))
    }

    @MainActor @Test func drivesAreMountedWhereTheMarkerIs() {
        #expect(PhoneMount.mountsDirectory == DeviceStorage.standard.mountsRoot)
    }
}

struct MountTableTests {
    private let mounts = "/Users/me/Library/Application Support/Pairfoil/Mounts"
    private var entries: [MountTable.Entry] {
        [
            .init(path: "/", type: "apfs"),
            .init(path: "/System/Volumes/Data", type: "apfs"),
            .init(path: "\(mounts)/Pixel 9", type: "nfs"),
            .init(path: "\(mounts)/Galaxy", type: "nfs"),
            .init(path: "\(mounts)/Stick", type: "msdos"),
            .init(path: "/Volumes/Share", type: "nfs"),
            .init(path: "\(mounts) Old/Pixel 9", type: "nfs"),
        ]
    }

    @Test func findsADriveByItsMountPoint() {
        #expect(MountTable.isPhoneDrive(at: "\(mounts)/Pixel 9", in: entries))
    }

    @Test func anUnmountedFolderIsntADrive() {
        #expect(!MountTable.isPhoneDrive(at: "\(mounts)/Moto", in: entries))
        #expect(!MountTable.isPhoneDrive(at: "\(mounts)/Pixel", in: entries))
    }

    @Test func anotherKindOfDiskIsntADrive() {
        #expect(!MountTable.isPhoneDrive(at: "\(mounts)/Stick", in: entries))
    }

    @Test func leftoversAreTheNFSMountsInsideTheFolder() {
        #expect(MountTable.phoneDrives(under: mounts, in: entries) == ["\(mounts)/Pixel 9", "\(mounts)/Galaxy"])
        #expect(MountTable.phoneDrives(under: mounts + "/", in: entries) == ["\(mounts)/Pixel 9", "\(mounts)/Galaxy"])
    }

    @Test func readsThisMacsMountTable() {
        let current = MountTable.current()
        #expect(current.contains { $0.path == "/" })
        #expect(current.allSatisfy { !$0.path.isEmpty && !$0.type.isEmpty })
    }
}

/// mount_nfs started before the drive's .local name answered failed with
/// "can't resolve host" (subhashhhhhh/Tether#29): Pairfoil waits for the
/// name and falls back to localhost.
struct PhoneMountHostNameTests {
    @Test func recognisesAnUnresolvedHost() {
        let output = """
        mount_nfs: can't resolve host: galaxy-m35-5g.local
        mount_nfs: no usable addresses for host: galaxy-m35-5g.local
        """
        #expect(PhoneMount.isUnresolvedHost(output))
        #expect(!PhoneMount.isUnresolvedHost("mount_nfs: can't mount /Pixel: Permission denied"))
    }

    @Test func waitsForANameThatResolves() async {
        #expect(await LocalHostName.waitUntilResolvable("localhost", timeout: 1))
    }

    @Test func givesUpOnANameThatNeverResolves() async {
        let start = Date.now
        #expect(!(await LocalHostName.waitUntilResolvable("pairfoil-no-such-host.invalid", timeout: 0.3)))
        // Gives up rather than hanging; a lookup in progress can run over
        // the timeout under load, so the bound is loose.
        #expect(Date.now.timeIntervalSince(start) < 15)
    }
}
