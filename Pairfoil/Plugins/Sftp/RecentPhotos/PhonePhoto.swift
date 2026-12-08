//
//  PhonePhoto.swift
//  Pairfoil
//
//  A photo or video in the phone's camera roll, and how the newest ones are
//  picked from the folders' listings. KDE Connect has no packet for this, so
//  Recent Photos reads the folders over the phone's SFTP server, the one
//  the Finder drive uses.
//

import CryptoKit
import Foundation
import UniformTypeIdentifiers

nonisolated struct PhonePhoto: Identifiable, Hashable, Sendable {
    /// The phone's absolute path.
    let path: String
    let name: String
    let size: Int64
    let modified: Date

    /// Names the photo as it is now: the same path rewritten (an edit saved
    /// over it) gets a new key, so a stale thumbnail is never shown for it.
    var id: String { cacheKey }

    var cacheKey: String { Self.cacheKey(path: path, modified: modified, size: size) }

    var isVideo: Bool { PhotoScan.videoExtensions.contains(fileExtension) }

    var fileExtension: String { (name as NSString).pathExtension.lowercased() }

    var contentType: UTType { UTType(filenameExtension: fileExtension) ?? (isVideo ? .movie : .image) }

    /// A short hash of path, date and size: file names can't hold every path
    /// character, and two folders can have files of the same name.
    static func cacheKey(path: String, modified: Date, size: Int64) -> String {
        let text = "\(path)\n\(Int64(modified.timeIntervalSince1970))\n\(size)"
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated enum PhotoScan {
    /// How many photos the popover shows.
    static let limit = 12

    /// Where Android keeps camera photos and screenshots, relative to a
    /// storage volume. Pixels save screenshots to Pictures/Screenshots,
    /// Samsung and older phones to DCIM/Screenshots. Messaging apps keep
    /// theirs under Android/media on recent Android, which is deep and large
    /// to list, so they're left out.
    static let folders = ["DCIM/Camera", "DCIM/Screenshots", "Pictures/Screenshots"]

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "webp", "gif", "avif", "dng"]
    static let videoExtensions: Set<String> = ["mp4", "mov", "3gp", "webm", "mkv", "m4v"]

    /// The folders to list on these volumes. A volume can be a folder the
    /// user picked on the phone (KDE Connect on older Android shares chosen
    /// folders, such as DCIM itself), so a known folder is also looked for
    /// under its last part.
    static func candidateFolders(roots: [String]) -> [String] {
        var result: [String] = []
        for root in roots {
            let last = (root as NSString).lastPathComponent.lowercased()
            for folder in folders {
                var parts = folder.split(separator: "/").map(String.init)
                result.append(joinPath(root, parts.joined(separator: "/")))
                if parts.count > 1, parts[0].lowercased() == last {
                    parts.removeFirst()
                    result.append(joinPath(root, parts.joined(separator: "/")))
                }
            }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    /// Whether a listed entry is a photo or video to show. Hidden names
    /// cover Android's trash (".trashed-…"), files still being written
    /// (".pending-…") and folders like ".thumbnails".
    static func isMedia(_ file: RemoteFile) -> Bool {
        guard !file.isDirectory, file.size > 0, !file.name.hasPrefix("."), file.modified != nil else { return false }
        let ext = (file.name as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext) || videoExtensions.contains(ext)
    }

    /// The newest `limit` photos and videos, newest first. Ties (a burst
    /// within a second) go by name, which on Android carries the time.
    static func newest(_ files: [RemoteFile], limit: Int = limit) -> [PhonePhoto] {
        var seen = Set<String>()
        return files
            .filter { isMedia($0) && seen.insert($0.path).inserted }
            .compactMap { file in
                file.modified.map { PhonePhoto(path: file.path, name: file.name, size: file.size, modified: $0) }
            }
            .sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.name > $1.name }
            .prefix(limit)
            .map { $0 }
    }
}
