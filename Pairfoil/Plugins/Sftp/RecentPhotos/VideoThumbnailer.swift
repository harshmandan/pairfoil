//
//  VideoThumbnailer.swift
//  Pairfoil
//
//  A frame and the length of a video on the phone, read without fetching
//  the video: AVFoundation asks for the byte ranges it needs (the movie's
//  index and the first keyframe), and only those are read over SFTP.
//  Phone videos run to hundreds of megabytes; a thumbnail costs a few.
//

import AVFoundation
import Foundation
import Synchronization
import UniformTypeIdentifiers

nonisolated enum VideoThumbnailer {
    /// The kinds AVFoundation opens. WebM and Matroska it doesn't, so those
    /// keep the placeholder without a read.
    static let readableExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp"]

    static func canRead(_ photo: PhonePhoto) -> Bool {
        photo.isVideo && readableExtensions.contains(photo.fileExtension)
    }

    /// A frame near the start, upright and at most `PhotoThumbnailer.maxPixels`
    /// on its longer side, and the length in seconds when the file says.
    struct Made {
        let image: CGImage
        let duration: Double?
    }

    /// Made from the phone, reading only the ranges AVFoundation asks for.
    /// Nil when the video can't be read this way (a format or layout
    /// AVFoundation refuses, or one that needs too much of the file): that
    /// won't change, so it isn't worth asking again. Throws when the phone
    /// couldn't be read, which may pass.
    static func thumbnail(of photo: PhonePhoto, from source: any PhonePhotoSource) async throws -> Made? {
        let loader = PhoneVideoLoader(source: source, path: photo.path, size: photo.size,
                                      contentType: photo.contentType.identifier)
        let asset = AVURLAsset(url: loader.url)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        // The asset holds its delegate weakly; this keeps the loader alive
        // until AVFoundation is done, and stops its reads after.
        defer { loader.stop() }
        let made = await withTaskCancellationHandler {
            await thumbnail(of: asset)
        } onCancel: {
            loader.stop()
        }
        try Task.checkCancellation()
        if made == nil, let failure = loader.readFailure { throw failure }
        return made
    }

    /// Made from a video already on this Mac, fetched whole earlier.
    static func thumbnail(ofFileAt url: URL) async -> Made? {
        await thumbnail(of: AVURLAsset(url: url))
    }

    private static func thumbnail(of asset: AVURLAsset) async -> Made? {
        let duration = try? await asset.load(.duration)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: PhotoThumbnailer.maxPixels, height: PhotoThumbnailer.maxPixels)
        // The first keyframe, wherever it is: decoding up to an exact
        // time would read every frame before it.
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        guard let image = try? await generator.image(at: .zero).image else { return nil }
        let seconds = duration.flatMap { $0.isNumeric && $0.seconds > 0 ? $0.seconds : nil }
        return Made(image: image, duration: seconds)
    }
}

// MARK: - Byte ranges

nonisolated enum VideoByteRanges {
    /// How much one read asks the phone for: large enough that a movie's
    /// index comes in a few reads, small enough that a cancelled request
    /// stops soon.
    static let chunkLength = 512 * 1024
    /// The most one thumbnail may read. A video laid out so that a frame
    /// needs more than this gets the placeholder rather than costing the
    /// phone a download.
    static let budget: Int64 = 48 * 1024 * 1024

    /// What's left of a data request: from where it has got to, up to what
    /// it asked for or the end of the file, whichever comes first.
    static func remaining(currentOffset: Int64, requestedOffset: Int64, requestedLength: Int,
                          toEnd: Bool, fileSize: Int64) -> Range<Int64> {
        let end = toEnd ? fileSize : min(fileSize, requestedOffset + Int64(requestedLength))
        let start = min(max(currentOffset, requestedOffset, 0), end)
        return start..<end
    }

    /// The range split into reads of at most `length` bytes, in order.
    static func chunks(of range: Range<Int64>, length: Int = chunkLength) -> [Range<Int64>] {
        guard length > 0 else { return [] }
        return stride(from: range.lowerBound, to: range.upperBound, by: length).map {
            $0..<min($0 + Int64(length), range.upperBound)
        }
    }
}

// MARK: - The loader

/// Answers AVFoundation's requests for a video's bytes from the phone.
/// Its callbacks come on `queue`; reads run in tasks off it, and every
/// answer to a request goes back through `queue`, so a request is only
/// ever touched there.
nonisolated final class PhoneVideoLoader: NSObject, AVAssetResourceLoaderDelegate, Sendable {
    static let scheme = "pairfoil-video"

    let url: URL
    let queue = DispatchQueue(label: "Pairfoil.PhoneVideoLoader")
    private let source: any PhonePhotoSource
    private let path: String
    private let size: Int64
    private let contentType: String
    private let state = Mutex(State())

    private struct State {
        var reads: [ObjectIdentifier: Task<Void, Never>] = [:]
        var bytesRead: Int64 = 0
        var readFailure: (any Error)?
        var isStopped = false
    }

    /// A loading request carried to a read's task and back to `queue`.
    private struct Request: @unchecked Sendable {
        // Unchecked: AVAssetResourceLoadingRequest isn't Sendable. It's
        // only touched on the loader's queue (see `answer`), which is where
        // AVFoundation hands it over.
        let value: AVAssetResourceLoadingRequest
    }

    private enum LoadError: Error {
        /// More than `VideoByteRanges.budget` was asked for.
        case overBudget
        case stopped
    }

    init(source: any PhonePhotoSource, path: String, size: Int64, contentType: String) {
        self.source = source
        self.path = path
        self.size = size
        self.contentType = contentType
        // Not the phone's path: AVFoundation may mention the URL in its own
        // logs, and the path names the phone's files.
        let ext = (path as NSString).pathExtension.lowercased()
        url = URL(string: "\(Self.scheme)://video/\(UUID().uuidString).\(ext.isEmpty ? "mp4" : ext)")!
        super.init()
    }

    /// The phone couldn't be read: worth trying again later, unlike a video
    /// AVFoundation can't open.
    var readFailure: (any Error)? { state.withLock { $0.readFailure } }

    var bytesRead: Int64 { state.withLock { $0.bytesRead } }

    /// Stops every read and refuses new ones, answering what's waiting so
    /// AVFoundation doesn't wait on it.
    func stop() {
        let reads = state.withLock { state in
            state.isStopped = true
            defer { state.reads.removeAll() }
            return Array(state.reads.values)
        }
        for read in reads { read.cancel() }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard !state.withLock({ $0.isStopped }) else { return false }
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = size
            info.isByteRangeAccessSupported = true
        }
        guard let data = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }
        let range = VideoByteRanges.remaining(currentOffset: data.currentOffset, requestedOffset: data.requestedOffset,
                                              requestedLength: data.requestedLength,
                                              toEnd: data.requestsAllDataToEndOfResource, fileSize: size)
        let request = Request(value: loadingRequest)
        let key = ObjectIdentifier(loadingRequest)
        let task = Task { await self.serve(request, range: range, key: key) }
        state.withLock { $0.reads[key] = task }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let read = state.withLock { $0.reads.removeValue(forKey: ObjectIdentifier(loadingRequest)) }
        read?.cancel()
    }

    private func serve(_ request: Request, range: Range<Int64>, key: ObjectIdentifier) async {
        defer { _ = state.withLock { $0.reads.removeValue(forKey: key) } }
        do {
            for chunk in VideoByteRanges.chunks(of: range) {
                try Task.checkCancellation()
                try state.withLock { state in
                    guard !state.isStopped else { throw LoadError.stopped }
                    guard state.bytesRead + Int64(chunk.count) <= VideoByteRanges.budget else { throw LoadError.overBudget }
                    state.bytesRead += Int64(chunk.count)
                }
                let bytes: Data
                do {
                    bytes = try await source.read(path, offset: chunk.lowerBound, length: chunk.count)
                } catch {
                    if !(error is CancellationError) {
                        state.withLock { $0.readFailure = $0.readFailure ?? error }
                    }
                    throw error
                }
                try Task.checkCancellation()
                answer(request) { $0.dataRequest?.respond(with: bytes) }
                // The file is shorter than the listing said: what came is all
                // there is.
                if bytes.count < chunk.count { break }
            }
            answer(request) { $0.finishLoading() }
        } catch {
            answer(request) { $0.finishLoading(with: error) }
        }
    }

    /// Runs on the loader's queue, after any answer sent before it, and
    /// only while AVFoundation still wants the request.
    private func answer(_ request: Request, _ body: @escaping @Sendable (AVAssetResourceLoadingRequest) -> Void) {
        queue.async {
            guard !request.value.isCancelled, !request.value.isFinished else { return }
            body(request.value)
        }
    }
}

// MARK: - Duration

nonisolated enum VideoDuration {
    /// A video's length as Photos shows it: "0:42", "12:05", "1:02:33".
    static func text(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        // A clip under half a second still reads as one, not as nothing.
        let total = max(1, Int(seconds.rounded()))
        let hours = total / 3600, minutes = total / 60 % 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest)
                         : String(format: "%d:%02d", minutes, rest)
    }

    /// How the length is written into a video's thumbnail, so it's kept
    /// with it (trimmed and removed with it) and read back after a relaunch
    /// without asking the phone.
    private static let prefix = "pairfoil-video-duration="

    static func tag(_ seconds: Double) -> String {
        prefix + String(format: "%.3f", seconds)
    }

    static func seconds(fromTag tag: String?) -> Double? {
        guard let tag, tag.hasPrefix(prefix), let seconds = Double(tag.dropFirst(prefix.count)),
              seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }
}
