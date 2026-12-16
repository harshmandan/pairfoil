//
//  VideoThumbnailTests.swift
//  PairfoilTests
//
//  Video thumbnails and lengths, made from byte ranges of a video on the
//  phone rather than the whole file.
//

@testable import Pairfoil
import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Testing

/// A phone with one file, read range by range from a file on this Mac.
private actor RangeSource: PhonePhotoSource {
    let path: String
    let file: URL?
    private(set) var reads: [(offset: Int64, length: Int)] = []
    private(set) var downloads = 0

    init(path: String, file: URL?) {
        self.path = path
        self.file = file
    }

    func storageRoots() async throws -> [String] { ["/storage/emulated/0"] }
    func info(_ path: String) async throws -> RemoteFile { throw SFTPError.noSuchFile }
    func list(_ path: String, progress: (@Sendable (Int) -> Void)?) async throws -> [RemoteFile] { [] }

    func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        reads.append((offset, length))
        guard path == self.path, let file else { throw SFTPError.noSuchFile }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: length) ?? Data()
    }

    func download(_ path: String, to fileDescriptor: Int32) async throws { downloads += 1 }
    func close() async {}
}

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("PairfoilVideo-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A short H.264 movie, a colour that changes frame by frame.
private func makeMovie(at url: URL, seconds: Int, fps: Int32 = 10, width: Int = 320, height: Int = 240) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<(seconds * Int(fps)) {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<height {
            for x in 0..<width {
                let at = y * row + x * 4
                base[at] = UInt8((x + frame * 7) % 256)
                base[at + 1] = UInt8((y + frame * 3) % 256)
                base[at + 2] = 200
                base[at + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        #expect(adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: fps)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
}

struct VideoThumbnailTests {
    // MARK: - Duration

    @Test func formatsLengthsAsPhotosDoes() {
        #expect(VideoDuration.text(42) == "0:42")
        #expect(VideoDuration.text(42.4) == "0:42")
        #expect(VideoDuration.text(59.6) == "1:00")
        #expect(VideoDuration.text(725) == "12:05")
        #expect(VideoDuration.text(3753) == "1:02:33")
        #expect(VideoDuration.text(36_000) == "10:00:00")
        #expect(VideoDuration.text(0.2) == "0:01")
        #expect(VideoDuration.text(0) == "0:00")
        #expect(VideoDuration.text(.nan) == "0:00")
    }

    @Test func lengthTagRoundTrips() {
        #expect(VideoDuration.seconds(fromTag: VideoDuration.tag(42.517)) == 42.517)
        #expect(VideoDuration.seconds(fromTag: "A holiday") == nil)
        #expect(VideoDuration.seconds(fromTag: nil) == nil)
        #expect(VideoDuration.seconds(fromTag: VideoDuration.tag(0)) == nil)
    }

    @Test func lengthIsKeptInTheThumbnailJPEG() throws {
        let context = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let image = try #require(context.makeImage())

        let video = try #require(PhotoThumbnailer.jpegData(image, videoDuration: 3753.25))
        #expect(PhotoThumbnailer.videoDuration(inThumbnail: video) == 3753.25)
        let photo = try #require(PhotoThumbnailer.jpegData(image))
        #expect(PhotoThumbnailer.videoDuration(inThumbnail: photo) == nil)
    }

    // MARK: - Byte ranges

    @Test func readsWhatsLeftOfARequestUpToTheEndOfTheFile() {
        // From where AVFoundation has got to, not from where it started.
        #expect(VideoByteRanges.remaining(currentOffset: 150, requestedOffset: 100, requestedLength: 200,
                                          toEnd: false, fileSize: 1000) == 150..<300)
        #expect(VideoByteRanges.remaining(currentOffset: 0, requestedOffset: 100, requestedLength: 200,
                                          toEnd: false, fileSize: 1000) == 100..<300)
        // To the end of the file, whatever length was asked.
        #expect(VideoByteRanges.remaining(currentOffset: 900, requestedOffset: 900, requestedLength: 2,
                                          toEnd: true, fileSize: 1000) == 900..<1000)
        // Never past the end.
        #expect(VideoByteRanges.remaining(currentOffset: 900, requestedOffset: 900, requestedLength: 500,
                                          toEnd: false, fileSize: 1000) == 900..<1000)
        #expect(VideoByteRanges.remaining(currentOffset: 1200, requestedOffset: 1100, requestedLength: 10,
                                          toEnd: false, fileSize: 1000).isEmpty)
    }

    @Test func splitsARangeIntoReadsInOrder() {
        #expect(VideoByteRanges.chunks(of: 0..<10, length: 4) == [0..<4, 4..<8, 8..<10])
        #expect(VideoByteRanges.chunks(of: 5..<9, length: 4) == [5..<9])
        #expect(VideoByteRanges.chunks(of: 5..<5, length: 4).isEmpty)
        let big = VideoByteRanges.chunks(of: 0..<(3 * Int64(VideoByteRanges.chunkLength) + 1))
        #expect(big.count == 4)
        #expect(big.allSatisfy { $0.count <= VideoByteRanges.chunkLength })
        #expect(big.last == Int64(3 * VideoByteRanges.chunkLength)..<Int64(3 * VideoByteRanges.chunkLength + 1))
    }

    // MARK: - From the phone

    @Test func makesAFrameAndKeepsTheLengthFromRangesOfAVideo() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = folder.appendingPathComponent("clip.mov")
        try await makeMovie(at: movie, seconds: 3)
        let size = try #require(try movie.resourceValues(forKeys: [.fileSizeKey]).fileSize)

        let video = PhonePhoto(path: "/storage/emulated/0/DCIM/Camera/clip.mov", size: Int64(size), modified: Date())
        let source = RangeSource(path: video.path, file: movie)
        let cache = PhotoCache(root: folder.appendingPathComponent("Cache"), deviceId: "phone")
        let library = PhotoLibrary(source: source, cache: cache)

        let url = try #require(try await library.thumbnail(for: video))
        #expect(url == cache.thumbnailURL(for: video))
        let data = try Data(contentsOf: url)
        let duration = try #require(PhotoThumbnailer.videoDuration(inThumbnail: data))
        #expect(abs(duration - 3) < 0.2)
        let image = try #require(CGImageSourceCreateWithData(data as CFData, nil).flatMap {
            CGImageSourceCreateImageAtIndex($0, 0, nil)
        })
        #expect(max(image.width, image.height) <= PhotoThumbnailer.maxPixels)
        #expect(image.width > image.height) // landscape, as recorded

        // Read in ranges, never more than a chunk at a time, never fetched.
        let reads = await source.reads
        #expect(!reads.isEmpty)
        #expect(reads.allSatisfy { $0.length <= VideoByteRanges.chunkLength })
        #expect(await source.downloads == 0)

        // The second time it comes from the cache.
        _ = try await library.thumbnail(for: video)
        #expect(await source.reads.count == reads.count)
    }

    @Test func aVideoAVFoundationCantReadIsNotAskedAgain() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let junk = folder.appendingPathComponent("junk.mp4")
        try Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: junk)

        let video = PhonePhoto(path: "/storage/emulated/0/DCIM/Camera/junk.mp4", size: 200_000, modified: Date())
        let source = RangeSource(path: video.path, file: junk)
        let library = PhotoLibrary(source: source, cache: PhotoCache(root: folder.appendingPathComponent("Cache"),
                                                                     deviceId: "phone"))
        #expect(try await library.thumbnail(for: video) == nil)
        let reads = await source.reads.count
        #expect(try await library.thumbnail(for: video) == nil)
        #expect(await source.reads.count == reads)
    }

    @Test func aPhoneThatCantBeReadIsTriedAgainLater() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = PhonePhoto(path: "/storage/emulated/0/DCIM/Camera/gone.mp4", size: 5_000_000, modified: Date())
        let source = RangeSource(path: video.path, file: nil) // every read fails
        let library = PhotoLibrary(source: source, cache: PhotoCache(root: folder.appendingPathComponent("Cache"),
                                                                     deviceId: "phone"))
        await #expect(throws: SFTPError.self) { try await library.thumbnail(for: video) }
        let reads = await source.reads.count
        await #expect(throws: SFTPError.self) { try await library.thumbnail(for: video) }
        #expect(await source.reads.count > reads)
    }
}
