//
//  RecentPhotos.swift
//  Pairfoil
//
//  The phone's photos on this Mac: the newest ones in the menu bar popover,
//  as ChromeOS Phone Hub shows them, and every one on each phone's Photos
//  page in the main window, without sending anything from the phone. Off
//  until turned on in Settings › General. Reads the phone's storage over the
//  same SFTP server as the Finder drive, whether or not the drive is on, and
//  only while the phone's Filesystem plugin is on for it.
//

import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
@Observable
final class RecentPhotos {
    static let shared = RecentPhotos()

    /// Settings › General. Off unless turned on: it reads the phone's
    /// camera roll, which someone may not expect a menu bar app to do.
    /// Named for the menu bar strip it first turned on; kept, so the
    /// setting survives now that it also turns on the Photos page.
    nonisolated static let settingKey = "pairfoil_menubar_recent_photos"
    /// How often opening the popover looks for new photos, at most.
    nonisolated static let refreshInterval: TimeInterval = 30

    nonisolated static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: settingKey)
    }

    /// What the popover shows for one phone.
    struct Feed: Equatable {
        var photos: [PhonePhoto] = []
        /// Thumbnails made so far.
        var thumbnails: [PhonePhoto: URL] = [:]
        var isRefreshing = false
        var lastRefresh: Date?
        /// Why the last refresh or action failed, if it did.
        var problem: String?
    }

    private(set) var feeds: [String: Feed] = [:]
    /// Whole photos on their way from the phone: the fraction fetched.
    private(set) var fetching: [PhonePhoto: Double] = [:]
    /// Where a photo was saved this run, for Show in Finder.
    private(set) var saved: [PhonePhoto: URL] = [:]
    /// Phones whose photos the user chose to load over Tailscale this run.
    private(set) var loadsRemotely = Set<String>()
    /// Moves when any phone's folders change, so views showing them redraw.
    private(set) var folderRevision = 0
    /// Each phone's chosen folders, read from the defaults once. Not
    /// observed itself: filling it in while a view reads it would count as
    /// a change during the view's update.
    @ObservationIgnored private var folderChoices: [String: PhotoFolderChoice] = [:]

    @ObservationIgnored private var libraries: [String: PhotoLibrary] = [:]
    @ObservationIgnored private var galleries: [String: PhotoGallery] = [:]
    @ObservationIgnored private var refreshes: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let storage: DeviceStorage

    init(storage: DeviceStorage = .standard) {
        self.storage = storage
    }

    func feed(for deviceId: String) -> Feed { feeds[deviceId] ?? Feed() }

    #if DEBUG
    /// Demo photos for one phone, in the menu bar strip and the Photos
    /// page, with thumbnails drawn here, for screenshots and previews.
    func showDemo(for deviceId: String, count: Int = 60) {
        let cache = PhotoCache(root: storage.recentPhotosRoot, deviceId: deviceId)
        let now = Date()
        var photos: [PhonePhoto] = []
        var thumbnails: [PhonePhoto: URL] = [:]
        for index in 0..<count {
            // Some are videos, with a length, as a camera roll has.
            let isVideo = index % 7 == 2
            let photo = PhonePhoto(path: "/storage/emulated/0/DCIM/Camera/PXL_\(20261208 - index / 6)_\(index).\(isVideo ? "mp4" : "jpg")",
                                   size: 3_000_000, modified: now.addingTimeInterval(-Double(index) * 5400))
            let url = cache.thumbnailURL(for: photo)
            if !FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                var data = DemoPhoto.jpeg(seed: index)
                if isVideo, let source = CGImageSourceCreateWithData(data as CFData, nil),
                   let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                   let video = PhotoThumbnailer.jpegData(image, videoDuration: Double(7 + index * 23)) {
                    data = video
                }
                try? data.write(to: url)
            }
            photos.append(photo)
            thumbnails[photo] = url
        }
        feeds[deviceId] = Feed(photos: Array(photos.prefix(PhotoScan.limit)), thumbnails: thumbnails, lastRefresh: now)
        gallery(for: deviceId).showDemo(photos)
    }

    /// One phone's strip in a given state, such as looking or failed, for
    /// screenshots of the empty states.
    func showFeed(_ feed: Feed, for deviceId: String) {
        feeds[deviceId] = feed
    }
    #endif

    /// Whether the phone's photos are shown anywhere: the setting is on and
    /// so is the phone's Phone Files. Views pass their own `@AppStorage` copy
    /// of the setting, so they redraw when it changes.
    static func isShown(for device: DeviceViewModel, isOn: Bool) -> Bool {
        isOn && device.isPluginEnabled(.sftp)
    }

    /// Whether the phone's photos may be read now: shown, and the phone is
    /// connected.
    func isAvailable(on device: DeviceViewModel) -> Bool {
        device.isConnected && Self.isShown(for: device, isOn: Self.isEnabled(in: storage.defaults))
    }

    /// Whether photos wait for the phone to be on the local network. Over
    /// Tailscale the phone may be on mobile data, where a few screenshots
    /// can cost tens of MB, so they load only when the user asks.
    func waitsForLocalNetwork(_ device: DeviceViewModel) -> Bool {
        device.isViaTailscale && !loadsRemotely.contains(device.id)
    }

    /// Loads the phone's photos over Tailscale too, until Pairfoil quits.
    func allowRemote(_ device: DeviceViewModel) {
        loadsRemotely.insert(device.id)
    }

    /// Loads Anyway in the popover: allows it, and looks at once.
    func loadRemotely(_ device: DeviceViewModel) {
        allowRemote(device)
        refresh(device)
    }

    // MARK: - Folders

    /// The phone's folders that Photos reads: Camera and Screenshots until
    /// the user chooses otherwise in Settings › Devices.
    func folders(for deviceId: String) -> PhotoFolderChoice {
        _ = folderRevision
        if let choice = folderChoices[deviceId] { return choice }
        let choice = PhotoFolderChoice.load(for: deviceId, from: storage.defaults)
        folderChoices[deviceId] = choice
        return choice
    }

    func setFolders(_ choice: PhotoFolderChoice, for deviceId: String) {
        guard choice != folders(for: deviceId) else { return }
        folderChoices[deviceId] = choice
        folderRevision += 1
        choice.save(for: deviceId, in: storage.defaults)
        // The strip looks again at the next opening; the gallery, if open,
        // lists what was added.
        feeds[deviceId]?.lastRefresh = nil
        galleries[deviceId]?.foldersChanged()
    }

    // MARK: - Refreshing the strip

    /// Looks for new photos, unless it did so in the last half minute: the
    /// popover opens often, and each look lists folders on the phone.
    func refreshIfStale(_ device: DeviceViewModel) {
        let feed = feed(for: device.id)
        if let last = feed.lastRefresh, Date().timeIntervalSince(last) < Self.refreshInterval { return }
        refresh(device)
    }

    func refresh(_ device: DeviceViewModel) {
        guard isAvailable(on: device), !waitsForLocalNetwork(device), refreshes[device.id] == nil else { return }
        let deviceId = device.id
        let library = library(for: deviceId)
        let choice = folders(for: deviceId)
        feeds[deviceId, default: Feed()].isRefreshing = true
        refreshes[deviceId] = Task {
            defer {
                // Not once forgotten: Photos turned off and on again may
                // have a new refresh running by now.
                if libraries[deviceId] === library {
                    refreshes[deviceId] = nil
                    feeds[deviceId]?.isRefreshing = false
                }
            }
            do {
                let photos = try await library.scan(choice)
                guard libraries[deviceId] === library else { return } // forgotten meanwhile
                var feed = feeds[deviceId] ?? Feed()
                feed.photos = photos
                feed.lastRefresh = Date()
                feed.problem = nil
                let kept = Set(photos)
                feed.thumbnails = feed.thumbnails.filter { kept.contains($0.key) }
                feeds[deviceId] = feed
                // One at a time, newest first, so the strip fills from the
                // left and the phone's server has one read to answer.
                for photo in photos where feeds[deviceId]?.thumbnails[photo] == nil {
                    guard libraries[deviceId] === library, !Task.isCancelled else { return }
                    guard let url = try? await library.thumbnail(for: photo) else { continue }
                    // Decoded first, so the strip has nothing to read.
                    _ = await ThumbnailImages.load(url)
                    if libraries[deviceId] === library { feeds[deviceId]?.thumbnails[photo] = url }
                }
            } catch {
                guard libraries[deviceId] === library, !(error is CancellationError) else { return }
                PairfoilLog("[Photos] Couldn't list photos: \(error.localizedDescription)")
                feeds[deviceId, default: Feed()].problem = error.localizedDescription
                // Try again at the next opening rather than in half a minute.
                feeds[deviceId]?.lastRefresh = nil
            }
        }
    }

    /// The phone's photo library, shared by the strip, the Photos page and
    /// Settings, so they share one session and one cache of listings.
    func library(for deviceId: String) -> PhotoLibrary {
        if let library = libraries[deviceId] { return library }
        let library = PhotoLibrary(
            source: SFTPTransport(deviceId: deviceId, plugin: PairfoilService.shared.sftpPlugin),
            cache: PhotoCache(root: storage.recentPhotosRoot, deviceId: deviceId)
        )
        libraries[deviceId] = library
        return library
    }

    /// How many photos the phone's Photos page has listed, once it has; nil
    /// before, so the sidebar doesn't start a listing of its own.
    func photoCount(for deviceId: String) -> Int? {
        guard let gallery = galleries[deviceId], !gallery.photos.isEmpty else { return nil }
        return gallery.photos.count
    }

    /// The phone's Photos page: kept while Pairfoil runs, so going back to
    /// it shows what was there at once while it looks for new photos.
    func gallery(for deviceId: String) -> PhotoGallery {
        if let gallery = galleries[deviceId] { return gallery }
        let gallery = PhotoGallery(deviceId: deviceId, library: library(for: deviceId)) { [weak self] in
            self?.folders(for: deviceId) ?? PhotoFolderChoice()
        }
        galleries[deviceId] = gallery
        return gallery
    }

    // MARK: - Whole photos

    /// The whole photo, fetched with its progress shown on its thumbnail.
    func file(for photo: PhonePhoto, on deviceId: String,
              progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let library = library(for: deviceId)
        if fetching[photo] == nil { fetching[photo] = 0 }
        defer { fetching[photo] = nil }
        return try await library.file(for: photo) { [weak self] fraction in
            progress?(fraction)
            Task { @MainActor in
                // Only steps of 2 % redraw the thumbnail's ring.
                if let self, let current = self.fetching[photo], fraction - current >= 0.02 || fraction >= 1 {
                    self.fetching[photo] = fraction
                }
            }
        }
    }

    /// Runs an action that needs the whole photo, saying in the popover
    /// why it failed if it does.
    private func withFile(_ photo: PhonePhoto, on deviceId: String, _ action: @escaping (URL) async throws -> Void) {
        Task {
            do {
                try await action(try await file(for: photo, on: deviceId))
            } catch is CancellationError {
            } catch {
                PairfoilLog("[Photos] Couldn't get a photo: \(error.localizedDescription)")
                feeds[deviceId, default: Feed()].problem = String(localized: "Couldn't get \(photo.name) from the phone. \(error.localizedDescription)")
            }
        }
    }

    func copy(_ photo: PhonePhoto, on deviceId: String) {
        withFile(photo, on: deviceId) { url in await Self.writeToPasteboard([(photo, url)]) }
    }

    func save(_ photo: PhonePhoto, on deviceId: String) {
        withFile(photo, on: deviceId) { url in
            _ = try await RecentPhotos.shared.saveCopies([(photo, url)], from: deviceId)
        }
    }

    func open(_ photo: PhonePhoto, on deviceId: String) {
        withFile(photo, on: deviceId) { url in Self.open([url]) }
    }

    /// Shows the saved copy in Finder.
    func showInFinder(_ photo: PhonePhoto) {
        guard let url = savedCopy(of: photo) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// The copy saved this run, if it's still there.
    func savedCopy(of photo: PhonePhoto) -> URL? {
        saved[photo].flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// Puts photos on the clipboard: as files for Finder and Mail, and a
    /// single photo also as a picture for apps that take one.
    static func writeToPasteboard(_ photos: [(photo: PhonePhoto, url: URL)]) async {
        var picture: [(type: UTType, data: Data)] = []
        if photos.count == 1, let (photo, url) = photos.first, !photo.isVideo {
            picture = await Task.detached { pictureData(of: photo, at: url) }.value
        }
        let items = photos.map { _, url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            for (type, data) in picture { item.setData(data, forType: NSPasteboard.PasteboardType(type.identifier)) }
            return item
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items)
    }

    /// The photo as a picture for the clipboard: its own bytes, and a TIFF
    /// for apps that don't read HEIC or WebP. Off the main thread: making
    /// the TIFF decodes the whole photo.
    nonisolated static func pictureData(of photo: PhonePhoto, at url: URL) -> [(type: UTType, data: Data)] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let type = photo.contentType
        guard !type.conforms(to: .jpeg), !type.conforms(to: .png),
              let tiff = NSImage(data: data)?.tiffRepresentation else { return [(type, data)] }
        return [(type, data), (.tiff, tiff)]
    }

    /// Saves copies where files from this phone go, dated as on the phone.
    /// Returns where they went.
    func saveCopies(_ photos: [(photo: PhonePhoto, url: URL)], from deviceId: String) async throws -> [URL] {
        let name = TrustStore.shared.pairedDevice(for: deviceId)?.deviceName ?? "Phone"
        let folder = DownloadFolder.shared.folderForReceivedFile(deviceId: deviceId, deviceName: name)
        var destinations: [URL] = []
        for (photo, url) in photos {
            let destination = try await Task.detached {
                // Copied beside its destination first, so the name is taken
                // only by a complete file.
                let temporary = folder.appendingPathComponent(".pairfoil-photo-\(UUID().uuidString).part", isDirectory: false)
                try FileManager.default.copyItem(at: url, to: temporary)
                try? FileManager.default.setAttributes([.modificationDate: photo.modified, .creationDate: photo.modified],
                                                       ofItemAtPath: temporary.path)
                do {
                    return try SafeFilename.moveToUniqueURL(temporary, in: folder, for: photo.name)
                } catch {
                    try? FileManager.default.removeItem(at: temporary)
                    throw error
                }
            }.value
            saved[photo] = destination
            destinations.append(destination)
        }
        return destinations
    }

    /// Opens files in their apps, Preview or QuickTime Player as a rule;
    /// several of one kind in one go, so Preview shows them in one window.
    static func open(_ urls: [URL]) {
        guard let first = urls.first else { return }
        if urls.count > 1, let app = NSWorkspace.shared.urlForApplication(toOpen: first) {
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            for url in urls { NSWorkspace.shared.open(url) }
        }
    }

    /// What a dragged thumbnail carries: the photo as a file, fetched from
    /// the phone when it's dropped if it hasn't been already.
    func itemProvider(for photo: PhonePhoto, on deviceId: String) -> NSItemProvider {
        let cached = PhotoCache(root: storage.recentPhotosRoot, deviceId: deviceId).fileURL(for: photo)
        if FileManager.default.fileExists(atPath: cached.path), let provider = NSItemProvider(contentsOf: cached) {
            return provider
        }
        let provider = NSItemProvider()
        provider.suggestedName = photo.name
        provider.registerFileRepresentation(forTypeIdentifier: photo.contentType.identifier, fileOptions: [],
                                            visibility: .all) { @Sendable completion in
            let progress = Progress(totalUnitCount: 1)
            Task { @MainActor in
                do {
                    let url = try await RecentPhotos.shared.file(for: photo, on: deviceId)
                    completion(url, false, nil)
                } catch {
                    completion(nil, false, error)
                }
                progress.completedUnitCount = 1
            }
            return progress
        }
        return provider
    }

    // MARK: - Forgetting

    /// The phone was unpaired: its photos are forgotten and its cache removed.
    func forget(_ deviceId: String) {
        refreshes.removeValue(forKey: deviceId)?.cancel()
        let photos = Set(feeds[deviceId]?.photos ?? []).union(galleries[deviceId]?.allPhotos ?? [])
        feeds[deviceId] = nil
        loadsRemotely.remove(deviceId)
        folderChoices[deviceId] = nil
        saved = saved.filter { !photos.contains($0.key) }
        galleries.removeValue(forKey: deviceId)?.stop()
        let library = libraries.removeValue(forKey: deviceId)
        let cache = PhotoCache(root: storage.recentPhotosRoot, deviceId: deviceId)
        Task {
            await library?.shutDown()
            cache.clear()
        }
    }

    /// Photos was turned off: every phone's photos are forgotten and the
    /// cache emptied, so nothing from the camera roll stays on the Mac. The
    /// folders chosen are kept, for turning it on again.
    func turnOff() {
        for deviceId in Set(libraries.keys).union(feeds.keys).union(galleries.keys) { forget(deviceId) }
        let root = storage.recentPhotosRoot
        Task.detached { try? FileManager.default.removeItem(at: root) }
    }
}
