//
//  PhotoCache.swift
//  Pairfoil
//
//  Photos' files on this Mac: thumbnails, and whole photos fetched to copy,
//  save, open, view or drag. One folder per phone under
//  Caches/Pairfoil/Photos, so unpairing removes one folder. Thumbnails and
//  whole photos each have a size cap, kept by dropping what was used
//  longest ago.
//

import Foundation

nonisolated struct PhotoCache: Sendable {
    /// Caches/Pairfoil/Photos, the folder for every phone.
    let root: URL
    /// The folder for one phone.
    let folder: URL

    /// Thumbnails and whole photos are capped apart. Under one cap, a
    /// single video opened from the gallery could push out every
    /// thumbnail, and each costs the phone a read (up to a whole PNG
    /// screenshot) to make again, while a whole photo is only fetched
    /// again if it's used again.
    enum Area: String, Sendable, CaseIterable {
        case thumbnails = "Thumbnails"
        case files = "Files"
    }

    nonisolated struct Limits: Sendable, Equatable {
        /// Thumbnails are 10–30 KB, so about 10,000 of them: a whole camera
        /// roll scrolled through, for every phone together.
        var thumbnails: Int64 = 256 * 1024 * 1024
        /// Whole photos fetched to copy, save, open, drag or view: a few
        /// hundred photos, or a few videos.
        var files: Int64 = 512 * 1024 * 1024

        subscript(area: Area) -> Int64 { area == .thumbnails ? thumbnails : files }
    }

        init(root: URL, deviceId: String) {
        self.root = root
        folder = root.appendingPathComponent(DeviceStorage.folderName(for: deviceId), isDirectory: true)
    }

    func thumbnailURL(for photo: PhonePhoto) -> URL {
        folder.appendingPathComponent("\(Area.thumbnails.rawValue)/\(photo.cacheKey).jpg", isDirectory: false)
    }

    /// Whole photos keep the phone's file name, in a folder of their own,
    /// so what's dragged or opened from here is named as on the phone.
    func fileURL(for photo: PhonePhoto) -> URL {
        folder.appendingPathComponent("\(Area.files.rawValue)/\(photo.cacheKey)", isDirectory: true)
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

    /// Drops the least recently used files of one area, across every
    /// phone, until it holds at most `limit` bytes. Files being written
    /// (hidden, ".part") are left alone, and so is `keeping`, the file just
    /// fetched for someone: a video larger than the cap is still opened.
    static func trim(root: URL, area: Area, limit: Int64, keeping: URL? = nil) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey, .contentModificationDateKey]
        let devices = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                    options: [.skipsHiddenFiles])) ?? []
        var files: [(url: URL, size: Int64, used: Date)] = []
        for device in devices {
            let folder = device.appendingPathComponent(area.rawValue, isDirectory: true)
            guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                let size = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
                files.append((url, size, values.contentModificationDate ?? .distantPast))
            }
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        let kept = keeping?.standardizedFileURL
        for file in files.sorted(by: { $0.used < $1.used }) {
            guard total > limit else { break }
            guard file.url.standardizedFileURL != kept else { continue }
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
            // A whole photo's folder holds only it.
            if area == .files { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
        }
    }
}
