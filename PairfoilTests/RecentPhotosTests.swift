//
//  RecentPhotosTests.swift
//  PairfoilTests
//
//  Recent Photos without a phone: picking the newest photos from folder
//  listings, the EXIF thumbnail in a JPEG's first bytes, the cache's keys
//  and size cap, and that unpairing or the setting leaves nothing behind.
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Pairfoil

/// A phone's storage in memory, counting what it was asked for.
private actor FakePhotoSource: PhonePhotoSource {
    var roots = ["/storage/emulated/0"]
    var folders: [String: [RemoteFile]] = [:]
    var folderDates: [String: Date] = [:]
    var contents: [String: Data] = [:]
    private(set) var reads: [(path: String, length: Int)] = []
    private(set) var downloads: [String] = []
    private(set) var listings: [String] = []
    private(set) var closes = 0

    func setFolder(_ path: String, _ files: [RemoteFile], date: Date = Date(timeIntervalSince1970: 1)) {
        folders[path] = files
        folderDates[path] = date
    }

    func setContents(_ path: String, _ data: Data) { contents[path] = data }

    func storageRoots() async throws -> [String] { roots }

    func info(_ path: String) async throws -> RemoteFile {
        guard let date = folderDates[path] else { throw SFTPError.noSuchFile }
        return RemoteFile(path: path, name: (path as NSString).lastPathComponent, isDirectory: true, size: 0, modified: date)
    }

    func list(_ path: String, progress: (@Sendable (Int) -> Void)?) async throws -> [RemoteFile] {
        guard let files = folders[path] else { throw SFTPError.noSuchFile }
        listings.append(path)
        progress?(files.count)
        return files
    }

    func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        guard let data = contents[path] else { throw SFTPError.noSuchFile }
        reads.append((path, length))
        let start = Int(min(offset, Int64(data.count)))
        return data.subdata(in: start..<min(data.count, start + length))
    }

    func download(_ path: String, to fileDescriptor: Int32) async throws {
        guard let data = contents[path] else { throw SFTPError.noSuchFile }
        downloads.append(path)
        _ = data.withUnsafeBytes { Darwin.pwrite(fileDescriptor, $0.baseAddress, data.count, 0) }
    }

    func close() async { closes += 1 }
}

private func file(_ folder: String, _ name: String, _ seconds: TimeInterval, size: Int64 = 1000, directory: Bool = false) -> RemoteFile {
    RemoteFile(path: joinPath(folder, name), name: name, isDirectory: directory, size: size,
               modified: Date(timeIntervalSince1970: seconds))
}

/// A photo-sized JPEG (a gradient, so it doesn't compress to nothing) with
/// an EXIF thumbnail, as a camera writes one.
private func cameraJPEG(width: Int = 1600, height: Int = 1200, orientation: Int = 1, thumbnail: Bool = true) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    // Noise, so the photo is large, as a real one is: the thumbnail must
    // come from the first bytes, not from decoding the whole.
    var generator = SystemRandomNumberGenerator()
    for y in stride(from: 0, to: height, by: 8) {
        for x in stride(from: 0, to: width, by: 8) {
            context.setFillColor(red: .random(in: 0...1, using: &generator), green: CGFloat(x) / CGFloat(width),
                                 blue: CGFloat(y) / CGFloat(height), alpha: 1)
            context.fill(CGRect(x: x, y: y, width: 8, height: 8))
        }
    }
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [
        kCGImageDestinationEmbedThumbnail: thumbnail,
        kCGImageDestinationLossyCompressionQuality: 0.9,
        kCGImagePropertyOrientation: orientation,
    ] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

private func temporaryRoot() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilPhotos-\(UUID().uuidString)", isDirectory: true)
}

struct RecentPhotosTests {
    // MARK: - Picking the newest

    @Test func picksTheNewestPhotosAndVideosAcrossFolders() {
        let camera = "/storage/emulated/0/DCIM/Camera"
        let shots = "/storage/emulated/0/Pictures/Screenshots"
        let files = [
            file(camera, "PXL_1.jpg", 100),
            file(camera, "PXL_2.HEIC", 400),
            file(camera, "PXL_3.mp4", 300),
            file(camera, ".trashed-1700000000-PXL_9.jpg", 900),
            file(camera, ".pending-1700000000-PXL_8.jpg", 800),
            file(camera, ".thumbnails", 990, directory: true),
            file(camera, "notes.txt", 950),
            file(camera, "empty.jpg", 970, size: 0),
            file(shots, "Screenshot_1.png", 500),
            file(shots, "Screenshot_2.png", 500),
            file(shots, "Screenshot_1.png", 500), // listed twice
        ]
        let newest = PhotoScan.newest(files, limit: 4)
        #expect(newest.map(\.name) == ["Screenshot_2.png", "Screenshot_1.png", "PXL_2.HEIC", "PXL_3.mp4"])
        #expect(newest.last?.isVideo == true)
        #expect(newest.first?.isVideo == false)
        #expect(PhotoScan.newest(files).count == 5)
    }

    @Test func looksInTheChosenFoldersOfEachVolume() {
        let choice = PhotoFolderChoice()
        let folders = choice.folders.flatMap { PhotoFolderChoice.absolute($0, roots: ["/storage/emulated/0", "/storage/1234-ABCD"]) }
        #expect(folders.contains("/storage/emulated/0/DCIM/Camera"))
        #expect(folders.contains("/storage/emulated/0/Pictures/Screenshots"))
        #expect(folders.contains("/storage/emulated/0/DCIM/Screenshots"))
        #expect(folders.contains("/storage/1234-ABCD/DCIM/Camera"))
        // A shared folder that is DCIM itself (older Android).
        let picked = choice.folders.flatMap { PhotoFolderChoice.absolute($0, roots: ["/DCIM"]) }
        #expect(picked.contains("/DCIM/Camera"))
        #expect(picked.contains("/DCIM/Screenshots"))
        #expect(Set(picked).count == picked.count)
    }

    @Test func scanListsOnlyChosenFoldersAndSkipsMissingOnes() async throws {
        let source = FakePhotoSource()
        let camera = "/storage/emulated/0/DCIM/Camera"
        await source.setFolder(camera, [file(camera, "a.jpg", 10), file(camera, "b.jpg", 20)])
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PhotoLibrary(source: source, cache: PhotoCache(root: root, deviceId: "phone"))

        let photos = try await library.scan(PhotoFolderChoice())
        #expect(photos.map(\.name) == ["b.jpg", "a.jpg"])
        #expect(await source.downloads.isEmpty)
        #expect(await source.reads.isEmpty)

        // The folder's date hasn't moved: no second listing.
        _ = try await library.scan(PhotoFolderChoice())
        #expect(await source.listings == [camera])
        // A new photo moves it.
        await source.setFolder(camera, [file(camera, "a.jpg", 10), file(camera, "b.jpg", 20), file(camera, "c.jpg", 30)],
                               date: Date(timeIntervalSince1970: 2))
        #expect(try await library.scan(PhotoFolderChoice()).first?.name == "c.jpg")
        #expect(await source.listings == [camera, camera])
    }

    // MARK: - Thumbnails in memory

    @MainActor
    @Test func aThumbnailIsDecodedOnceAndHeldWhileShown() async throws {
        let root = temporaryRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("a.jpg"), other = root.appendingPathComponent("b.jpg")
        let source = try #require(CGImageSourceCreateWithData(try cameraJPEG(width: 64, height: 48) as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        try #require(PhotoThumbnailer.jpegData(image, videoDuration: 42)).write(to: url)

        #expect(ThumbnailImages.cached(at: url) == nil)
        let loaded = try #require(await ThumbnailImages.load(url))
        #expect(loaded.image.size == CGSize(width: 64, height: 48))
        #expect(loaded.videoDuration == 42)
        // Dropped from memory, a view still has the one it holds, but never
        // for another photo.
        ThumbnailImages.removeAll()
        #expect(ThumbnailImages.cached(at: url) == nil)
        #expect(ThumbnailImages.shown(loaded, at: url) === loaded)
        #expect(ThumbnailImages.shown(loaded, at: other) == nil)
        #expect(await ThumbnailImages.load(other) == nil)
        #expect(await ThumbnailImages.load(nil) == nil)
    }

    // MARK: - Copying

    @Test func copiesATIFFOnlyOfPicturesOtherAppsMayNotRead() throws {
        let root = temporaryRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("picture")
        let data = try cameraJPEG(width: 64, height: 48)
        try data.write(to: url)
        func types(_ name: String) -> [UTType] {
            RecentPhotos.pictureData(of: PhonePhoto(path: "/p/\(name)", size: 1, modified: Date()), at: url).map(\.type)
        }
        #expect(types("a.jpg") == [.jpeg])
        #expect(types("a.png") == [.png])
        #expect(types("a.heic") == [.heic, .tiff])
        #expect(RecentPhotos.pictureData(of: PhonePhoto(path: "/p/a.heic", size: 1, modified: Date()), at: url).first?.data == data)
        #expect(RecentPhotos.pictureData(of: PhonePhoto(path: "/p/a.jpg", size: 1, modified: Date()),
                                         at: root.appendingPathComponent("gone")).isEmpty)
    }

    // MARK: - Thumbnails

    @Test func findsTheEXIFThumbnailInTheFirstBytes() throws {
        let jpeg = try cameraJPEG()
        #expect(jpeg.count > PhotoThumbnailer.headLength) // else this proves nothing
        let head = jpeg.prefix(PhotoThumbnailer.headLength)
        let exif = try #require(PhotoThumbnailer.exifThumbnail(in: head))
        #expect(exif.jpeg.starts(with: [0xFF, 0xD8]))
        #expect(exif.orientation == .up)
        let thumbnail = try #require(PhotoThumbnailer.embeddedThumbnail(in: head))
        #expect(max(thumbnail.width, thumbnail.height) <= PhotoThumbnailer.maxPixels)
        #expect(thumbnail.width > thumbnail.height)
    }

    @Test func turnsTheThumbnailAsThePhotoIsTurned() throws {
        // Orientation 6: stored landscape, shown portrait.
        let head = try cameraJPEG(orientation: 6).prefix(PhotoThumbnailer.headLength)
        #expect(PhotoThumbnailer.exifThumbnail(in: head)?.orientation == .right)
        let thumbnail = try #require(PhotoThumbnailer.embeddedThumbnail(in: head))
        #expect(thumbnail.height > thumbnail.width)
    }

    @Test func findsNoThumbnailWhereThereIsNone() throws {
        let head = try cameraJPEG(thumbnail: false).prefix(PhotoThumbnailer.headLength)
        #expect(PhotoThumbnailer.exifThumbnail(in: head) == nil)
        #expect(PhotoThumbnailer.embeddedThumbnail(in: head) == nil)
        #expect(PhotoThumbnailer.embeddedThumbnail(in: Data("not a photo".utf8)) == nil)
        #expect(PhotoThumbnailer.embeddedThumbnail(in: Data()) == nil)
    }

    /// A thumbnail said to be one byte long, that byte being the last: the
    /// two-byte JPEG marker was read past the end.
    @Test func aThumbnailOfOneByteIsNoThumbnail() {
        func u16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }
        func u32(_ value: Int) -> [UInt8] { u16(value) + [0, 0] }
        // Little-endian TIFF: an empty IFD0, then IFD1 at 14 with the
        // thumbnail's place and length, and the one byte at 44.
        var tiff: [UInt8] = [0x49, 0x49] + u16(42) + u32(8)
        tiff += u16(0) + u32(14)
        tiff += u16(2)
        tiff += u16(0x0201) + u16(4) + u32(1) + u32(44)
        tiff += u16(0x0202) + u16(4) + u32(1) + u32(1)
        tiff += u32(0)
        #expect(tiff.count == 44)
        tiff.append(0xFF)
        let exif = Array("Exif".utf8) + [0, 0] + tiff
        let length = exif.count + 2
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + exif)
        #expect(PhotoThumbnailer.exifThumbnail(in: jpeg) == nil)
        #expect(PhotoThumbnailer.embeddedThumbnail(in: jpeg) == nil)
    }

    @Test func makesAThumbnailFromTheStartOfAJPEGOnly() async throws {
        let source = FakePhotoSource()
        let camera = "/storage/emulated/0/DCIM/Camera"
        let jpeg = try cameraJPEG()
        let photo = PhonePhoto(path: joinPath(camera, "a.jpg"), size: Int64(jpeg.count), modified: Date())
        await source.setContents(photo.path, jpeg)
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = PhotoCache(root: root, deviceId: "phone")
        let library = PhotoLibrary(source: source, cache: cache)

        let url = try #require(try await library.thumbnail(for: photo))
        #expect(url == cache.thumbnailURL(for: photo))
        #expect(await source.downloads.isEmpty)
        #expect(await source.reads.map(\.length) == [PhotoThumbnailer.headLength])
        // Kept out of Spotlight.
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(".metadata_never_index").path))
        // The second time it comes from the cache.
        _ = try await library.thumbnail(for: photo)
        #expect(await source.reads.count == 1)
    }

    @Test func fetchesASmallPhotoWithoutAThumbnailWholeButKeepsOnlyTheThumbnail() async throws {
        let source = FakePhotoSource()
        let png = try cameraJPEG(width: 400, height: 300, thumbnail: false) // no EXIF thumbnail, as a PNG screenshot
        let photo = PhonePhoto(path: "/storage/emulated/0/Pictures/Screenshots/s.png",
                               size: Int64(png.count), modified: Date())
        await source.setContents(photo.path, png)
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = PhotoCache(root: root, deviceId: "phone")
        let library = PhotoLibrary(source: source, cache: cache)

        #expect(try await library.thumbnail(for: photo) != nil)
        #expect(await source.downloads == [photo.path])
        #expect(await source.reads.isEmpty) // not a JPEG: no point reading its start
        #expect(cache.existing(cache.fileURL(for: photo)) == nil)

        // Asked for whole, it's kept.
        let whole = try await library.file(for: photo)
        #expect(try Data(contentsOf: whole) == png)
        #expect(whole.lastPathComponent == "s.png")
        _ = try await library.file(for: photo)
        #expect(await source.downloads.count == 2)
    }

    @Test func videosAVFoundationCantOpenGetNoThumbnailAndNoRead() async throws {
        let source = FakePhotoSource()
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PhotoLibrary(source: source, cache: PhotoCache(root: root, deviceId: "phone"))
        for name in ["v.webm", "v.mkv"] {
            let video = PhonePhoto(path: "/storage/emulated/0/DCIM/Camera/\(name)", size: 50_000_000, modified: Date())
            #expect(try await library.thumbnail(for: video) == nil)
        }
        #expect(await source.reads.isEmpty)
        #expect(await source.downloads.isEmpty)
    }

    @Test func closesTheSessionOnceIdle() async throws {
        let source = FakePhotoSource()
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PhotoLibrary(source: source, cache: PhotoCache(root: root, deviceId: "phone"),
                                   idleDelay: .milliseconds(50))
        _ = try await library.scan(PhotoFolderChoice())
        // Polled: under a loaded test run the idle timer can fire late.
        for _ in 0..<200 where await source.closes == 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await source.closes == 1)
    }

    // MARK: - The cache

    @Test func cacheKeyFollowsPathDateAndSize() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let key = PhonePhoto.cacheKey(path: "/DCIM/Camera/a.jpg", modified: date, size: 10)
        #expect(key == PhonePhoto.cacheKey(path: "/DCIM/Camera/a.jpg", modified: date, size: 10))
        #expect(key != PhonePhoto.cacheKey(path: "/DCIM/Camera/b.jpg", modified: date, size: 10))
        #expect(key != PhonePhoto.cacheKey(path: "/DCIM/Camera/a.jpg", modified: date.addingTimeInterval(5), size: 10))
        #expect(key != PhonePhoto.cacheKey(path: "/DCIM/Camera/a.jpg", modified: date, size: 11))
        #expect(key.count == 32 && key.allSatisfy(\.isHexDigit))

        let cache = PhotoCache(root: URL(fileURLWithPath: "/tmp/Photos"), deviceId: "../phone")
        let photo = PhonePhoto(path: "/DCIM/Camera/a.jpg", size: 10, modified: date)
        #expect(cache.thumbnailURL(for: photo).path.hasPrefix("/tmp/Photos/phone/"))
        #expect(cache.fileURL(for: photo).lastPathComponent == "a.jpg")
    }

    @Test func sizeCapDropsTheLeastRecentlyUsedFirst() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = PhotoCache(root: root, deviceId: "phone")
        let photos = (0..<4).map { PhonePhoto(path: "/p/\($0).jpg", size: 1, modified: Date(timeIntervalSince1970: 1)) }
        for (index, photo) in photos.enumerated() {
            let url = cache.fileURL(for: photo)
            try cache.store(Data(repeating: 1, count: 100_000), at: url)
            // Used one after another, the first longest ago.
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(index - 10) * 60)],
                                                  ofItemAtPath: url.path)
        }
        // The oldest is used again.
        cache.touch(cache.fileURL(for: photos[0]))

        PhotoCache.trim(root: root, area: .files, limit: 250_000)
        let left = photos.filter { cache.existing(cache.fileURL(for: $0)) != nil }
        #expect(left.map(\.name) == ["0.jpg", "3.jpg"])
        // An emptied photo's folder goes with it.
        #expect(!FileManager.default.fileExists(atPath: cache.fileURL(for: photos[1]).deletingLastPathComponent().path))
    }

    // MARK: - Settings and forgetting

    @Test func isOffUntilTurnedOn() throws {
        let suite = "PairfoilTests.RecentPhotos.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!RecentPhotos.isEnabled(in: defaults))
        defaults.set(true, forKey: RecentPhotos.settingKey)
        #expect(RecentPhotos.isEnabled(in: defaults))
    }

    @Test func shuttingDownRemovesThePhonesCacheAndWritesNoMore() async throws {
        let source = FakePhotoSource()
        let jpeg = try cameraJPEG()
        let photo = PhonePhoto(path: "/storage/emulated/0/DCIM/Camera/a.jpg", size: Int64(jpeg.count), modified: Date())
        await source.setContents(photo.path, jpeg)
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = PhotoCache(root: root, deviceId: "phone")
        let other = PhotoCache(root: root, deviceId: "other")
        try other.store(Data([1]), at: other.thumbnailURL(for: photo))
        let library = PhotoLibrary(source: source, cache: cache)
        _ = try await library.thumbnail(for: photo)
        _ = try await library.file(for: photo)
        #expect(FileManager.default.fileExists(atPath: cache.folder.path))

        await library.shutDown()
        #expect(!FileManager.default.fileExists(atPath: cache.folder.path))
        #expect(FileManager.default.fileExists(atPath: other.thumbnailURL(for: photo).path))
        #expect(await source.closes == 1)
        await #expect(throws: CancellationError.self) { try await library.file(for: photo) }
        #expect(!FileManager.default.fileExists(atPath: cache.folder.path))
    }
}
