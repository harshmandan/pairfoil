//
//  PopoverPhotos.swift
//  Pairfoil
//
//  The phone's newest photos and screenshots as a strip of thumbnails.
//  Click one for a larger look; right-click to copy, save or open it, or
//  drag it out. Show All opens the Photos page. A view of its own, so a thumbnail arriving redraws only it.
//

import AppKit
import ImageIO
import SwiftUI

struct PopoverRecentPhotos: View {
    let device: DeviceViewModel
    /// Opens the phone's Photos page in the main window.
    let showAll: () -> Void
    var photos = RecentPhotos.shared
    /// The glass menu's look: the header on the backdrop, the rest on a card.
    var isGlass = false
    @AppStorage(RecentPhotos.settingKey) private var isOn = false
    @Environment(\.isOffScreen) private var isOffScreen
    /// The photo shown large in place of the strip, if any.
    @State private var previewing: PhonePhoto?

    /// Up to fifteen in a row that scrolls sideways; Show All has the rest.
    static let photosShown = PhotoScan.limit
    static let thumbnailSpacing: CGFloat = 6
    static let thumbnailSize: CGFloat = 72

    var body: some View {
        // Both menus show the same states; the classic one draws them
        // without glass.
        glassBody
    }

    @ViewBuilder
    private func content(_ feed: RecentPhotos.Feed) -> some View {
        VStack(alignment: .leading, spacing: 4) {
                if photos.waitsForLocalNetwork(device) {
                    HStack {
                        Text("Photos load when your phone is on the same network.")
                            .font(PopoverMetrics.detailFont)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("Load Anyway") { photos.loadRemotely(device) }
                            .buttonStyle(.borderless)
                            .font(PopoverMetrics.detailFont)
                            .help("Load photos over Tailscale, which may use your phone's mobile data")
                    }
                    .padding(.horizontal, PopoverMetrics.textInset)
                } else if let photo = previewing, feed.photos.contains(photo) {
                    PhotoPreview(photo: photo, deviceId: device.id, thumbnail: feed.thumbnails[photo.id]) {
                        previewing = nil
                    }
                    .padding(.horizontal, PopoverMetrics.textInset)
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
                        .padding(.horizontal, PopoverMetrics.textInset)
                }
        }
    }

    /// The strip's height, with the glass card's padding around it: the
    /// states stand in its place without the menu changing height.
    private var stripHeight: CGFloat { Self.thumbnailSize + (isGlass ? 20 : 0) }

    /// The glass menu: offered while off, a skeleton while looking, and
    /// a card saying why when there's nothing to show.
    @ViewBuilder private var glassBody: some View {
        if device.isConnected && device.isPluginEnabled(.sftp) {
            let feed = photos.feed(for: device.id)
            VStack(alignment: .leading, spacing: isGlass ? GlassMetrics.spacing : 4) {
                if isGlass { glassHeader(feed) } else { header(feed) }
                if !isOn {
                    GlassStateCard(title: String(localized: "See your latest photos here"),
                                   detail: String(localized: "\(device.name)'s newest photos, ready to drag into any app."),
                                   button: String(localized: "Turn On"),
                                   perform: {
                                       isOn = true
                                       photos.refresh(device)
                                   },
                                   height: stripHeight) { GlassPhotosIcon() }
                } else if feed.photos.isEmpty, feed.isRefreshing, !photos.waitsForLocalNetwork(device) {
                    GlassPhotoSkeleton(size: Self.thumbnailSize, spacing: Self.thumbnailSpacing)
                        .padding(.horizontal, isGlass ? 10 : PopoverMetrics.textInset)
                        .modifier(GlassPhotosCard(isOn: isGlass))
                } else if feed.photos.isEmpty, let problem = feed.problem, !photos.waitsForLocalNetwork(device) {
                    GlassStateCard(title: String(localized: "Can't open photos"),
                                   detail: problem,
                                   button: String(localized: "Try Again"),
                                   perform: { photos.refresh(device) },
                                   height: stripHeight) {
                        GlassStateTile(systemImage: "exclamationmark.triangle")
                    }
                } else if feed.photos.isEmpty, !photos.waitsForLocalNetwork(device) {
                    GlassStateCard(title: String(localized: "No photos found"),
                                   detail: String(localized: "Photos and screenshots you take on \(device.name) will show up here."),
                                   height: stripHeight) {
                        GlassPhotosIcon(isFaded: true)
                    }
                } else {
                    content(feed)
                        .modifier(GlassPhotosCard(isOn: isGlass))
                }
            }
            // Show All on the classic header while the pointer is on the strip.
            .modifier(PopoverSectionHover())
            // Each opening is a look at the phone, as is choosing its tab; it
            // throttles itself.
            .task(id: isOffScreen ? nil : device.id) {
                if isOn, !isOffScreen { photos.refreshIfStale(device) }
            }
        }
    }

    /// The glass menu's header: "Updated 2 min ago" and Show All as a
    /// glass capsule, on the backdrop.
    private func glassHeader(_ feed: RecentPhotos.Feed) -> some View {
        GlassSectionHeader(String(localized: "Recent Photos"),
                           action: isOn && !feed.photos.isEmpty ? String(localized: "Show All") : nil,
                           actionHelp: String(localized: "Open the phone's photos in the Pairfoil window"),
                           perform: showAll) {
            if !isOn {
                EmptyView()
            } else if feed.isRefreshing {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Looking on \(device.name)…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else if let last = feed.lastRefresh {
                UpdatedText(date: last)
            }
        }
    }

    private func header(_ feed: RecentPhotos.Feed) -> some View {
        PopoverSectionHeader(String(localized: "Recent Photos"),
                             link: isOn && !feed.photos.isEmpty ? String(localized: "Show All") : nil,
                             linkHelp: String(localized: "Open the phone's photos in the Pairfoil window"),
                             action: showAll) {
            // When the strip was last looked for, or a spinner while it is.
            // Opening the popover looks again once it's half a minute old.
            if !isOn {
                EmptyView()
            } else if feed.isRefreshing {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel(Text("Looking for photos"))
            } else if let last = feed.lastRefresh {
                UpdatedText(date: last)
            }
        }
    }

    private func strip(_ feed: RecentPhotos.Feed) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: Self.thumbnailSpacing) {
                ForEach(feed.photos.prefix(Self.photosShown)) { photo in
                    PhotoThumb(photo: photo, deviceId: device.id, thumbnail: feed.thumbnails[photo.id]) {
                        previewing = photo
                    }
                }
            }
        }
        // Thumbnails start where the rows' text does, and scroll to the
        // popover's edge.
        .contentMargins(.horizontal, isGlass ? 10 : PopoverMetrics.textInset, for: .scrollContent)
        .frame(height: Self.thumbnailSize)
        // Fades out at the trailing edge, so the row reads as one that
        // scrolls on.
        .mask {
            LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.82),
                                   .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
    }
}

/// Short, as the cards' times: "Updated now", "Updated 2m".
private struct UpdatedText: View {
    let date: Date
    @Environment(\.isOffScreen) private var isOffScreen

    var body: some View {
        TimelineView(RelativeTimeSchedule(date: date, cadence: .relative).paused(isOffScreen)) { context in
            Text("Updated \(MenuBarFeed.shortTime(date, now: context.date))")
                .monospacedDigit()
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
}

/// The strip on a glass card in the glass menu; nothing in the popover.
private struct GlassPhotosCard: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content
                // The strip's own inset is the popover's; on a card it
                // scrolls under the card's rounded edge instead.
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipShape(.rect(cornerRadius: GlassMetrics.cardRadius, style: .continuous))
                .glassMenuCard()
        } else {
            content
        }
    }
}

/// One thumbnail: the picture, or a placeholder until it comes, with a
/// video's length and the progress of a fetch on top.
private struct PhotoThumb: View {
    let photo: PhonePhoto
    let deviceId: String
    let thumbnail: URL?
    let show: () -> Void
    var photos = RecentPhotos.shared

    var body: some View {
        Button(action: show) {
            PhotoImage(url: thumbnail, isVideo: photo.isVideo)
                .frame(width: width, height: PopoverRecentPhotos.thumbnailSize)
                // Small, so a narrow photo still reads as its own shape.
                .clipShape(.rect(cornerRadius: 4, style: .continuous))
                .overlay(alignment: .bottomTrailing) { badge }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onDrag { photos.itemProvider(for: photo, on: deviceId) }
        .contextMenu { PhotoMenu(photo: photo, deviceId: deviceId, show: show) }
        .help(Text("\(photo.name), \(photo.modified.formatted(date: .abbreviated, time: .shortened))"))
        .accessibilityLabel(PhotoLabels.accessibility(photo, thumbnail: thumbnail))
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
            // Across the whole tile: the camera leads, the length trails.
            VideoDurationBadge(url: thumbnail)
                .frame(width: width, height: PopoverRecentPhotos.thumbnailSize)
        }
    }

    /// The photo at its own shape: the strip's height, and as wide as the
    /// photo is for that, within reason for a panorama.
    private var width: CGFloat {
        let size = PopoverRecentPhotos.thumbnailSize
        guard let thumbnail, let image = ThumbnailImages.image(at: thumbnail),
              image.size.height > 0 else { return size }
        return min(max(size * image.size.width / image.size.height, size * 0.45), size * 2.2).rounded()
    }
}

/// What a photo can be done with, for its context menu and its preview.
private struct PhotoMenu: View {
    let photo: PhonePhoto
    let deviceId: String
    var show: (() -> Void)?
    var photos = RecentPhotos.shared

    var body: some View {
        // No "View": clicking the photo shows it larger, and two items
        // that both "show" the photo read as the same thing.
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
