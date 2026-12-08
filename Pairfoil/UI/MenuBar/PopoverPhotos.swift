//
//  PopoverPhotos.swift
//  Pairfoil
//
//  The phone's newest photos and screenshots as a strip of thumbnails.
//  Click one for a larger look; right-click to copy, save or open it, or
//  drag it out. A view of its own, so a thumbnail arriving redraws only it.
//

import AppKit
import ImageIO
import SwiftUI

struct PopoverRecentPhotos: View {
    let device: DeviceViewModel
    var photos = RecentPhotos.shared
    @AppStorage(RecentPhotos.settingKey) private var isOn = false
    /// The photo shown large in place of the strip, if any.
    @State private var previewing: PhonePhoto?

    static let thumbnailSize: CGFloat = 70

    var body: some View {
        if isOn && device.isConnected && device.isPluginEnabled(.sftp) {
            let feed = photos.feed(for: device.id)
            VStack(alignment: .leading, spacing: 6) {
                header(feed)
                if photos.waitsForLocalNetwork(device) {
                    HStack {
                        Text("Photos load when your phone is on the same network.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("Load Anyway") { photos.loadRemotely(device) }
                            .controlSize(.small)
                            .help("Load photos over Tailscale, which may use your phone's mobile data")
                    }
                } else if let photo = previewing, feed.photos.contains(photo) {
                    PhotoPreview(photo: photo, deviceId: device.id, thumbnail: feed.thumbnails[photo.id]) {
                        previewing = nil
                    }
                } else if feed.photos.isEmpty {
                    Text(feed.isRefreshing ? "Looking for photos…" : (feed.problem ?? String(localized: "No photos or screenshots found.")))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, minHeight: Self.thumbnailSize, alignment: .center)
                } else {
                    strip(feed)
                }
                if let problem = feed.problem, !feed.photos.isEmpty {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 6)
            .task(id: device.id) { photos.refreshIfStale(device) }
        }
    }

    private func header(_ feed: RecentPhotos.Feed) -> some View {
        HStack {
            Text("Recent Photos")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if feed.isRefreshing {
                ProgressView()
                    .controlSize(.mini)
            } else if !photos.waitsForLocalNetwork(device) {
                Button("Refresh", systemImage: "arrow.clockwise") { photos.refresh(device) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Look for new photos")
            }
        }
    }

    private func strip(_ feed: RecentPhotos.Feed) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 6) {
                ForEach(feed.photos) { photo in
                    PhotoThumb(photo: photo, deviceId: device.id, thumbnail: feed.thumbnails[photo.id]) {
                        previewing = photo
                    }
                }
            }
        }
        .frame(height: Self.thumbnailSize)
    }
}

/// One thumbnail: the picture, or a placeholder until it comes, with a
/// play badge on videos and the progress of a fetch on top.
private struct PhotoThumb: View {
    let photo: PhonePhoto
    let deviceId: String
    let thumbnail: URL?
    let show: () -> Void
    var photos = RecentPhotos.shared

    var body: some View {
        Button(action: show) {
            ZStack(alignment: .bottomTrailing) {
                PhotoImage(url: thumbnail, isVideo: photo.isVideo)
                    .frame(width: PopoverRecentPhotos.thumbnailSize, height: PopoverRecentPhotos.thumbnailSize)
                    .clipShape(.rect(cornerRadius: Metrics.Radius.menuItem + 2, style: .continuous))
                badge
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onDrag { photos.itemProvider(for: photo, on: deviceId) }
        .contextMenu { PhotoMenu(photo: photo, deviceId: deviceId, show: show) }
        .help(Text("\(photo.name), \(photo.modified.formatted(date: .abbreviated, time: .shortened))"))
        .accessibilityLabel(Text(photo.isVideo ? "Video, \(photo.modified.formatted(date: .abbreviated, time: .shortened))"
                                               : "Photo, \(photo.modified.formatted(date: .abbreviated, time: .shortened))"))
    }

    @ViewBuilder private var badge: some View {
        if let progress = photos.fetching[photo.id] {
            ProgressView(value: progress)
                .progressViewStyle(.circular)
                .controlSize(.mini)
                .padding(3)
                .background(.black.opacity(0.45), in: .circle)
                .padding(4)
        } else if photo.isVideo {
            Image(systemName: "play.circle.fill")
                .font(.callout)
                .foregroundStyle(.white)
                .shadow(radius: 2)
                .padding(4)
        }
    }
}

/// What a photo can be done with, for its context menu and its preview.
private struct PhotoMenu: View {
    let photo: PhonePhoto
    let deviceId: String
    var show: (() -> Void)?
    var photos = RecentPhotos.shared

    var body: some View {
        if let show {
            Button("View", systemImage: "eye", action: show)
        }
        Button("Open", systemImage: "arrow.up.forward.app") { photos.open(photo, on: deviceId) }
        Button("Copy", systemImage: "doc.on.doc") { photos.copy(photo, on: deviceId) }
        Button("Save to \(DownloadFolder.shared.displayName)", systemImage: "arrow.down.circle") {
            photos.save(photo, on: deviceId)
        }
        if photos.savedCopy(of: photo) != nil {
            Button("Show in Finder", systemImage: "folder") { photos.showInFinder(photo) }
        }
    }
}

/// A photo shown large in the popover, in place of the strip: fetched
/// whole when opened, with the thumbnail meanwhile.
private struct PhotoPreview: View {
    let photo: PhonePhoto
    let deviceId: String
    let thumbnail: URL?
    let close: () -> Void
    var photos = RecentPhotos.shared
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    PhotoImage(url: thumbnail, isVideo: photo.isVideo)
                        .scaledToFit()
                        .overlay {
                            if let progress = photos.fetching[photo.id] {
                                ProgressView(value: progress)
                                    .progressViewStyle(.circular)
                                    .padding(8)
                                    .background(.regularMaterial, in: .circle)
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 240)
            .clipShape(.rect(cornerRadius: Metrics.Radius.tile, style: .continuous))
            .onDrag { photos.itemProvider(for: photo, on: deviceId) }
            .onTapGesture(count: 2) { photos.open(photo, on: deviceId) }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(photo.name)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(photo.modified, format: .dateTime.day().month().hour().minute())
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Group {
                    Button("Copy", systemImage: "doc.on.doc") { photos.copy(photo, on: deviceId) }
                    Button("Save to \(DownloadFolder.shared.displayName)", systemImage: "arrow.down.circle") {
                        photos.save(photo, on: deviceId)
                    }
                    Menu {
                        PhotoMenu(photo: photo, deviceId: deviceId)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("More")
                    Button("Close", systemImage: "xmark.circle", action: close)
                        .keyboardShortcut(.cancelAction)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .menuStyle(.button)
            }
        }
        .task(id: photo.id) { await load() }
    }

    /// Fetches the whole photo and shrinks it to the popover's size, off
    /// the main thread. Videos keep their placeholder; Open plays them.
    private func load() async {
        image = nil
        guard !photo.isVideo, let url = try? await photos.file(for: photo, on: deviceId) else { return }
        let picture = await Task.detached { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 800,
            ] as CFDictionary)
        }.value
        if let picture, !Task.isCancelled { image = NSImage(cgImage: picture, size: .zero) }
    }
}

/// A cached thumbnail, or a placeholder with a photo or video symbol.
private struct PhotoImage: View {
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

/// Thumbnails read from the cache once, not on every redraw.
private enum ThumbnailImages {
    private static let cache = NSCache<NSURL, NSImage>()

    static func image(at url: URL) -> NSImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}
