//
//  PhotoGallery.swift
//  Pairfoil
//
//  One phone's Photos page: its albums (the chosen folders), the photos of
//  the album shown, newest first, what's selected, and multi-photo actions.
//  Works only while the page is open: opening it lists what changed, and
//  closing it stops the listing and every thumbnail load.
//

import AppKit
import Foundation

@MainActor
@Observable
final class PhotoGallery {
    let deviceId: String

    /// The album shown; All by default.
    var albumID: String = PhotoAlbum.all.id {
        didSet {
            guard albumID != oldValue else { return }
            paging = PhotoPaging()
            rebuild()
        }
    }
    private(set) var albums: [PhotoAlbum] = [PhotoAlbum.all]
    /// Photos in each album, by album ID, once one of its folders is listed.
    private(set) var counts: [String: Int] = [:]
    /// The album's photos, newest first.
    private(set) var photos: [PhonePhoto] = []
    /// Date sections over the part of `photos` the grid holds.
    private(set) var sections: [PhotoSection] = []
    private(set) var paging = PhotoPaging()
    var selection = PhotoSelection()

    private(set) var isRefreshing = false
    /// Whether the page is on screen. Nothing is listed while it isn't.
    private(set) var isVisible = false
    private(set) var lastRefresh: Date?
    /// The folder being listed, for a large folder's progress.
    private(set) var listing: Listing?
    private(set) var problem: String?

    /// The multi-photo action running, if any.
    private(set) var batch: PhotoBatch?
    /// What the last Save wrote, for Show in Finder.
    private(set) var lastSaved: [URL] = []
    /// Files for Quick Look, and the one it shows.
    var quickLookURLs: [URL] = []
    var quickLookURL: URL?

    struct Listing: Equatable {
        let folder: String
        let name: String
        var count: Int
        /// How many entries the folder had last time, if it was listed before.
        let expected: Int?
    }

    @ObservationIgnored private let library: PhotoLibrary
    /// Each listed folder's photos, by absolute path.
    @ObservationIgnored private var byFolder: [String: [PhonePhoto]] = [:]
    /// Which album each listed folder belongs to.
    @ObservationIgnored private var folderAlbum: [String: String] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Which refresh is the current one. One that was stopped can still be
    /// waiting on the phone, and must leave the next one's state alone.
    @ObservationIgnored private var refreshNumber = 0
    /// The phone's chosen folders, read each time: they can change while
    /// the page is open.
    @ObservationIgnored private let chosenFolders: () -> PhotoFolderChoice
    /// Where each photo is in `photos`, so a cell coming into view finds
    /// its place without a search through thousands.
    @ObservationIgnored private var positions: [PhonePhoto: Int] = [:]
    /// Demo photos for screenshots: nothing is listed from a phone.
    @ObservationIgnored private var isDemo = false

    #if DEBUG
    /// Fills the gallery with `photos`, spread over its albums, for
    /// screenshots and previews.
    func showDemo(_ photos: [PhonePhoto], isRefreshing: Bool = false) {
        isDemo = true
        self.isRefreshing = isRefreshing
        let folders = albums.filter { $0 != .all }.map(\.id)
        guard !folders.isEmpty else { return }
        byFolder = [:]
        folderAlbum = [:]
        for (index, photo) in photos.enumerated() {
            let folder = folders[index % folders.count]
            byFolder[folder, default: []].append(photo)
            folderAlbum[folder] = folder
        }
        lastRefresh = Date()
        rebuild()
    }
    #endif

    init(deviceId: String, library: PhotoLibrary, chosenFolders: @escaping () -> PhotoFolderChoice) {
        self.deviceId = deviceId
        self.library = library
        self.chosenFolders = chosenFolders
        albums = PhotoAlbum.albums(for: chosenFolders())
    }

    /// Every photo listed, in any album, for forgetting what was saved.
    var allPhotos: [PhonePhoto] { byFolder.values.flatMap { $0 } }

    var album: PhotoAlbum { albums.first { $0.id == albumID } ?? .all }

    // MARK: - Refreshing

    /// Looks for new photos in every chosen folder: a stat each, and a new
    /// listing only of those whose date moved. Runs until done or `stop`.
    func refresh() {
        guard isVisible, refreshTask == nil, !isDemo else { return }
        refreshNumber += 1
        let number = refreshNumber
        isRefreshing = true
        refreshTask = Task { [weak self] in
            await self?.run()
            guard let self, refreshNumber == number else { return }
            refreshTask = nil
            isRefreshing = false
            listing = nil
        }
    }

    /// The page opened: looks for new photos.
    func appeared() {
        isVisible = true
        refresh()
    }

    /// The page closed: nothing more is fetched.
    func disappeared() {
        isVisible = false
        stop()
    }

    /// The page closed, or the phone went: nothing more is fetched.
    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        refreshNumber += 1
        isRefreshing = false
        listing = nil
    }

    /// Settings › Devices changed the folders: lists the new ones now if
    /// the page is open, else at its next opening.
    func foldersChanged() {
        let choice = chosenFolders()
        albums = PhotoAlbum.albums(for: choice)
        // A folder turned off leaves All at once, not at the next look.
        folderAlbum = folderAlbum.filter { choice.folders.contains($0.value) }
        byFolder = byFolder.filter { folderAlbum[$0.key] != nil }
        if !albums.contains(where: { $0.id == albumID }) { albumID = PhotoAlbum.all.id }
        // Also when nothing was running: a folder just added is listed now,
        // not at the page's next opening.
        stop()
        refresh()
        rebuild()
    }

    /// One refresh. Stopped, it changes nothing more: each wait on the phone
    /// is followed by a check.
    private func run() async {
        let choice = chosenFolders()
        albums = PhotoAlbum.albums(for: choice)
        // The last listing at once, from disk; the phone is asked for
        // changes after.
        if byFolder.isEmpty, let saved = await library.savedListings(), !Task.isCancelled {
            for album in choice.folders {
                for folder in PhotoFolderChoice.absolute(album, roots: saved.roots) {
                    guard let photos = saved.photos[folder] else { continue }
                    byFolder[folder] = photos
                    folderAlbum[folder] = album
                }
            }
            rebuild()
        }
        do {
            try Task.checkCancellation()
            let roots = try await library.roots()
            // The album on screen first, so it fills before the others.
            let ordered = choice.folders.filter { $0 == albumID } + choice.folders.filter { $0 != albumID }
            var listed = Set<String>()
            for album in ordered {
                for folder in PhotoFolderChoice.absolute(album, roots: roots) {
                    let expected = await library.lastCount(of: folder)
                    try Task.checkCancellation()
                    listed.insert(folder)
                    listing = Listing(folder: folder, name: PhotoFolderChoice.displayName(album), count: 0,
                                      expected: expected)
                    do {
                        let found = try await library.photos(in: folder) { count in
                            Task { @MainActor in
                                if self.listing?.folder == folder { self.listing?.count = count }
                            }
                        }
                        try Task.checkCancellation()
                        byFolder[folder] = found
                        folderAlbum[folder] = album
                    } catch is SFTPError {
                        // Stopped, the phone's answer says nothing.
                        try Task.checkCancellation()
                        // Not on this phone: most have only some folders.
                        byFolder[folder] = nil
                        folderAlbum[folder] = album
                    }
                    rebuild()
                }
            }
            try Task.checkCancellation()
            // Folders no longer chosen.
            for folder in byFolder.keys where !listed.contains(folder) { byFolder[folder] = nil }
            folderAlbum = folderAlbum.filter { listed.contains($0.key) }
            lastRefresh = Date()
            problem = nil
            rebuild()
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            PairfoilLog("[Photos] Couldn't list the gallery: \(error.localizedDescription)")
            problem = error.localizedDescription
        }
    }

    /// Works out the album's photos, counts and sections from the listings.
    private func rebuild() {
        var counts: [String: Int] = [:]
        var total = 0
        for (folder, album) in folderAlbum {
            let count = byFolder[folder]?.count ?? 0
            counts[album, default: 0] += count
            total += count
        }
        counts[PhotoAlbum.all.id] = folderAlbum.isEmpty ? nil : total
        if self.counts != counts { self.counts = counts }

        let folders = folderAlbum.filter { albumID.isEmpty || $0.value == albumID }.keys
        var merged: [PhonePhoto] = []
        merged.reserveCapacity(folders.reduce(0) { $0 + (byFolder[$1]?.count ?? 0) })
        for folder in folders { merged += byFolder[folder] ?? [] }
        merged.sort(by: PhonePhoto.newestFirst)
        if merged != photos {
            photos = merged
            positions = Dictionary(photos.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        }
        paging.update(total: photos.count)
        updateSections()
        if !selection.isEmpty { selection.keep(only: Set(photos)) }
    }

    private func updateSections() {
        let sections = PhotoSections.sections(photos, count: paging.shown)
        if sections != self.sections { self.sections = sections }
    }

    // MARK: - The grid

    /// A cell came into view: near the end, the grid grows.
    func cellAppeared(_ photo: PhonePhoto) {
        guard let index = positions[photo] else { return }
        if paging.appeared(index: index, total: photos.count) { updateSections() }
    }

    /// Makes sure the grid holds a photo the keyboard moved to.
    func reveal(_ photo: PhonePhoto) {
        guard let index = positions[photo] else { return }
        if paging.reveal(index: index, total: photos.count) { updateSections() }
    }

    /// The photo's thumbnail, made if needed. Cancelled with the cell's
    /// task when it scrolls away, before costing the phone a read if it
    /// was still waiting its turn.
    func thumbnail(for photo: PhonePhoto) async -> URL? {
        guard let url = try? await library.thumbnail(for: photo) else { return nil }
        // In memory before the cell hears of it, so it draws it at once and
        // VoiceOver can say a video's length.
        _ = await ThumbnailImages.load(url)
        return url
    }

    /// The photo's thumbnail if it's in memory, for a cell coming back into
    /// view to show it from its first frame.
    func thumbnailInMemory(_ photo: PhonePhoto) -> URL? {
        let url = library.cache.thumbnailURL(for: photo)
        return ThumbnailImages.cached(at: url) == nil ? nil : url
    }

    /// The thumbnail if it's already made, without asking the phone.
    func thumbnailURLIfMade(_ photo: PhonePhoto) -> URL? {
        library.cache.existing(library.cache.thumbnailURL(for: photo))
    }

    /// The selection in album order; or the photo right-clicked, if it
    /// isn't selected.
    func targets(for photo: PhonePhoto?) -> [PhonePhoto] {
        if let photo, !selection.contains(photo) { return [photo] }
        return selection.ordered(in: photos)
    }

    // MARK: - Actions

    /// Fetches the photos whole and then copies, saves, opens or Quick
    /// Looks them. One action at a time; Cancel stops it.
    func perform(_ purpose: PhotoBatch.Purpose, on targets: [PhonePhoto]) {
        guard !targets.isEmpty, batch == nil else { return }
        let batch = PhotoBatch(purpose: purpose, photos: targets)
        self.batch = batch
        if purpose == .save { lastSaved = [] }
        let deviceId = deviceId
        Task {
            defer { if self.batch === batch { self.batch = nil } }
            do {
                let urls = try await batch.run { photo, progress in
                    try await RecentPhotos.shared.file(for: photo, on: deviceId, progress: progress)
                }
                let pairs = Array(zip(targets, urls)).map { (photo: $0.0, url: $0.1) }
                switch purpose {
                case .copy: await RecentPhotos.writeToPasteboard(pairs)
                case .save: lastSaved = try await RecentPhotos.shared.saveCopies(pairs, from: deviceId)
                case .open: RecentPhotos.open(urls)
                case .quickLook:
                    quickLookURLs = urls
                    quickLookURL = urls.first
                }
                problem = nil
            } catch is CancellationError {
            } catch {
                PairfoilLog("[Photos] Couldn't fetch photos: \(error.localizedDescription)")
                problem = String(localized: "Couldn't get the photos from the phone. \(error.localizedDescription)")
            }
        }
    }

    func cancelBatch() {
        batch?.cancel()
    }

    func showSavedInFinder() {
        let present = lastSaved.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !present.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(present)
    }

    func dismissSaved() {
        lastSaved = []
    }
}
