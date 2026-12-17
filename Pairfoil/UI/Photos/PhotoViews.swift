//
//  PhotoViews.swift
//  Pairfoil
//
//  Pieces the menu bar strip and the Photos page share: a cached
//  thumbnail or its placeholder, and what a dragged photo carries.
//

import AppKit
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// A cached thumbnail, or a placeholder with a photo or video symbol.
struct PhotoImage: View {
    let url: URL?
    let isVideo: Bool
    /// Fill crops to the frame; fit shows the whole photo at its own shape.
    var contentMode: ContentMode = .fill

    var body: some View {
        if let url, let image = ThumbnailImages.image(at: url) {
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
}

/// A video's length on its thumbnail, as Photos shows it: small white
/// digits in the bottom-trailing corner, the camera above them. Nothing until the thumbnail is
/// made, as the placeholder already says it's a video.
struct VideoDurationBadge: View {
    let url: URL?

    /// A camera at the top trailing corner and the length at the bottom
    /// trailing one, each on its own line, so a narrow (portrait) tile
    /// doesn't wrap the length. Placed over the whole tile.
    var body: some View {
        if let url, ThumbnailImages.image(at: url) != nil {
            VStack(alignment: .trailing, spacing: 0) {
                Image(systemName: "video.fill")
                    .font(.system(size: 9, weight: .semibold))
                Spacer(minLength: 0)
                if let seconds = ThumbnailImages.videoDuration(at: url) {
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
}

enum PhotoLabels {
    /// What VoiceOver says for a thumbnail: "Video, 0:42, <date>" or
    /// "Photo, <date>".
    static func accessibility(_ photo: PhonePhoto, thumbnail: URL?) -> Text {
        let date = photo.modified.formatted(date: .abbreviated, time: .shortened)
        guard photo.isVideo else { return Text("Photo, \(date)") }
        if let thumbnail, let seconds = ThumbnailImages.videoDuration(at: thumbnail) {
            return Text("Video, \(VideoDuration.text(seconds)), \(date)")
        }
        return Text("Video, \(date)")
    }
}

/// Thumbnails read from the cache once, not on every redraw. Capped, as a
/// long scroll through the gallery passes thousands; the files stay on
/// disk and are read again if needed.
enum ThumbnailImages {
    private final class Entry {
        let image: NSImage
        /// A video's length, kept in its thumbnail.
        let duration: Double?
        init(image: NSImage, duration: Double?) {
            self.image = image
            self.duration = duration
        }
    }

    private static let cache: NSCache<NSURL, Entry> = {
        let cache = NSCache<NSURL, Entry>()
        cache.countLimit = 800
        // By size too: 800 thumbnails drawn are over 300 MB.
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    static func image(at url: URL) -> NSImage? { entry(at: url)?.image }

    static func videoDuration(at url: URL) -> Double? { entry(at: url)?.duration }

    private static func entry(at url: URL) -> Entry? {
        if let entry = cache.object(forKey: url as NSURL) { return entry }
        guard let data = try? Data(contentsOf: url), let image = NSImage(data: data) else { return nil }
        let entry = Entry(image: image, duration: PhotoThumbnailer.videoDuration(inThumbnail: data))
        let pixels = image.representations.first.map { $0.pixelsWide * $0.pixelsHigh } ?? 320 * 320
        cache.setObject(entry, forKey: url as NSURL, cost: pixels * 4)
        return entry
    }

    /// Everything, as on unpair or when memory runs short.
    static func removeAll() { cache.removeAllObjects() }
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
