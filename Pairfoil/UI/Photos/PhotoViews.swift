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

    var body: some View {
        if let url, let image = ThumbnailImages.image(at: url) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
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

/// Thumbnails read from the cache once, not on every redraw. Capped, as a
/// long scroll through the gallery passes thousands; the files stay on
/// disk and are read again if needed.
enum ThumbnailImages {
    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 800
        return cache
    }()

    static func image(at url: URL) -> NSImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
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
