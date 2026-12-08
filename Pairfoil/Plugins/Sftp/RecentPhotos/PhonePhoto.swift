//
//  PhonePhoto.swift
//  Pairfoil
//
//  A photo or video in the phone's storage, and how the newest ones are
//  picked from the folders' listings. KDE Connect has no packet for this, so
//  Photos reads the folders over the phone's SFTP server, the one the
//  Finder drive uses.
//

import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// Kept small: a gallery holds one for every photo on the phone, tens of
/// thousands on some, so it's the path, date, size and kind and nothing
/// that can be worked out from them.
nonisolated struct PhonePhoto: Identifiable, Hashable, Sendable {
    enum Kind: UInt8, Sendable { case photo, video }

    /// The phone's absolute path.
    let path: String
    let size: Int64
    let modified: Date
    let kind: Kind

    init(path: String, size: Int64, modified: Date) {
        self.path = path
        self.size = size
        self.modified = modified
        let ext = (path as NSString).pathExtension.lowercased()
        kind = PhotoScan.videoExtensions.contains(ext) ? .video : .photo
    }

    /// The photo as it is now: the same path rewritten (an edit saved over
    /// it) has another date or size, so it's another photo, and a stale
    /// thumbnail is never shown for it. Cheap to hash, unlike `cacheKey`,
    /// which SwiftUI would otherwise work out for every photo on each redraw.
    var id: Self { self }

    var name: String { (path as NSString).lastPathComponent }

    var isVideo: Bool { kind == .video }

    var fileExtension: String { (path as NSString).pathExtension.lowercased() }

    var contentType: UTType { UTType(filenameExtension: fileExtension) ?? (isVideo ? .movie : .image) }

    var cacheKey: String { Self.cacheKey(path: path, modified: modified, size: size) }

    /// A short hash of path, date and size: file names can't hold every path
    /// character, and two folders can have files of the same name.
    static func cacheKey(path: String, modified: Date, size: Int64) -> String {
        let text = "\(path)\n\(Int64(modified.timeIntervalSince1970))\n\(size)"
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Newest first; a burst within one second goes by name, which on
    /// Android carries the time.
    static func newestFirst(_ a: PhonePhoto, _ b: PhonePhoto) -> Bool {
        a.modified != b.modified ? a.modified > b.modified : a.path > b.path
    }
}

nonisolated enum PhotoScan {
    /// How many photos the popover shows.
    static let limit = 12

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "webp", "gif", "avif", "dng"]
    static let videoExtensions: Set<String> = ["mp4", "mov", "3gp", "webm", "mkv", "m4v"]

    /// Whether a listed entry is a photo or video to show. Hidden names
    /// cover Android's trash (".trashed-…"), files still being written
    /// (".pending-…") and folders like ".thumbnails".
    static func isMedia(_ file: RemoteFile) -> Bool {
        guard !file.isDirectory, file.size > 0, !file.name.hasPrefix("."), file.modified != nil else { return false }
        let ext = (file.name as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext) || videoExtensions.contains(ext)
    }

    /// The photos and videos in a listing, in no order.
    static func media(_ files: [RemoteFile]) -> [PhonePhoto] {
        files.compactMap { file in
            guard isMedia(file), let modified = file.modified else { return nil }
            return PhonePhoto(path: file.path, size: file.size, modified: modified)
        }
    }

    /// The newest `limit` photos and videos, newest first, each once.
    static func newest(_ photos: [PhonePhoto], limit: Int = limit) -> [PhonePhoto] {
        var seen = Set<String>()
        return photos
            .filter { seen.insert($0.path).inserted }
            .sorted(by: PhonePhoto.newestFirst)
            .prefix(limit)
            .map { $0 }
    }

    static func newest(_ files: [RemoteFile], limit: Int = limit) -> [PhonePhoto] {
        newest(media(files), limit: limit)
    }
}
