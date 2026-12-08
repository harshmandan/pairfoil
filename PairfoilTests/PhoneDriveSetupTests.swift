//
//  PhoneDriveSetupTests.swift
//  PairfoilTests
//
//  How Pairfoil tells a phone drive is mounted without looking inside it.
//

import Foundation
import Testing
@testable import Pairfoil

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
