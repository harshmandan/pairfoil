//
//  PhotoLibrary.swift
//  Pairfoil
//
//  One phone's camera roll as Recent Photos reads it: lists the camera and
//  screenshot folders, makes thumbnails from the start of each photo, and
//  fetches a whole photo only when asked. Off the main actor; the SFTP
//  session it uses is its own, closed when it has been idle a little while,
//  so the phone's server isn't kept busy between looks.
//

import CoreGraphics
import Darwin
import Foundation

/// What Recent Photos needs from the phone's storage. SFTPTransport, the
/// Finder drive's SFTP transport, provides it; tests use a fake.
///
/// Not ADB: its reads stream the whole file, which would make every
/// thumbnail cost a whole photo.
protocol PhonePhotoSource: Actor {
    /// Absolute paths of the storage volumes the phone shares.
    func storageRoots() async throws -> [String]
    /// A file or folder's attributes; a folder's date changes when a file
    /// is added to it or removed.
    func info(_ path: String) async throws -> RemoteFile
    func list(_ path: String) async throws -> [RemoteFile]
    /// Up to `length` bytes at `offset`; fewer only at the end of the file.
    func read(_ path: String, offset: Int64, length: Int) async throws -> Data
    /// Writes the file into `fileDescriptor`, from offset 0.
    func download(_ path: String, to fileDescriptor: Int32) async throws
    func close() async
}

extension SFTPTransport: PhonePhotoSource {}

actor PhotoLibrary {
    private let source: any PhonePhotoSource
    let cache: PhotoCache
    private let cacheLimit: Int64
    /// How long the session stays open after the last use: long enough for
    /// a Copy or Save right after a refresh to skip logging in again.
    private let idleDelay: Duration
    private var users = 0
    private var idleClose: Task<Void, Never>?
    /// Whole photos being fetched, so two asks for one share a download.
    private var fetches: [String: Task<URL, Error>] = [:]
    /// The phone was unpaired: nothing more is written to the cache.
    private var isShutDown = false
    /// Photos someone asked for whole, which stay in the cache.
    private var kept = Set<String>()
    /// Each folder's last listing and the folder's date then. A folder
    /// whose date hasn't moved is not listed again: listing a camera
    /// folder of thousands of photos costs the phone a stat per file.
    private var listings: [String: (folderDate: Date, listed: Date, files: [RemoteFile])] = [:]
    /// How long an unchanged folder's listing is trusted, in case the
    /// phone's storage layer doesn't move folder dates.
    private static let listingLifetime: TimeInterval = 10 * 60

    init(source: any PhonePhotoSource, cache: PhotoCache, cacheLimit: Int64 = PhotoCache.defaultLimit,
         idleDelay: Duration = .seconds(20)) {
        self.source = source
        self.cache = cache
        self.cacheLimit = cacheLimit
        self.idleDelay = idleDelay
    }

    // MARK: - Listing

    /// The newest photos and videos in the camera and screenshot folders,
    /// from their listings alone: names, sizes and dates, no file contents.
    func scan(limit: Int = PhotoScan.limit) async throws -> [PhonePhoto] {
        beginUse()
        defer { endUse() }
        let roots = try await source.storageRoots()
        var files: [RemoteFile] = []
        for folder in PhotoScan.candidateFolders(roots: roots) {
            do {
                files += try await listing(of: folder)
            } catch is SFTPError {
                // Not on this phone (most have only some of the folders),
                // or not readable: the others still count.
                continue
            }
        }
        return PhotoScan.newest(files, limit: limit)
    }

    /// A folder's files: the last listing if the folder's date says
    /// nothing was added or removed since, else a new one.
    private func listing(of folder: String) async throws -> [RemoteFile] {
        let date = try await source.info(folder).modified
        if let date, let last = listings[folder], last.folderDate == date,
           Date().timeIntervalSince(last.listed) < Self.listingLifetime {
            return last.files
        }
        let files = try await source.list(folder)
        if let date { listings[folder] = (date, Date(), files) }
        return files
    }

    // MARK: - Thumbnails

    /// The thumbnail already made for a photo, if there is one.
    func cachedThumbnail(for photo: PhonePhoto) -> URL? {
        guard let url = cache.existing(cache.thumbnailURL(for: photo)) else { return nil }
        cache.touch(url)
        return url
    }

    /// The photo's thumbnail on disk, made if needed: from the thumbnail
    /// in its first bytes, else from the whole photo when that's small
    /// enough. Nil for videos and for photos no thumbnail can be made of.
    func thumbnail(for photo: PhonePhoto) async throws -> URL? {
        if let cached = cachedThumbnail(for: photo) { return cached }
        guard !photo.isVideo else { return nil }
        beginUse()
        defer { endUse() }

        var image: CGImage?
        if let whole = cache.existing(cache.fileURL(for: photo)) {
            image = PhotoThumbnailer.thumbnail(ofFileAt: whole)
        } else {
            if PhotoThumbnailer.mayHaveEmbeddedThumbnail(photo), photo.size > Int64(PhotoThumbnailer.headLength) {
                let head = try await source.read(photo.path, offset: 0, length: PhotoThumbnailer.headLength)
                image = PhotoThumbnailer.embeddedThumbnail(in: head)
            }
            if image == nil, photo.size <= PhotoThumbnailer.maxWholeFileForThumbnail {
                let whole = try await fetch(photo, progress: nil)
                image = PhotoThumbnailer.thumbnail(ofFileAt: whole)
                // Fetched only to make the thumbnail: the cache keeps
                // thumbnails, and whole photos only when someone asked.
                if !kept.contains(photo.cacheKey) { cache.removeFile(for: photo) }
            }
        }
        guard let image, let data = PhotoThumbnailer.jpegData(image), !isShutDown else { return nil }
        let url = cache.thumbnailURL(for: photo)
        try cache.store(data, at: url)
        return url
    }

    // MARK: - Whole photos

    /// The whole photo, fetched once and then kept in the cache, for Copy,
    /// Save, Open and dragging. `progress` hears the fraction fetched, from
    /// 0 to 1, while it comes.
    func file(for photo: PhonePhoto, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        kept.insert(photo.cacheKey)
        return try await fetch(photo, progress: progress)
    }

    private func fetch(_ photo: PhonePhoto, progress: (@Sendable (Double) -> Void)?) async throws -> URL {
        if let cached = cache.existing(cache.fileURL(for: photo)) {
            cache.touch(cached)
            return cached
        }
        if let running = fetches[photo.cacheKey] { return try await running.value }
        let task = Task { try await self.download(photo, progress: progress) }
        fetches[photo.cacheKey] = task
        defer { fetches[photo.cacheKey] = nil }
        return try await task.value
    }

    private func download(_ photo: PhonePhoto, progress: (@Sendable (Double) -> Void)?) async throws -> URL {
        guard !isShutDown else { throw CancellationError() }
        beginUse()
        defer { endUse() }
        let destination = cache.fileURL(for: photo)
        let folder = destination.deletingLastPathComponent()
        try cache.makeFolder(folder)
        // Hidden, so the size cap doesn't count or drop it half-written.
        let partial = folder.appendingPathComponent(".download.part", isDirectory: false)
        let descriptor = open(partial.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        // The transport writes without reporting, so how far it got is read
        // from the file's size.
        let size = max(photo.size, 1)
        let watcher = progress.map { report in
            Task.detached {
                while !Task.isCancelled {
                    var info = stat()
                    if fstat(descriptor, &info) == 0 { report(min(1, Double(info.st_size) / Double(size))) }
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
        }
        do {
            try await source.download(photo.path, to: descriptor)
        } catch {
            watcher?.cancel()
            Darwin.close(descriptor)
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        watcher?.cancel()
        Darwin.close(descriptor)
        progress?(1)

        guard !isShutDown else {
            try? FileManager.default.removeItem(at: partial)
            throw CancellationError()
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: partial, to: destination)
        PhotoCache.trim(root: cache.root, limit: cacheLimit)
        return destination
    }

    // MARK: - The session

    private func beginUse() {
        users += 1
        idleClose?.cancel()
        idleClose = nil
    }

    private func endUse() {
        users -= 1
        guard users == 0 else { return }
        let delay = idleDelay
        idleClose = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self.closeIfIdle()
        }
    }

    private func closeIfIdle() async {
        guard users == 0 else { return }
        await source.close()
    }

    /// The phone was unpaired, or Recent Photos turned off: closes the
    /// session and removes what was kept for the phone. A fetch still
    /// running finds the library shut and writes nothing.
    func shutDown() async {
        isShutDown = true
        idleClose?.cancel()
        for task in fetches.values { task.cancel() }
        cache.clear()
        await source.close()
    }
}
