//
//  PhotoCache.swift
//  Pairfoil
//
//  Recent Photos' files on this Mac: thumbnails, and whole photos fetched
//  to copy, save, open or drag. One folder per phone under
//  Caches/Pairfoil/Photos, so unpairing removes one folder, and the whole
//  of it is kept under a size cap by dropping what was used longest ago.
//

import Foundation

nonisolated struct PhotoCache: Sendable {
    /// Caches/Pairfoil/Photos, the folder for every phone.
    let root: URL
    /// The folder for one phone.
    let folder: URL

    /// What the cache may hold, for every phone together. A dozen photos
    /// fetched whole is 50–100 MB; thumbnails are about 20 KB each.
    static let defaultLimit: Int64 = 200 * 1024 * 1024

    init(root: URL, deviceId: String) {
        self.root = root
        folder = root.appendingPathComponent(DeviceStorage.folderName(for: deviceId), isDirectory: true)
    }

    func thumbnailURL(for photo: PhonePhoto) -> URL {
        folder.appendingPathComponent("Thumbnails/\(photo.cacheKey).jpg", isDirectory: false)
    }

    /// Whole photos keep the phone's file name, in a folder of their own,
    /// so what's dragged or opened from here is named as on the phone.
    func fileURL(for photo: PhonePhoto) -> URL {
        folder.appendingPathComponent("Files/\(photo.cacheKey)", isDirectory: true)
            .appendingPathComponent(SafeFilename.sanitize(photo.name, fallback: "Photo"), isDirectory: false)
    }

    func existing(_ url: URL) -> URL? {
        FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Marks a file as just used, so the size cap drops it last.
    func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// Writes `data` whole, or not at all.
    func store(_ data: Data, at url: URL) throws {
        try makeFolder(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
    }

    /// Makes a folder in the cache. The cache's top folder is kept out of
    /// Spotlight: phone photos shouldn't turn up in a search of this Mac.
    func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let marker = root.appendingPathComponent(".metadata_never_index", isDirectory: false)
        if !FileManager.default.fileExists(atPath: marker.path) {
            FileManager.default.createFile(atPath: marker.path, contents: nil)
        }
    }

    /// Removes a whole photo, keeping its thumbnail.
    func removeFile(for photo: PhonePhoto) {
        try? FileManager.default.removeItem(at: fileURL(for: photo).deletingLastPathComponent())
    }

    /// Removes this phone's folder.
    func clear() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Drops the least recently used files, across every phone, until the
    /// cache holds at most `limit` bytes. Files being written (hidden,
    /// ".part") are left alone.
    static func trim(root: URL, limit: Int64 = defaultLimit) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles]) else { return }
        var files: [(url: URL, size: Int64, used: Date)] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let size = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
            files.append((url, size, values.contentModificationDate ?? .distantPast))
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        for file in files.sorted(by: { $0.used < $1.used }) {
            guard total > limit else { break }
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
            // A whole photo's folder holds only it.
            let parent = file.url.deletingLastPathComponent()
            if parent.deletingLastPathComponent().lastPathComponent == "Files" {
                try? FileManager.default.removeItem(at: parent)
            }
        }
    }
}
