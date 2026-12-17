//
//  DeviceStorage.swift
//  Pairfoil
//
//  Where Pairfoil keeps what it stores about paired devices. One value names
//  every root, so tests can point all of it at a temporary folder and their
//  own defaults, and unpairing can't miss a place it didn't know about.
//

import Foundation

nonisolated struct DeviceStorage: @unchecked Sendable {
    /// Settings and small per-device state.
    let defaults: UserDefaults
    /// ~/Library/Application Support/Pairfoil: contacts, Finder metadata.
    let applicationSupport: URL
    /// ~/Library/Caches: attachments, notification pictures, app glyphs.
    let caches: URL
    /// The temporary folder: the phone drive's staged uploads.
    let temporary: URL

    static let standard = DeviceStorage(
        defaults: .standard,
        applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pairfoil", isDirectory: true),
        caches: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0],
        temporary: FileManager.default.temporaryDirectory
    )

    /// Whether this is the app's own storage. Some stores are shared objects
    /// for it (two read-state stores on one defaults would disagree), and
    /// notification pictures keep their own folder while tests run.
    var isStandard: Bool { defaults === UserDefaults.standard && caches == Self.standard.caches }

    /// A device ID as one folder or file name. IDs in the trust store are
    /// already checked (DeviceInfo.isValidDeviceId); this keeps any other
    /// caller from naming a path outside its folder.
    static func folderName(for deviceId: String) -> String {
        deviceId.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    var contactsRoot: URL { applicationSupport.appendingPathComponent("Contacts", isDirectory: true) }
    var finderMetadataRoot: URL { applicationSupport.appendingPathComponent("Finder Metadata", isDirectory: true) }
    /// RCS chats rebuilt from notifications, a file per device.
    var rcsChatsRoot: URL { applicationSupport.appendingPathComponent("RCS Chats", isDirectory: true) }
    /// Where phone drives are mounted.
    var mountsRoot: URL { applicationSupport.appendingPathComponent("Mounts", isDirectory: true) }
    var attachmentsRoot: URL { caches.appendingPathComponent("PairfoilAttachments", isDirectory: true) }
    var notificationImagesRoot: URL { caches.appendingPathComponent("Pairfoil/NotificationImages", isDirectory: true) }
    var appGlyphsRoot: URL { caches.appendingPathComponent("Pairfoil/AppGlyphs", isDirectory: true) }
    /// Recent Photos' thumbnails and fetched photos, a folder per phone.
    var recentPhotosRoot: URL { caches.appendingPathComponent("Pairfoil/Photos", isDirectory: true) }

    /// The phone drive's staged uploads for one device.
    func driveStaging(for deviceId: String) -> URL {
        temporary.appendingPathComponent("PairfoilNFS-\(Self.folderName(for: deviceId))", isDirectory: true)
    }
}
