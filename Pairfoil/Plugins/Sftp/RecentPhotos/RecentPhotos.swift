//
//  RecentPhotos.swift
//  Pairfoil
//
//  The phone's newest photos and screenshots in the menu bar popover, as
//  ChromeOS Phone Hub shows them, without sending anything from the phone.
//  Off until turned on in Settings › General. Reads the phone's storage
//  over the same SFTP server as the Finder drive, whether or not the drive
//  is on, and only while the phone's Filesystem plugin is on for it.
//

import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
@Observable
final class RecentPhotos {
    static let shared = RecentPhotos()

    /// Settings › General. Off unless turned on: it reads the phone's
    /// camera roll, which someone may not expect a menu bar app to do.
    nonisolated static let settingKey = "pairfoil_menubar_recent_photos"
    /// How often opening the popover looks for new photos, at most.
    nonisolated static let refreshInterval: TimeInterval = 30

    nonisolated static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: settingKey)
    }

    /// What the popover shows for one phone.
    struct Feed: Equatable {
        var photos: [PhonePhoto] = []
        /// Thumbnails made so far, by photo ID.
        var thumbnails: [String: URL] = [:]
        var isRefreshing = false
        var lastRefresh: Date?
        /// Why the last refresh or action failed, if it did.
        var problem: String?
    }

    private(set) var feeds: [String: Feed] = [:]
    /// Whole photos on their way from the phone, by photo ID: the fraction fetched.
    private(set) var fetching: [String: Double] = [:]
    /// Where a photo was saved this run, by photo ID, for Show in Finder.
    private(set) var saved: [String: URL] = [:]
    /// Phones whose photos the user chose to load over Tailscale this run.
    private(set) var loadsRemotely = Set<String>()

    @ObservationIgnored private var libraries: [String: PhotoLibrary] = [:]
    @ObservationIgnored private var refreshes: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let storage: DeviceStorage

    init(storage: DeviceStorage = .standard) {
        self.storage = storage
    }

    func feed(for deviceId: String) -> Feed { feeds[deviceId] ?? Feed() }

    /// Whether the phone's photos may be read now: the setting is on, the
    /// phone is connected, and its Filesystem plugin is on.
    func isAvailable(on device: DeviceViewModel) -> Bool {
        Self.isEnabled(in: storage.defaults) && device.isConnected && device.isPluginEnabled(.sftp)
    }

    /// Whether photos wait for the phone to be on the local network. Over
    /// Tailscale the phone may be on mobile data, where a few screenshots
    /// can cost tens of MB, so they load only when the user asks.
    func waitsForLocalNetwork(_ device: DeviceViewModel) -> Bool {
        device.isViaTailscale && !loadsRemotely.contains(device.id)
    }

    /// Loads the phone's photos over Tailscale too, until Pairfoil quits.
    func loadRemotely(_ device: DeviceViewModel) {
        loadsRemotely.insert(device.id)
        refresh(device)
    }

    // MARK: - Refreshing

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
        feeds[deviceId, default: Feed()].isRefreshing = true
        refreshes[deviceId] = Task {
            defer {
                refreshes[deviceId] = nil
                feeds[deviceId]?.isRefreshing = false
            }
            do {
                let photos = try await library.scan()
                guard libraries[deviceId] === library else { return } // forgotten meanwhile
                var feed = feeds[deviceId] ?? Feed()
                feed.photos = photos
                feed.lastRefresh = Date()
                feed.problem = nil
                let ids = Set(photos.map(\.id))
                feed.thumbnails = feed.thumbnails.filter { ids.contains($0.key) }
                feeds[deviceId] = feed
                // One at a time, newest first, so the strip fills from the
                // left and the phone's server has one read to answer.
                for photo in photos where feeds[deviceId]?.thumbnails[photo.id] == nil {
                    guard libraries[deviceId] === library, !Task.isCancelled else { return }
                    if let url = try? await library.thumbnail(for: photo), libraries[deviceId] === library {
                        feeds[deviceId]?.thumbnails[photo.id] = url
                    }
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

    private func library(for deviceId: String) -> PhotoLibrary {
        if let library = libraries[deviceId] { return library }
        let library = PhotoLibrary(
            source: SFTPTransport(deviceId: deviceId, plugin: PairfoilService.shared.sftpPlugin),
            cache: PhotoCache(root: storage.recentPhotosRoot, deviceId: deviceId)
        )
        libraries[deviceId] = library
        return library
    }

    // MARK: - Whole photos

    /// The whole photo, fetched with its progress shown on its thumbnail.
    func file(for photo: PhonePhoto, on deviceId: String) async throws -> URL {
        let library = library(for: deviceId)
        let id = photo.id
        if fetching[id] == nil { fetching[id] = 0 }
        defer { fetching[id] = nil }
        return try await library.file(for: photo) { [weak self] fraction in
            Task { @MainActor in
                // Only steps of 2 % redraw the thumbnail's ring.
                if let self, let current = self.fetching[id], fraction - current >= 0.02 || fraction >= 1 {
                    self.fetching[id] = fraction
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
                PairfoilLog("[Photos] \(photo.name): \(error.localizedDescription)")
                feeds[deviceId, default: Feed()].problem = String(localized: "Couldn't get \(photo.name) from the phone. \(error.localizedDescription)")
            }
        }
    }

    /// Puts the photo on the clipboard: as a file for Finder and Mail, and
    /// as a picture for apps that take one.
    func copy(_ photo: PhonePhoto, on deviceId: String) {
        withFile(photo, on: deviceId) { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            if !photo.isVideo {
                if let data = try? Data(contentsOf: url) {
                    item.setData(data, forType: NSPasteboard.PasteboardType(photo.contentType.identifier))
                    // Apps that don't read HEIC or WebP read TIFF.
                    if !photo.contentType.conforms(to: .jpeg) && !photo.contentType.conforms(to: .png),
                       let tiff = NSImage(data: data)?.tiffRepresentation {
                        item.setData(tiff, forType: .tiff)
                    }
                }
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([item])
        }
    }

    /// Saves a copy where received files go (Settings › Files), dated as
    /// on the phone.
    func save(_ photo: PhonePhoto, on deviceId: String) {
        withFile(photo, on: deviceId) { url in
            let folder = DownloadFolder.shared.folderForReceivedFile()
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
            RecentPhotos.shared.saved[photo.id] = destination
        }
    }

    /// Opens the photo in its app, Preview or QuickTime Player as a rule.
    func open(_ photo: PhonePhoto, on deviceId: String) {
        withFile(photo, on: deviceId) { url in
            NSWorkspace.shared.open(url)
        }
    }

    /// Shows the saved copy in Finder.
    func showInFinder(_ photo: PhonePhoto) {
        guard let url = savedCopy(of: photo) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// The copy saved this run, if it's still there.
    func savedCopy(of photo: PhonePhoto) -> URL? {
        saved[photo.id].flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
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
        let ids = Set(feeds[deviceId]?.photos.map(\.id) ?? [])
        feeds[deviceId] = nil
        loadsRemotely.remove(deviceId)
        saved = saved.filter { !ids.contains($0.key) }
        let library = libraries.removeValue(forKey: deviceId)
        let cache = PhotoCache(root: storage.recentPhotosRoot, deviceId: deviceId)
        Task {
            await library?.shutDown()
            cache.clear()
        }
    }

    /// Recent Photos was turned off: every phone's photos are forgotten and
    /// the cache emptied, so nothing from the camera roll stays on the Mac.
    func turnOff() {
        for deviceId in Set(libraries.keys).union(feeds.keys) { forget(deviceId) }
        let root = storage.recentPhotosRoot
        Task.detached { try? FileManager.default.removeItem(at: root) }
    }
}
