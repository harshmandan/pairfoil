//
//  PhotoViews.swift
//  Pairfoil
//
//  Pieces the menu bar strip and the Photos page share: a cached
//  thumbnail or its placeholder, and what a dragged photo carries.
//

import AppKit
import CoreTransferable
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// A thumbnail, or a placeholder with a photo or video symbol until it's
/// read. One already in memory shows at once.
struct PhotoImage: View {
    let url: URL?
    let isVideo: Bool
    /// Fill crops to the frame; fit shows the whole photo at its own shape.
    var contentMode: ContentMode = .fill
    /// Held while it's on screen: a window of small thumbnails shows more
    /// than the cache keeps, and they mustn't blink out on a redraw.
    @State private var loaded: Thumbnail?

    var body: some View {
        Group {
            if let image = ThumbnailImages.shown(loaded, at: url)?.image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: isVideo ? "video" : "photo")
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .task(id: url) { loaded = await ThumbnailImages.load(url) }
    }
}

/// A video's length on its thumbnail, as Photos shows it: small white
/// digits in the bottom-trailing corner, the camera above them. Nothing until the thumbnail is
/// made, as the placeholder already says it's a video.
struct VideoDurationBadge: View {
    let url: URL?
    @State private var loaded: Thumbnail?

    /// A camera at the top trailing corner and the length at the bottom
    /// trailing one, each on its own line, so a narrow (portrait) tile
    /// doesn't wrap the length. Placed over the whole tile.
    var body: some View {
        // A stack, so there's a view to load from while it shows nothing.
        ZStack {
            if let thumbnail = ThumbnailImages.shown(loaded, at: url) {
                VStack(alignment: .trailing, spacing: 0) {
                    Image(systemName: "video.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Spacer(minLength: 0)
                    if let seconds = thumbnail.videoDuration {
                        Text(verbatim: VideoDuration.text(seconds))
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 1.5, y: 0.5)
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .accessibilityHidden(true)
            }
        }
        .task(id: url) { loaded = await ThumbnailImages.load(url) }
    }
}

enum PhotoLabels {
    /// What VoiceOver says for a thumbnail: "Video, 0:42, <date>" or
    /// "Photo, <date>".
    static func accessibility(_ photo: PhonePhoto, thumbnail: URL?) -> Text {
        let date = photo.modified.formatted(date: .abbreviated, time: .shortened)
        guard photo.isVideo else { return Text("Photo, \(date)") }
        if let thumbnail, let seconds = ThumbnailImages.cached(at: thumbnail)?.videoDuration {
            return Text("Video, \(VideoDuration.text(seconds)), \(date)")
        }
        return Text("Video, \(date)")
    }
}

/// A thumbnail decoded, ready to draw.
final class Thumbnail {
    let url: URL
    let image: NSImage
    /// A video's length, kept in its thumbnail.
    let videoDuration: Double?

    init(url: URL, image: NSImage, videoDuration: Double?) {
        self.url = url
        self.image = image
        self.videoDuration = videoDuration
    }
}

/// Thumbnails read from disk and decoded once, off the main thread, not on
/// every redraw. Capped, as a long scroll through the gallery passes
/// thousands; the files stay on disk and are read again if needed.
enum ThumbnailImages {
    private static let cache: NSCache<NSURL, Thumbnail> = {
        let cache = NSCache<NSURL, Thumbnail>()
        cache.countLimit = 800
        // By size too: 800 thumbnails drawn are over 300 MB.
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    /// Moves when everything is dropped, so a thumbnail being read then
    /// isn't kept after its phone was unpaired.
    private static var generation = 0

    /// The thumbnail if it's in memory. Never reads the disk, so a view's
    /// body may ask.
    static func cached(at url: URL) -> Thumbnail? { cache.object(forKey: url as NSURL) }

    /// What a view draws for `url`: the one it holds, or the one in memory.
    static func shown(_ held: Thumbnail?, at url: URL?) -> Thumbnail? {
        guard let url else { return nil }
        return held?.url == url ? held : cached(at: url)
    }

    /// The thumbnail, read and decoded off the main thread if it isn't in
    /// memory; nil if the file is gone or isn't a picture.
    static func load(_ url: URL?) async -> Thumbnail? {
        guard let url else { return nil }
        if let thumbnail = cached(at: url) { return thumbnail }
        let started = generation
        guard let read = await Task.detached(priority: .userInitiated, operation: { decode(url) }).value else { return nil }
        // Another view may have asked for it meanwhile: one copy is enough.
        return cached(at: url) ?? keep(read.image, read.videoDuration, at: url, ifStill: started)
    }

    /// The image, read here and now if it isn't in memory. For the menu's
    /// strip, whose tiles need its shape to lay out; there it has been
    /// loaded already unless the cache dropped it.
    static func image(at url: URL) -> NSImage? {
        if let thumbnail = cached(at: url) { return thumbnail.image }
        guard let read = decode(url) else { return nil }
        return keep(read.image, read.videoDuration, at: url, ifStill: generation).image
    }

    /// Everything, as on unpair or when memory runs short.
    static func removeAll() {
        generation += 1
        cache.removeAllObjects()
    }

    private static func keep(_ image: CGImage, _ videoDuration: Double?, at url: URL, ifStill started: Int) -> Thumbnail {
        let thumbnail = Thumbnail(url: url, image: NSImage(cgImage: image, size: .zero), videoDuration: videoDuration)
        if started == generation {
            cache.setObject(thumbnail, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
        }
        return thumbnail
    }

    /// Decoded now rather than when first drawn, which is on the main thread.
    private nonisolated static func decode(_ url: URL) -> (image: CGImage, videoDuration: Double?)? {
        guard let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return (image, PhotoThumbnailer.videoDuration(inThumbnail: data))
    }
}

/// A photo dragged out of the gallery among others: fetched whole when
/// it's dropped, under the phone's name for it.
nonisolated struct PhotoDragItem: Transferable, Identifiable {
    let photo: PhonePhoto
    let deviceId: String

    var id: PhonePhoto { photo }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .image) { item in
            SentTransferredFile(try await item.file())
        }
        .exportingCondition { !$0.photo.isVideo }
        .suggestedFileName { $0.photo.name }
        FileRepresentation(exportedContentType: .movie) { item in
            SentTransferredFile(try await item.file())
        }
        .exportingCondition { $0.photo.isVideo }
        .suggestedFileName { $0.photo.name }
    }

    private func file() async throws -> URL {
        try await RecentPhotos.shared.file(for: photo, on: deviceId)
    }
}
