//
//  PhotoGalleryTests.swift
//  PairfoilTests
//
//  The Photos page without a phone: which folders are read and offered,
//  albums, date sections, how far the grid reaches, selection, fetching
//  several photos with Cancel, the thumbnail queue and the cache's caps.
//

import Foundation
import Testing
@testable import Pairfoil

/// A phone's storage in memory. A download of a path in `slow` runs until
/// it's cancelled, like a large video on a slow link.
private actor FakeGalleryPhone: PhonePhotoSource {
    var roots = ["/storage/emulated/0"]
    var folders: [String: [RemoteFile]] = [:]
    var contents: [String: Data] = [:]
    var slow = Set<String>()
    private(set) var listings: [String] = []
    private(set) var cancelledDownloads = 0
    /// Folders whose listing waits until `releaseListing`, like a large
    /// one on a slow link. Cancelling doesn't hurry it.
    private var heldListings = Set<String>()
    private var lingers = false

    func setFolder(_ path: String, _ files: [RemoteFile]) { folders[path] = files }
    func setContents(_ path: String, _ data: Data) { contents[path] = data }
    func setSlow(_ path: String) { slow.insert(path) }
    func setFast(_ path: String) { slow.remove(path) }
    func holdListing(_ path: String) { heldListings.insert(path) }
    func releaseListing(_ path: String) { heldListings.remove(path) }
    /// A cancelled download takes until `stopLingering` to end.
    func startLingering() { lingers = true }
    func stopLingering() { lingers = false }

    /// Sleeps even in a cancelled task.
    private func pause() async {
        await Task.detached { try? await Task.sleep(for: .milliseconds(5)) }.value
    }

    func storageRoots() async throws -> [String] { roots }

    func info(_ path: String) async throws -> RemoteFile {
        guard folders[path] != nil else { throw SFTPError.noSuchFile }
        return RemoteFile(path: path, name: (path as NSString).lastPathComponent, isDirectory: true, size: 0,
                          modified: Date(timeIntervalSince1970: 1))
    }

    func list(_ path: String, progress: (@Sendable (Int) -> Void)?) async throws -> [RemoteFile] {
        guard let files = folders[path] else { throw SFTPError.noSuchFile }
        listings.append(path)
        while heldListings.contains(path) { await pause() }
        // Two replies, as SFTP sends a long listing in batches.
        progress?(files.count / 2)
        progress?(files.count)
        return files
    }

    func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        throw SFTPError.noSuchFile
    }

    func download(_ path: String, to fileDescriptor: Int32) async throws {
        if slow.contains(path) {
            _ = Data(repeating: 7, count: 1000).withUnsafeBytes { Darwin.pwrite(fileDescriptor, $0.baseAddress, 1000, 0) }
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            cancelledDownloads += 1
            while lingers { await pause() }
            throw CancellationError()
        }
        guard let data = contents[path] else { throw SFTPError.noSuchFile }
        _ = data.withUnsafeBytes { Darwin.pwrite(fileDescriptor, $0.baseAddress, data.count, 0) }
    }

    func close() async {}
}

private func entry(_ folder: String, _ name: String, _ seconds: TimeInterval = 100, directory: Bool = false) -> RemoteFile {
    RemoteFile(path: joinPath(folder, name), name: name, isDirectory: directory, size: directory ? 0 : 1000,
               modified: Date(timeIntervalSince1970: seconds))
}

private func photo(_ seconds: TimeInterval, _ name: String = UUID().uuidString + ".jpg", size: Int64 = 1000) -> PhonePhoto {
    PhonePhoto(path: "/storage/emulated/0/DCIM/Camera/\(name)", size: size, modified: Date(timeIntervalSince1970: seconds))
}

private func temporaryRoot() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilGallery-\(UUID().uuidString)", isDirectory: true)
}

struct PhotoGalleryTests {
    static let volume = "/storage/emulated/0"

    // MARK: - Chosen folders

    @Test func startsWithCameraAndScreenshots() {
        let choice = PhotoFolderChoice()
        #expect(choice.folders == ["DCIM/Camera", "Pictures/Screenshots"])
        #expect(choice.contains("DCIM/Camera"))
        #expect(choice.contains("dcim/camera/"))
        #expect(!choice.contains("Download"))
        #expect(PhotoAlbum.albums(for: choice).map(\.name) == [PhotoAlbum.all.name, "Camera", "Screenshots"])
    }

    @Test func bothScreenshotFoldersAreOneEntry() {
        var choice = PhotoFolderChoice(folders: [])
        choice.add("DCIM/Screenshots")
        choice.add("Pictures/Screenshots")
        #expect(choice.folders == [PhotoFolderChoice.screenshots])
        #expect(choice.contains("DCIM/Screenshots"))
        let folders = PhotoFolderChoice.absolute(PhotoFolderChoice.screenshots, roots: [Self.volume])
        #expect(Set(folders) == ["\(Self.volume)/Pictures/Screenshots", "\(Self.volume)/DCIM/Screenshots"])
        // Turning off either path turns off the one entry.
        choice.remove("DCIM/Screenshots")
        #expect(choice.folders.isEmpty)
    }

    @Test func addsAndRemovesFoldersAndKeepsThemPerPhone() throws {
        let suite = "PairfoilTests.PhotoFolders.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var choice = PhotoFolderChoice.load(for: "phone", from: defaults)
        #expect(choice == PhotoFolderChoice())
        choice.add("/Pictures/WhatsApp/")
        choice.add("pictures/whatsapp") // the same folder: Android's storage ignores case
        choice.set("DCIM/Camera", chosen: false)
        #expect(choice.folders == ["Pictures/Screenshots", "Pictures/WhatsApp"])
        choice.save(for: "phone", in: defaults)

        #expect(PhotoFolderChoice.load(for: "phone", from: defaults).folders == ["Pictures/Screenshots", "Pictures/WhatsApp"])
        #expect(PhotoFolderChoice.load(for: "other", from: defaults) == PhotoFolderChoice())
        // Even an empty choice is kept: none is not the defaults.
        PhotoFolderChoice(folders: []).save(for: "other", in: defaults)
        #expect(PhotoFolderChoice.load(for: "other", from: defaults).folders.isEmpty)

        // Unpairing forgets it.
        PairfoilService.removeStoredDefaults(of: "phone", in: defaults)
        #expect(PhotoFolderChoice.load(for: "phone", from: defaults) == PhotoFolderChoice())
        #expect(PhotoFolderChoice.load(for: "other", from: defaults).folders.isEmpty)
    }

    @Test func pathsAreRelativeToTheirVolume() {
        let roots = [Self.volume, "/storage/1234-ABCD"]
        #expect(PhotoFolderChoice.relative("/storage/1234-ABCD/DCIM/Trips", roots: roots) == "DCIM/Trips")
        #expect(PhotoFolderChoice.relative("\(Self.volume)/DCIM/Screenshots", roots: roots) == PhotoFolderChoice.screenshots)
        #expect(PhotoFolderChoice.relative(Self.volume, roots: roots) == nil)
        #expect(PhotoFolderChoice.relative("/elsewhere/DCIM", roots: roots) == nil)
    }

    @Test func albumsOfTheSameNameSayWhereTheyAre() {
        let albums = PhotoAlbum.albums(for: PhotoFolderChoice(folders: ["DCIM/Edited", "Pictures/Edited", "Download"]))
        #expect(albums.map(\.name) == [PhotoAlbum.all.name, "Edited (DCIM)", "Edited (Pictures)", "Download"])
        #expect(albums.first?.isAll == true)
    }

    // MARK: - Finding folders

    @Test func findsThePhonesPictureFoldersFromItsListings() async throws {
        let phone = FakeGalleryPhone()
        let dcim = "\(Self.volume)/DCIM", pictures = "\(Self.volume)/Pictures"
        await phone.setFolder(dcim, [
            entry(dcim, "Camera", directory: true),
            entry(dcim, "Screenshots", directory: true),
            entry(dcim, ".thumbnails", directory: true),
            entry(dcim, "Restored", directory: true),
        ])
        await phone.setFolder(pictures, [
            entry(pictures, "Screenshots", directory: true),
            entry(pictures, "WhatsApp", directory: true),
            entry(pictures, "loose.jpg"),
        ])
        await phone.setFolder("\(Self.volume)/Download", [])
        await phone.setFolder("\(Self.volume)/Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Images", [])
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PhotoLibrary(source: phone, cache: PhotoCache(root: root, deviceId: "phone"))

        let found = try await library.foundFolders()
        #expect(found == [
            "DCIM/Camera", "Pictures/Screenshots", // the defaults first; both screenshot folders as one
            "Download", "Pictures", "DCIM/Restored", "Pictures/WhatsApp", // then by name
            "Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Images",
        ])
        #expect(!found.contains { $0.contains(".thumbnails") })
    }

    @Test func theStripReadsOnlyTheChosenFolders() async throws {
        let phone = FakeGalleryPhone()
        let camera = "\(Self.volume)/DCIM/Camera", download = "\(Self.volume)/Download"
        await phone.setFolder(camera, [entry(camera, "a.jpg", 10)])
        await phone.setFolder(download, [entry(download, "meme.jpg", 50)])
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PhotoLibrary(source: phone, cache: PhotoCache(root: root, deviceId: "phone"))

        #expect(try await library.scan(PhotoFolderChoice()).map(\.name) == ["a.jpg"])
        #expect(!(await phone.listings.contains(download)))
        var choice = PhotoFolderChoice()
        choice.add("Download")
        #expect(try await library.scan(choice).map(\.name) == ["meme.jpg", "a.jpg"])
        choice.remove("DCIM/Camera")
        #expect(try await library.scan(choice).map(\.name) == ["meme.jpg"])
    }

    @Test func listingReportsHowFarItGot() async throws {
        let phone = FakeGalleryPhone()
        let camera = "\(Self.volume)/DCIM/Camera"
        await phone.setFolder(camera, (0..<10).map { entry(camera, "\($0).jpg", Double($0)) })
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PhotoLibrary(source: phone, cache: PhotoCache(root: root, deviceId: "phone"))
        let counts = Counts()
        let photos = try await library.photos(in: camera) { counts.append($0) }
        #expect(photos.count == 10)
        #expect(counts.values == [5, 10])
        #expect(await library.lastCount(of: camera) == 10)
    }

    // MARK: - Folders changed while the page is open

    @MainActor
    @Test(.timeLimit(.minutes(1))) func aFolderAddedWhileThePageIsOpenIsListed() async throws {
        let phone = FakeGalleryPhone()
        let camera = "\(Self.volume)/DCIM/Camera", download = "\(Self.volume)/Download"
        await phone.setFolder(camera, [entry(camera, "a.jpg", 10)])
        await phone.setFolder(download, [entry(download, "meme.jpg", 50)])
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var choice = PhotoFolderChoice()
        let gallery = PhotoGallery(deviceId: "phone", library: PhotoLibrary(source: phone, cache: PhotoCache(root: root, deviceId: "phone"))) { choice }

        gallery.appeared()
        #expect(try await eventually { !gallery.isRefreshing })
        #expect(gallery.photos.map(\.name) == ["a.jpg"])

        choice.add("Download")
        gallery.foldersChanged()
        #expect(try await eventually { gallery.photos.map(\.name) == ["meme.jpg", "a.jpg"] })

        // And one taken away goes at once.
        choice.remove("Download")
        gallery.foldersChanged()
        #expect(gallery.photos.map(\.name) == ["a.jpg"])
        gallery.disappeared()
    }

    /// The refresh stopped by a change ends while the next one is running,
    /// and must not mark that one as done or put back what was removed.
    @MainActor
    @Test(.timeLimit(.minutes(1))) func aStoppedRefreshLeavesTheNextOneAlone() async throws {
        let phone = FakeGalleryPhone()
        let camera = "\(Self.volume)/DCIM/Camera", download = "\(Self.volume)/Download"
        await phone.setFolder(camera, [entry(camera, "a.jpg", 10)])
        await phone.setFolder(download, [entry(download, "meme.jpg", 50)])
        await phone.holdListing(download)
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var choice = PhotoFolderChoice(folders: ["Download"])
        let gallery = PhotoGallery(deviceId: "phone", library: PhotoLibrary(source: phone, cache: PhotoCache(root: root, deviceId: "phone"))) { choice }
        gallery.appeared()
        for _ in 0..<400 where await phone.listings.isEmpty { try await Task.sleep(for: .milliseconds(5)) }

        // Swapped for Camera, whose listing is held too, while Download's comes.
        await phone.holdListing(camera)
        choice = PhotoFolderChoice(folders: ["DCIM/Camera"])
        gallery.foldersChanged()
        for _ in 0..<400 where await !phone.listings.contains(camera) { try await Task.sleep(for: .milliseconds(5)) }
        await phone.releaseListing(download)
        try await Task.sleep(for: .milliseconds(100))
        #expect(gallery.isRefreshing)
        #expect(gallery.photos.isEmpty)

        await phone.releaseListing(camera)
        #expect(try await eventually { !gallery.isRefreshing })
        #expect(gallery.photos.map(\.name) == ["a.jpg"])
        gallery.disappeared()
    }

    // MARK: - Date sections

    @Test func groupsByTodayYesterdayWeekdayAndMonth() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15)))
        func at(_ day: Int, _ month: Int = 12, _ hour: Int = 10, year: Int = 2026) -> PhonePhoto {
            let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
            return PhonePhoto(path: "/p/\(day)-\(month)-\(year)-\(hour).jpg", size: 1, modified: date)
        }
        let photos = [
            PhonePhoto(path: "/p/future.jpg", size: 1, modified: now.addingTimeInterval(3600)), // a phone clock ahead
            at(8, 12, 12), at(8, 12, 1),
            at(7),
            at(5), at(3),
            at(1), at(30, 11), at(2, 11),
            at(31, 12, year: 2025),
        ].sorted(by: PhonePhoto.newestFirst)
        let sections = PhotoSections.sections(photos, now: now, calendar: calendar)
        #expect(sections.map(\.period) == [
            .today, .yesterday,
            .day(calendar.startOfDay(for: at(5).modified)), .day(calendar.startOfDay(for: at(3).modified)),
            .month(year: 2026, month: 12), .month(year: 2026, month: 11), .month(year: 2025, month: 12),
        ])
        #expect(sections.map(\.range.count) == [3, 1, 1, 1, 1, 2, 1])
        #expect(sections.first?.range.lowerBound == 0 && sections.last?.range.upperBound == photos.count)
        // Only as far as the grid reaches.
        #expect(PhotoSections.sections(photos, count: 4, now: now, calendar: calendar).map(\.range) == [0..<3, 3..<4])
        #expect(PhotoSections.title(of: .today) == String(localized: "Today"))
    }

    // MARK: - Paging

    @Test func theGridGrowsAsTheEndComesIntoView() {
        let page = PhotoPaging.pageSize
        var paging = PhotoPaging(total: 1000)
        #expect(paging.shown == page)
        let result1 = paging.appeared(index: 10, total: 1000)
        #expect(!result1)
        let result2 = paging.appeared(index: page - page / 2, total: 1000)
        #expect(result2)
        #expect(paging.shown == 2 * page)
        // Never past the end.
        var short = PhotoPaging(total: page + 5)
        let result3 = short.appeared(index: page - 1, total: page + 5)
        #expect(result3)
        #expect(short.shown == page + 5)
        let result4 = short.appeared(index: page + 4, total: page + 5)
        #expect(!result4)
        // Jumping ahead with the keyboard.
        let result5 = paging.reveal(index: 950, total: 1000)
        #expect(result5)
        #expect(paging.shown == 1000)
        let result6 = paging.reveal(index: 10, total: 1000)
        #expect(!result6)
        // An album that shrinks.
        paging.update(total: 40)
        #expect(paging.shown == 40)
        paging.update(total: 5000)
        #expect(paging.shown == page)
        #expect(PhotoPaging(total: 0).shown == 0)
    }

    // MARK: - Selection

    @Test func selectsAsFinderDoes() {
        let order = (0..<10).map { photo(Double(100 - $0), "\($0).jpg") }
        var selection = PhotoSelection()

        selection.click(order[2])
        #expect(selection.selected == [order[2]])
        selection.extend(to: order[5], in: order)
        #expect(selection.selected == Set(order[2...5]))
        // Shift-clicking again moves the run's end, from the same anchor.
        selection.extend(to: order[0], in: order)
        #expect(selection.selected == Set(order[0...2]))

        // ⌘-click adds one, and a run from it adds to what's there.
        selection.toggle(order[8])
        #expect(selection.selected == Set(order[0...2]).union([order[8]]))
        selection.extend(to: order[9], in: order)
        #expect(selection.selected == Set(order[0...2]).union(order[8...9]))
        // ⌘-click takes one away.
        selection.toggle(order[1])
        #expect(!selection.contains(order[1]))
        #expect(selection.count == 4)

        // A plain click starts again.
        selection.click(order[4])
        #expect(selection.selected == [order[4]])
        #expect(selection.ordered(in: order) == [order[4]])
    }

    @Test func movesWithTheArrowKeys() {
        let order = (0..<10).map { photo(Double(100 - $0), "\($0).jpg") }
        var selection = PhotoSelection()
        let result7 = selection.move(by: 1, in: order, extending: false)
        #expect(result7 == order[0])
        #expect(selection.move(by: 4, in: order, extending: false) == order[4]) // down a row of 4
        #expect(selection.selected == [order[4]])
        let result8 = selection.move(by: 1, in: order, extending: true)
        #expect(result8 == order[5])
        let result9 = selection.move(by: 1, in: order, extending: true)
        #expect(result9 == order[6])
        #expect(selection.selected == Set(order[4...6]))
        // Back past the anchor: the run turns round.
        selection.move(by: -4, in: order, extending: true)
        #expect(selection.selected == Set(order[2...4]))
        // Stops at the ends.
        let result10 = selection.move(by: -100, in: order, extending: false)
        #expect(result10 == order[0])
        let result11 = selection.move(by: 100, in: order, extending: false)
        #expect(result11 == order[9])
        var empty = PhotoSelection()
        let result12 = empty.move(by: 1, in: [], extending: false)
        #expect(result12 == nil)
    }

    @Test func selectAllAndKeepOnlyWhatsLeft() {
        let order = (0..<5).map { photo(Double(100 - $0), "\($0).jpg") }
        var selection = PhotoSelection()
        selection.selectAll(order)
        #expect(selection.count == 5)
        #expect(selection.focus == order[0])
        selection.keep(only: Set(order[0...1]))
        #expect(selection.selected == Set(order[0...1]))
        selection.clear()
        #expect(selection.isEmpty && selection.focus == nil)
    }

    // MARK: - Fetching several

    @Test func batchProgressGoesByBytes() {
        #expect(PhotoBatch.fraction(sizes: [100, 300], done: 0, current: 0) == 0)
        #expect(PhotoBatch.fraction(sizes: [100, 300], done: 1, current: 0) == 0.25)
        #expect(PhotoBatch.fraction(sizes: [100, 300], done: 1, current: 0.5) == 0.625)
        #expect(PhotoBatch.fraction(sizes: [100, 300], done: 2, current: 0) == 1)
        #expect(PhotoBatch.fraction(sizes: [], done: 0, current: 0) == 1)
    }

    @MainActor
    @Test func batchFetchesInOrderAndCancelStopsIt() async throws {
        let photos = [photo(3, "a.jpg", size: 100), photo(2, "b.jpg", size: 100), photo(1, "c.jpg", size: 200)]
        let done = PhotoBatch(purpose: .save, photos: photos)
        let urls = try await done.run { photo, progress in
            progress(0.5)
            return URL(fileURLWithPath: "/tmp/\(photo.name)")
        }
        #expect(urls.map(\.lastPathComponent) == ["a.jpg", "b.jpg", "c.jpg"])
        #expect(done.done == 3 && done.fraction == 1)

        let batch = PhotoBatch(purpose: .copy, photos: photos)
        let started = Counts()
        let run = Task { @MainActor in
            try await batch.run { photo, _ in
                started.append(1)
                if photo.name == "b.jpg" {
                    // A large one, still coming when Cancel is pressed.
                    while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
                    throw CancellationError()
                }
                return URL(fileURLWithPath: "/tmp/\(photo.name)")
            }
        }
        while started.values.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        batch.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(batch.done == 1)
        #expect(batch.isCancelled)
        #expect(started.values.count == 2) // c.jpg never started
        #expect(batch.fraction == 0.25)
    }

    @Test func cancellingAFetchStopsItsDownload() async throws {
        let phone = FakeGalleryPhone()
        let big = PhonePhoto(path: "\(Self.volume)/DCIM/Camera/v.mp4", size: 500_000_000, modified: Date())
        await phone.setSlow(big.path)
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = PhotoCache(root: root, deviceId: "phone")
        let library = PhotoLibrary(source: phone, cache: cache)

        let fetch = Task { try await library.file(for: big) }
        try await Task.sleep(for: .milliseconds(50))
        fetch.cancel()
        await #expect(throws: CancellationError.self) { try await fetch.value }
        for _ in 0..<200 where await phone.cancelledDownloads == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await phone.cancelledDownloads == 1)
        #expect(cache.existing(cache.fileURL(for: big)) == nil)
        // Nothing half-written left behind.
        let folder = cache.fileURL(for: big).deletingLastPathComponent()
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).isEmpty)
    }

    /// A thumbnail that scrolled away stops its download; opening the photo
    /// right then must fetch it, not share in the cancelling.
    @Test(.timeLimit(.minutes(1))) func openingAPhotoWhoseFetchWasJustCancelledFetchesItAgain() async throws {
        let phone = FakeGalleryPhone()
        let item = photo(10, "a.png")
        await phone.setContents(item.path, Data("whole".utf8))
        await phone.setSlow(item.path)
        await phone.startLingering()
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PhotoLibrary(source: phone, cache: PhotoCache(root: root, deviceId: "phone"))

        let first = Task { try await library.file(for: item) }
        try await Task.sleep(for: .milliseconds(50))
        first.cancel()
        for _ in 0..<400 where await phone.cancelledDownloads == 0 { try await Task.sleep(for: .milliseconds(5)) }
        await phone.setFast(item.path)

        let second = Task { try await library.file(for: item) }
        try await Task.sleep(for: .milliseconds(50))
        await phone.stopLingering()
        let url = try await second.value
        #expect(try Data(contentsOf: url) == Data("whole".utf8))
        await #expect(throws: CancellationError.self) { try await first.value }
    }

    // MARK: - The thumbnail queue

    @Test func theNewestRequestGoesFirstAndCancelledOnesLeave() async throws {
        let gate = RequestGate(width: 1)
        try await gate.enter() // busy
        let order = Counts()
        var waiters: [Task<Void, Error>] = []
        for index in 1...3 {
            waiters.append(Task {
                try await gate.enter()
                order.append(index)
                await gate.leave()
            })
            // In order, so "newest" means something.
            while await gate.waitingCount < index { try await Task.sleep(for: .milliseconds(2)) }
        }
        // The second scrolls away before its turn.
        waiters[1].cancel()
        await #expect(throws: CancellationError.self) { try await waiters[1].value }
        #expect(await gate.waitingCount == 2)

        await gate.leave()
        try await waiters[0].value
        try await waiters[2].value
        #expect(order.values == [3, 1])
    }

    // MARK: - Cache caps

    @Test func thumbnailsAndWholePhotosHaveCapsOfTheirOwn() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = PhotoCache(root: root, deviceId: "phone")
        let thumbs = (0..<4).map { photo(Double($0), "t\($0).jpg") }
        for (index, item) in thumbs.enumerated() {
            let url = cache.thumbnailURL(for: item)
            try cache.store(Data(repeating: 1, count: 50_000), at: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(index - 100) * 60)],
                                                  ofItemAtPath: url.path)
        }
        let video = photo(9, "v.mp4")
        let videoURL = cache.fileURL(for: video)
        try cache.store(Data(repeating: 2, count: 400_000), at: videoURL)

        // A whole video over the files' cap leaves the thumbnails alone,
        // and stays itself while it's the one just fetched.
        PhotoCache.trim(root: root, area: .files, limit: 100_000, keeping: videoURL)
        #expect(cache.existing(videoURL) != nil)
        #expect(thumbs.allSatisfy { cache.existing(cache.thumbnailURL(for: $0)) != nil })
        PhotoCache.trim(root: root, area: .files, limit: 100_000)
        #expect(cache.existing(videoURL) == nil)

        // Thumbnails over theirs lose the oldest.
        PhotoCache.trim(root: root, area: .thumbnails, limit: 120_000)
        let left = thumbs.filter { cache.existing(cache.thumbnailURL(for: $0)) != nil }
        #expect(left == Array(thumbs.suffix(left.count)))
        #expect(left.count >= 1 && left.count <= 2)
        #expect(PhotoCache.Limits().thumbnails < PhotoCache.Limits().files)
    }
}

/// Values reported from other tasks, in order.
private final class Counts: @unchecked Sendable {
    // @unchecked: every access holds the lock.
    private let lock = NSLock()
    private var stored: [Int] = []

    func append(_ value: Int) { lock.withLock { stored.append(value) } }
    var values: [Int] { lock.withLock { stored } }
}
