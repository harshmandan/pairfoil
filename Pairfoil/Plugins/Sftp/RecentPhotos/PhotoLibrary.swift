//
//  PhotoLibrary.swift
//  Pairfoil
//
//  One phone's photos as the menu bar strip and the Photos page read them:
//  lists the chosen folders, makes thumbnails from the start of each photo,
//  and fetches a whole photo only when asked. Off the main actor; the SFTP
//  session it uses is its own, closed when it has been idle a little while,
//  so the phone's server isn't kept busy between looks.
//

import CoreGraphics
import Darwin
import Foundation

/// What Photos needs from the phone's storage. SFTPTransport, the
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
    /// `progress` hears how many entries have come so far.
    func list(_ path: String, progress: (@Sendable (Int) -> Void)?) async throws -> [RemoteFile]
    /// Up to `length` bytes at `offset`; fewer only at the end of the file.
    func read(_ path: String, offset: Int64, length: Int) async throws -> Data
    /// Writes the file into `fileDescriptor`, from offset 0.
    func download(_ path: String, to fileDescriptor: Int32) async throws
    func close() async
}

extension SFTPTransport: PhonePhotoSource {}

/// What a folder's listing is kept as: its photos and videos, and the
/// names of its subfolders, without the rest of what the phone sent.
nonisolated struct FolderListing: Sendable {
    var folderDate: Date
    var listed: Date
    var photos: [PhonePhoto]
    var subfolders: [String]
}

actor PhotoLibrary {
    private let source: any PhonePhotoSource
    let cache: PhotoCache
    private let limits: PhotoCache.Limits
    /// How long the session stays open after the last use: long enough for
    /// a Copy or Save right after a refresh to skip logging in again.
    private let idleDelay: Duration
    private var users = 0
    private var idleClose: Task<Void, Never>?
    /// Whole photos being fetched, so two asks for one share a download.
    private var fetches: [String: Fetch] = [:]
    /// The phone was unpaired: nothing more is written to the cache.
    private var isShutDown = false
    /// Photos someone asked for whole, which stay in the cache.
    private var kept = Set<String>()
    /// Each folder's last listing. A folder whose date hasn't moved is not
    /// listed again: listing a camera folder of thousands of photos costs
    /// the phone a stat per file.
    private var listings: [String: FolderListing] = [:]
    /// How long an unchanged folder's listing is trusted, in case the
    /// phone's storage layer doesn't move folder dates.
    private static let listingLifetime: TimeInterval = 10 * 60
    /// The storage volumes last seen, kept with the listings so the
    /// gallery can show the last listing before the phone answers.
    private var lastRoots: [String]?
    /// Whether the listings on disk were read in yet.
    private var loadedSaved = false
    /// Three thumbnails at a time: enough to hide the phone's latency,
    /// few enough that the ones on screen aren't stuck behind a queue.
    private let gate = RequestGate(width: 3)
    /// Thumbnails written since the cache was last trimmed: trimming walks
    /// every thumbnail, so not after each one.
    private var thumbnailsSinceTrim = 0
    /// Videos AVFoundation couldn't make a frame of. Not asked again until
    /// the app next starts: the answer won't change, and each try costs
    /// the phone reads.
    private var unreadableVideos = Set<String>()

    private final class Fetch {
        let id = UUID()
        let task: Task<URL, Error>
        var waiters = 0
        var givenUp = 0
        init(task: Task<URL, Error>) { self.task = task }
    }

    init(source: any PhonePhotoSource, cache: PhotoCache, limits: PhotoCache.Limits = PhotoCache.Limits(),
         idleDelay: Duration = .seconds(20)) {
        self.source = source
        self.cache = cache
        self.limits = limits
        self.idleDelay = idleDelay
    }

    // MARK: - Listing

    /// The storage volumes the phone shares.
    func roots() async throws -> [String] {
        beginUse()
        defer { endUse() }
        let roots = try await source.storageRoots()
        loadSavedIfNeeded()
        if roots != lastRoots {
            lastRoots = roots
            saveListings()
        }
        return roots
    }

    /// The last listings, from this Mac's disk, without asking the phone:
    /// the gallery shows them at once while it looks for changes. Nil if
    /// the phone was never listed.
    func savedListings() -> (roots: [String], photos: [String: [PhonePhoto]])? {
        loadSavedIfNeeded()
        guard let lastRoots, !listings.isEmpty else { return nil }
        return (lastRoots, listings.mapValues(\.photos))
    }

    /// The newest photos and videos in the chosen folders, from their
    /// listings alone: names, sizes and dates, no file contents.
    func scan(_ choice: PhotoFolderChoice, limit: Int = PhotoScan.limit) async throws -> [PhonePhoto] {
        beginUse()
        defer { endUse() }
        let roots = try await source.storageRoots()
        var photos: [PhonePhoto] = []
        for chosen in choice.folders {
            for folder in PhotoFolderChoice.absolute(chosen, roots: roots) {
                do {
                    photos += try await listing(of: folder, progress: nil).photos
                } catch is SFTPError {
                    // Not on this phone (most have only some of the
                    // folders), or not readable: the others still count.
                    continue
                }
            }
        }
        return PhotoScan.newest(photos, limit: limit)
    }

    /// A folder's photos and videos, in no order; the last listing if the
    /// folder's date says nothing was added or removed since.
    func photos(in folder: String, progress: (@Sendable (Int) -> Void)? = nil) async throws -> [PhonePhoto] {
        beginUse()
        defer { endUse() }
        return try await listing(of: folder, progress: progress).photos
    }

    /// How many entries the folder had when last listed, to show how far a
    /// new listing has got.
    func lastCount(of folder: String) -> Int? {
        listings[folder].map { $0.photos.count + $0.subfolders.count }
    }

    /// A folder's subfolders, absolute, by name, hidden ones left out.
    func subfolders(of folder: String) async throws -> [String] {
        beginUse()
        defer { endUse() }
        return try await listing(of: folder, progress: nil).subfolders
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { joinPath(folder, $0) }
    }

    /// The folders worth offering when choosing which ones Photos reads:
    /// what's under DCIM, Pictures and Movies, and the known places the
    /// phone has. Relative to the volumes.
    func foundFolders() async throws -> [String] {
        beginUse()
        defer { endUse() }
        let roots = try await source.storageRoots()
        let containers = PhotoFolderDiscovery.containerFolders(roots: roots)
        var subfolders: [String: [String]] = [:]
        var withMedia = Set<String>()
        for container in containers {
            guard let found = try? await listing(of: container.absolute, progress: nil) else { continue }
            subfolders[container.absolute] = found.subfolders
            if !found.photos.isEmpty { withMedia.insert(container.absolute) }
        }
        var known: [String] = []
        for folder in PhotoFolderDiscovery.knownFolders {
            for root in roots where (try? await source.info(joinPath(root, folder)))?.isDirectory == true {
                known.append(folder)
                break
            }
        }
        return PhotoFolderDiscovery.found(containers: containers, subfolders: subfolders, withMedia: withMedia,
                                          knownPresent: known)
    }

    private func listing(of folder: String, progress: (@Sendable (Int) -> Void)?) async throws -> FolderListing {
        loadSavedIfNeeded()
        let date = try await source.info(folder).modified
        if let date, let last = listings[folder], last.folderDate == date,
           Date().timeIntervalSince(last.listed) < Self.listingLifetime {
            return last
        }
        let files = try await source.list(folder, progress: progress)
        let listing = FolderListing(folderDate: date ?? .distantPast, listed: Date(), photos: PhotoScan.media(files),
                                    subfolders: files.filter(\.isDirectory).map(\.name))
        if date != nil {
            listings[folder] = listing
            saveListings()
        }
        return listing
    }

    // MARK: - Saved listings

    /// One file in the phone's cache folder, so unpairing or turning
    /// Photos off removes it with the thumbnails.
    private var listingsURL: URL { cache.folder.appendingPathComponent("Listings.plist", isDirectory: false) }

    private struct Saved: Codable {
        struct Folder: Codable {
            var folderDate: Date
            var listed: Date
            var paths: [String]
            var sizes: [Int64]
            var dates: [Date]
            var subfolders: [String]
        }
        var roots: [String]
        var folders: [String: Folder]
    }

    private func loadSavedIfNeeded() {
        guard !loadedSaved else { return }
        loadedSaved = true
        guard let data = try? Data(contentsOf: listingsURL),
              let saved = try? PropertyListDecoder().decode(Saved.self, from: data) else { return }
        lastRoots = lastRoots ?? saved.roots
        for (folder, entry) in saved.folders where listings[folder] == nil
            && entry.paths.count == entry.sizes.count && entry.paths.count == entry.dates.count {
            let photos = entry.paths.indices.map {
                PhonePhoto(path: entry.paths[$0], size: entry.sizes[$0], modified: entry.dates[$0])
            }
            listings[folder] = FolderListing(folderDate: entry.folderDate, listed: entry.listed, photos: photos,
                                             subfolders: entry.subfolders)
        }
    }

    private func saveListings() {
        guard !isShutDown, let lastRoots else { return }
        let folders = listings.mapValues { listing in
            Saved.Folder(folderDate: listing.folderDate, listed: listing.listed,
                         paths: listing.photos.map(\.path), sizes: listing.photos.map(\.size),
                         dates: listing.photos.map(\.modified), subfolders: listing.subfolders)
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(Saved(roots: lastRoots, folders: folders)) else { return }
        try? cache.store(data, at: listingsURL)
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
    /// enough. A video's is a frame near its start, from the few ranges of
    /// it that frame needs, with its length kept in the thumbnail. Nil for
    /// photos and videos no thumbnail can be made of. Waits its turn behind
    /// newer requests; cancelled while waiting, it costs nothing.
    func thumbnail(for photo: PhonePhoto) async throws -> URL? {
        if let cached = cachedThumbnail(for: photo) { return cached }
        if photo.isVideo, !VideoThumbnailer.canRead(photo) || unreadableVideos.contains(photo.cacheKey) { return nil }
        try await gate.enter()
        let result: Result<URL?, Error>
        do {
            result = .success(try await makeThumbnail(for: photo))
        } catch {
            result = .failure(error)
        }
        await gate.leave()
        return try result.get()
    }

    private func makeThumbnail(for photo: PhonePhoto) async throws -> URL? {
        // Made while this one waited its turn.
        if let cached = cachedThumbnail(for: photo) { return cached }
        beginUse()
        defer { endUse() }

        var image: CGImage?
        var duration: Double?
        if photo.isVideo {
            let made: VideoThumbnailer.Made?
            if let whole = cache.existing(cache.fileURL(for: photo)) {
                made = await VideoThumbnailer.thumbnail(ofFileAt: whole)
            } else {
                made = try await VideoThumbnailer.thumbnail(of: photo, from: source)
            }
            try Task.checkCancellation()
            guard let made else {
                unreadableVideos.insert(photo.cacheKey)
                return nil
            }
            image = made.image
            duration = made.duration
        } else if let whole = cache.existing(cache.fileURL(for: photo)) {
            image = PhotoThumbnailer.thumbnail(ofFileAt: whole)
        } else {
            if PhotoThumbnailer.mayHaveEmbeddedThumbnail(photo), photo.size > Int64(PhotoThumbnailer.headLength) {
                let head = try await source.read(photo.path, offset: 0, length: PhotoThumbnailer.headLength)
                image = PhotoThumbnailer.embeddedThumbnail(in: head)
            }
            if image == nil, photo.size <= PhotoThumbnailer.maxWholeFileForThumbnail {
                let whole = try await fetch(photo, progress: nil)
                image = PhotoThumbnailer.thumbnail(ofFileAt: whole)
                // Fetched only to make the thumbnail: whole photos stay
                // only when someone asked for them.
                if !kept.contains(photo.cacheKey) { cache.removeFile(for: photo) }
            }
        }
        guard let image, let data = PhotoThumbnailer.jpegData(image, videoDuration: duration), !isShutDown else { return nil }
        let url = cache.thumbnailURL(for: photo)
        try cache.store(data, at: url)
        thumbnailsSinceTrim += 1
        if thumbnailsSinceTrim >= 200 {
            thumbnailsSinceTrim = 0
            PhotoCache.trim(root: cache.root, area: .thumbnails, limit: limits.thumbnails)
        }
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

    /// Fetches a photo whole, or joins a fetch of it already running. The
    /// download stops once everyone waiting for it has given up (a Cancel,
    /// a thumbnail scrolled away), so it doesn't spend the phone's data on
    /// a photo nobody wants any more.
    private func fetch(_ photo: PhonePhoto, progress: (@Sendable (Double) -> Void)?) async throws -> URL {
        let key = photo.cacheKey
        // One being stopped can't be joined: it ends in a cancellation this
        // caller never asked for. It's waited for, as both write one file.
        while let stopping = fetches[key], stopping.task.isCancelled {
            _ = await stopping.task.result
            if fetches[key] === stopping { fetches[key] = nil }
            try Task.checkCancellation()
        }
        if let cached = cache.existing(cache.fileURL(for: photo)) {
            cache.touch(cached)
            return cached
        }
        let fetch: Fetch
        if let running = fetches[key] {
            fetch = running
        } else {
            fetch = Fetch(task: Task { try await self.download(photo, progress: progress) })
            fetches[key] = fetch
        }
        fetch.waiters += 1
        let task = fetch.task, id = fetch.id
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            Task { await self.giveUp(key, id) }
        }
        if fetches[key] === fetch { fetches[key] = nil }
        return try result.get()
    }

    /// Only on the fetch that was waited for: by now another may have begun.
    private func giveUp(_ key: String, _ id: UUID) {
        guard let fetch = fetches[key], fetch.id == id else { return }
        fetch.givenUp += 1
        if fetch.givenUp >= fetch.waiters { fetch.task.cancel() }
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
        PhotoCache.trim(root: cache.root, area: .files, limit: limits.files, keeping: destination)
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

    /// The phone was unpaired, or Photos turned off: closes the
    /// session and removes what was kept for the phone. A fetch still
    /// running finds the library shut and writes nothing.
    func shutDown() async {
        isShutDown = true
        idleClose?.cancel()
        for fetch in fetches.values { fetch.task.cancel() }
        listings.removeAll()
        cache.clear()
        await source.close()
    }
}
