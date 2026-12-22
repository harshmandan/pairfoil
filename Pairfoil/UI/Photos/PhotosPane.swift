//
//  PhotosPane.swift
//  Pairfoil
//
//  A phone's photos and videos in the main window: a grid, newest first,
//  under date headings, that scrolls back through time. A click shows one
//  large; the ring a hovered photo shows selects it, and while anything is
//  selected a click adds or removes, as Google Photos does. ⌘- and
//  shift-click select as in Finder. Then copy, save, open, Quick Look or
//  drag out. Nothing is fetched while the page is
//  closed, and a thumbnail is fetched only when its cell comes into view.
//

import AVKit
import QuickLook
import SwiftUI

struct PhotosPane: View {
    let device: DeviceViewModel
    var photos = RecentPhotos.shared
    @AppStorage(RecentPhotos.settingKey) private var isOn = false

    var body: some View {
        if !RecentPhotos.isShown(for: device, isOn: isOn) {
            ContentUnavailableView(
                "Photos Are Off",
                systemImage: "photo.on.rectangle",
                description: Text("Turn on “Show Recent Photos” in Settings › General, and Phone Files for \(device.name) in Settings › Devices.")
            )
        } else if photos.waitsForLocalNetwork(device) {
            ContentUnavailableView {
                Label("Photos Load on Your Network", systemImage: "wifi")
            } description: {
                Text("\(device.name) is connected over Tailscale and may be on mobile data. Photos load when it's on the same network as this Mac.")
            } actions: {
                Button("Load Anyway") { photos.allowRemote(device) }
                    .help("Load photos over Tailscale, which may use your phone's mobile data")
            }
        } else {
            PhotoGalleryView(device: device, gallery: photos.gallery(for: device.id))
        }
    }
}

private struct PhotoGalleryView: View {
    let device: DeviceViewModel
    @Bindable var gallery: PhotoGallery
    /// The thumbnails' size in points, kept between launches.
    @AppStorage("pairfoil_photos_thumbnail_size") private var cellSize = 120.0
    @State private var viewing: PhonePhoto?
    @State private var isChoosingFolders = false
    @State private var gridWidth: CGFloat = 600
    @FocusState private var isGridFocused: Bool
    @Namespace private var dragSpace

    static let sizes: ClosedRange<Double> = 64...256
    static let spacing: CGFloat = 3
    /// Upright photos fill their cell's height, so only this parts the rows:
    /// room for the rings of two selected photos, each 6 points outside its own.
    static let rowSpacing: CGFloat = 16
    static let margin: CGFloat = 16

    /// As many columns of `cellSize` as fit: worked out here rather than
    /// left to an adaptive grid, so the arrow keys know a row's length.
    private var columns: Int {
        max(1, Int((gridWidth - 2 * Self.margin + Self.spacing) / (CGFloat(cellSize) + Self.spacing)))
    }

    /// Each grid photo's thumbnail, for the photo that moves into the viewer.
    @State private var cellFrames = CellFrames()
    /// The photo moving between its thumbnail and the viewer, and its frame
    /// on the page. One picture whose frame animates between the two
    /// measured frames, as SwiftUI Lab's hero examples drive theirs: a
    /// matchedGeometryEffect from a cell of the lazy grid cross-faded.
    @State private var movingPhoto: PhonePhoto?
    @State private var movingRect: CGRect = .zero
    /// The viewer's own photos are showing; false while the photo moves.
    @State private var viewerSettled = false
    static let heroAnimation = Animation.spring(duration: 0.4, bounce: 0.08)
    /// The viewer's margin around its photo.
    static let viewerPadding: CGFloat = 16
    static let page = "photosPage"

    var body: some View {
        ZStack {
            content
            if let photo = viewing {
                // Only its background, arrows and toolbar fade; the photo moves.
                PhotoViewer(photos: gallery.photos, photo: photo, deviceId: device.id,
                            select: { viewing = $0; gallery.selection.focus(on: $0); gallery.reveal($0) },
                            close: closePhoto,
                            showsCarousel: viewerSettled,
                            photoArea: { cellFrames.viewerArea = $0 })
                    .transition(.opacity)
            }
            if let photo = movingPhoto {
                // The thumbnail's own picture, flying between its cell and its
                // place in the viewer.
                MovingPhoto(photo: photo, thumbnail: cellFrames.thumbnails[photo], rect: movingRect)
            }
        }
        .coordinateSpace(.named(Self.page))
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .pairfoilDebugOpenPhoto)) { note in
            if note.object as? Bool == true, let first = gallery.photos.first { openPhoto(first) } else { closePhoto() }
        }
        #endif
        // An inset, not a stack: in a stack the scroll view wasn't the
        // page's top, and macOS drew the bar's backing all the time.
        .safeAreaInset(edge: .bottom, spacing: 0) { statusBar }
        .toolbar { toolbar }
        .onAppear { gallery.appeared() }
        // Nothing runs for a page nobody is looking at.
        .onDisappear { gallery.disappeared() }
        .quickLookPreview($gallery.quickLookURL, in: gallery.quickLookURLs)
        .sheet(isPresented: $isChoosingFolders) {
            PhotoFoldersSheet(deviceId: device.id, deviceName: device.name)
        }
        .background { zoomShortcuts }
    }

    // MARK: - Grid

    @ViewBuilder
    private var content: some View {
        if gallery.photos.isEmpty {
            // In a scroll view, as every other page: with none under it,
            // macOS drew the bar's backing all the time.
            GeometryReader { proxy in
                ScrollView {
                    emptyState
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        } else {
            grid
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if gallery.isRefreshing {
            VStack(spacing: 10) {
                ProgressView()
                Text(listingText ?? String(localized: "Looking for photos"))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("No Photos", systemImage: "photo.on.rectangle")
            } description: {
                Text(gallery.problem ?? String(localized: "No photos or videos in \(gallery.album.name) on \(device.name). Photos shows only what's stored on the phone, not what's only in a cloud library."))
            } actions: {
                Button("Choose Folders…") { isChoosingFolders = true }
            }
        }
    }

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: columns),
                          alignment: .leading, spacing: Self.rowSpacing) {
                    ForEach(gallery.sections) { section in
                        Section {
                            ForEach(gallery.photos[section.range]) { photo in
                                cell(photo)
                            }
                        } header: {
                            SectionHeading(title: PhotoSections.title(of: section.period), count: section.range.count)
                        }
                    }
                }
                .padding(.horizontal, Self.margin)
                .padding(.bottom, Self.margin)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            .pageScrollEdge()
            .focusable()
            .focused($isGridFocused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
                let offset = switch press.key {
                case .leftArrow: -1
                case .rightArrow: 1
                case .upArrow: -columns
                default: columns
                }
                guard let target = gallery.selection.move(by: offset, in: gallery.photos,
                                                          extending: press.modifiers.contains(.shift)) else { return .ignored }
                gallery.reveal(target)
                proxy.scrollTo(target)
                return .handled
            }
            .onKeyPress(.space) {
                guard let photo = gallery.selection.focus ?? gallery.selection.ordered(in: gallery.photos).first else { return .ignored }
                openPhoto(photo)
                return .handled
            }
            .onKeyPress(.escape) {
                guard !gallery.selection.isEmpty else { return .ignored }
                gallery.selection.clear()
                return .handled
            }
            .onCommand(#selector(NSText.selectAll(_:))) { selectAll() }
            .onCommand(#selector(NSText.copy(_:))) { gallery.perform(.copy, on: gallery.targets(for: nil)) }
            .modifier(MultiPhotoDrag(gallery: gallery, deviceId: device.id, space: dragSpace))
        }
    }

    private func cell(_ photo: PhonePhoto) -> some View {
        GalleryCell(frames: cellFrames, isOpen: viewing == photo || movingPhoto == photo,
                    photo: photo, gallery: gallery, isSelected: gallery.selection.contains(photo),
                    isFocused: isGridFocused && gallery.selection.focus == photo)
            .id(photo)
            .onAppear { gallery.cellAppeared(photo) }
            .onTapGesture { click(photo) }
            .modifier(PhotoDragSource(photo: photo, deviceId: device.id, space: dragSpace))
            .contextMenu { menu(for: photo) }
            .accessibilityAction { openPhoto(photo) }
            .accessibilityAction(named: "Select") { gallery.selection.toggle(photo) }
    }

    /// A plain click shows the photo large, or while selecting adds or
    /// removes it. ⌘ adds or removes and shift selects the run, as in Finder.
    /// As Photos and Finder: a click selects the photo alone, ⌘ adds or
    /// removes it, shift selects the run to it, and a double-click shows it
    /// large, keeping the selection.
    private func click(_ photo: PhonePhoto) {
        isGridFocused = true
        // The second click of a double-click: read from the event, as a
        // separate double-tap gesture delays every single click.
        if NSApp.currentEvent?.clickCount == 2 {
            gallery.selection.focus(on: photo)
            openPhoto(photo)
            return
        }
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            gallery.selection.toggle(photo)
        } else if flags.contains(.shift) {
            gallery.selection.extend(to: photo, in: gallery.photos)
        } else {
            gallery.selection.click(photo)
        }
    }

    /// Shows the photo large, flying from its place in the grid; the
    /// viewer's carousel takes over once it has landed.
    private func openPhoto(_ photo: PhonePhoto) {
        guard let start = cellFrames.frames[photo], start.width > 0, start.height > 0 else {
            // Not in the grid to fly from: shown at once.
            viewerSettled = true
            viewing = photo
            return
        }
        movingPhoto = photo
        movingRect = start
        viewerSettled = false
        withAnimation(.easeOut(duration: 0.2)) { viewing = photo }
        // Once the viewer has laid out and said where its photo goes.
        DispatchQueue.main.async {
            let end = Self.fitted(start.size, in: cellFrames.viewerArea.insetBy(dx: Self.viewerPadding,
                                                                                 dy: Self.viewerPadding))
            #if DEBUG
            PairfoilLog("[Photos] Flying from \(start) to \(end.map { "\($0)" } ?? "nowhere") in \(cellFrames.viewerArea)")
            #endif
            withAnimation(Self.heroAnimation) {
                movingRect = end ?? start
            } completion: {
                guard viewing == photo else { return }
                viewerSettled = true
                // Over the carousel a moment longer, while it moves onto
                // this photo, so its first page never shows.
                DispatchQueue.main.async {
                    DispatchQueue.main.async { if movingPhoto == photo { movingPhoto = nil } }
                }
            }
        }
    }

    /// Back to the grid, the photo flying back into its cell.
    private func closePhoto() {
        guard let photo = viewing else { return }
        isGridFocused = true
        guard let end = cellFrames.frames[photo], end.width > 0, end.height > 0,
              let start = Self.fitted(end.size, in: cellFrames.viewerArea.insetBy(dx: Self.viewerPadding,
                                                                                   dy: Self.viewerPadding)) else {
            withAnimation(.easeOut(duration: 0.2)) { viewing = nil }
            return
        }
        movingPhoto = photo
        movingRect = start
        viewerSettled = false
        withAnimation(.easeOut(duration: 0.25)) { viewing = nil }
        // From where it is now: its first frame drawn, then the flight.
        DispatchQueue.main.async {
            withAnimation(Self.heroAnimation) {
                movingRect = end
            } completion: {
                if movingPhoto == photo { movingPhoto = nil }
            }
        }
    }

    /// A picture of `size`'s shape as large as fits in `area`, centred.
    nonisolated static func fitted(_ size: CGSize, in area: CGRect) -> CGRect? {
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return nil }
        let scale = min(area.width / size.width, area.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: area.midX - fitted.width / 2, y: area.midY - fitted.height / 2,
                      width: fitted.width, height: fitted.height)
    }

    private func selectAll() {
        gallery.selection.selectAll(gallery.photos)
    }

    @ViewBuilder
    private func menu(for photo: PhonePhoto) -> some View {
        let targets = gallery.targets(for: photo)
        let many = targets.count > 1
        Button(many ? "Open \(targets.count) Items" : "Open", systemImage: "arrow.up.forward.app") {
            gallery.perform(.open, on: targets)
        }
        Button("Quick Look", systemImage: "eye") { gallery.perform(.quickLook, on: targets) }
            .keyboardShortcut("y")
        Divider()
        Button(many ? "Copy \(targets.count) Items" : "Copy", systemImage: "doc.on.doc") {
            gallery.perform(.copy, on: targets)
        }
        Button("Save to \(DownloadFolder.shared.displayName)", systemImage: "arrow.down.circle") {
            gallery.perform(.save, on: targets)
        }
        if !many, RecentPhotos.shared.savedCopy(of: photo) != nil {
            Button("Show in Finder", systemImage: "folder") { RecentPhotos.shared.showInFinder(photo) }
        }
        Divider()
        Button("Select All", action: selectAll)
    }

    // MARK: - Toolbar

    /// The album and zoom, for the grid; a photo shown large has its own.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // The page's title with the count under it, where the bottom bar
        // used to say it.
        PageHeader(String(localized: "Photos"),
                   subtitle: gallery.photos.isEmpty ? device.name : "\(device.name) · \(summary)")
        if viewing == nil { gridToolbar }
    }

    @ToolbarContentBuilder
    private var gridToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Picker("Album", selection: $gallery.albumID) {
                    ForEach(gallery.albums) { album in
                        albumLabel(album).tag(album.id)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button("Choose Folders…") { isChoosingFolders = true }
            } label: {
                Label(gallery.album.name, systemImage: "rectangle.stack")
                    .labelStyle(.titleAndIcon)
                    // Room at the ends, as the system's text buttons have.
                    .padding(.horizontal, 6)
            }
            .help("Choose an album")

            HStack(spacing: 4) {
                Button("Smaller", systemImage: "minus.magnifyingglass") { zoom(-1) }
                    .keyboardShortcut("-")
                Slider(value: $cellSize, in: Self.sizes)
                    .frame(width: 90)
                    .accessibilityLabel("Thumbnail size")
                Button("Larger", systemImage: "plus.magnifyingglass") { zoom(1) }
                    .keyboardShortcut("=")
            }
            .labelStyle(.iconOnly)
            .help("Thumbnail size")

            // ⌘R is the menu's Refresh Photos while this page is open.
            // The spinner takes the arrow's place inside the button: on its
            // own it's narrower, and sat against the glass's edge. A click
            // while refreshing does nothing.
            Button { gallery.refresh() } label: {
                Image(systemName: "arrow.clockwise")
                    .opacity(gallery.isRefreshing ? 0 : 1)
                    .overlay {
                        if gallery.isRefreshing { ProgressView().controlSize(.small) }
                    }
            }
            .accessibilityLabel(gallery.isRefreshing ? "Looking for photos" : "Refresh")
            .help("Look for new photos (⌘R)")
        }
    }

    private func albumLabel(_ album: PhotoAlbum) -> Text {
        if let count = gallery.counts[album.id] {
            Text("\(album.name) (\(count.formatted()))")
        } else {
            Text(album.name)
        }
    }

    /// ⌘+ and ⌘− step the size by a sixth, as Finder's icon view steps.
    private func zoom(_ direction: Double) {
        let step = (Self.sizes.upperBound - Self.sizes.lowerBound) / 6
        cellSize = min(max(cellSize + direction * step, Self.sizes.lowerBound), Self.sizes.upperBound)
    }

    /// Shortcuts with no button of their own: ⌘+ typed with shift, which
    /// the toolbar's ⌘= doesn't catch, and Finder's ⌘Y and ⌘O for the
    /// selection.
    private var zoomShortcuts: some View {
        ZStack {
            Button("Larger") { zoom(1) }
                .keyboardShortcut("+")
            Button("Quick Look") { gallery.perform(.quickLook, on: gallery.targets(for: nil)) }
                .keyboardShortcut("y")
            Button("Open") { gallery.perform(.open, on: gallery.targets(for: nil)) }
                .keyboardShortcut("o")
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    // MARK: - Status

    private var listingText: String? {
        guard let listing = gallery.listing else { return nil }
        if let expected = listing.expected, expected > 0 {
            return String(localized: "Listing \(listing.name): \(listing.count.formatted()) of about \(expected.formatted())")
        }
        return String(localized: "Listing \(listing.name): \(listing.count.formatted()) items")
    }

    @ViewBuilder
    private var statusBar: some View {
        let bar = HStack(spacing: 10) {
            if let batch = gallery.batch {
                Text(batchText(batch))
                    .monospacedDigit()
                ProgressView(value: batch.fraction)
                    .frame(maxWidth: 220)
                Button("Cancel") { gallery.cancelBatch() }
                    .controlSize(.small)
            } else if let saved = gallery.lastSaved.first {
                Text("^[\(gallery.lastSaved.count) item](inflect: true) saved to \(FileManager.default.displayName(atPath: saved.deletingLastPathComponent().path)).")
                Button("Show in Finder") { gallery.showSavedInFinder() }
                    .controlSize(.small)
                Button("Dismiss", systemImage: "xmark") { gallery.dismissSaved() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            } else if let problem = gallery.problem, !gallery.photos.isEmpty {
                // The photos shown are the list saved from last time; the
                // phone couldn't be read just now.
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("Showing photos from the last look. \(problem)")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Try Again") { gallery.refresh() }
                    .controlSize(.small)
            } else {
                if let listing = listingText {
                    Text(listing)
                        .monospacedDigit()
                    if let listing = gallery.listing, let expected = listing.expected, expected > 0 {
                        ProgressView(value: min(1, Double(listing.count) / Double(expected)))
                            .frame(maxWidth: 160)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        // Only for what comes and goes (saving, saved, a problem, listing):
        // the count is in the toolbar, and a photo shown large has the
        // whole window.
        let hasNews = gallery.batch != nil || !gallery.lastSaved.isEmpty
            || (gallery.problem != nil && !gallery.photos.isEmpty) || listingText != nil
        if viewing == nil, hasNews {
            bar.background(.bar)
        }
    }

    private var summary: String {
        // Inflection runs only through AttributedString: String(localized:)
        // showed the markup itself.
        let total = String(AttributedString(localized: "^[\(gallery.photos.count) item](inflect: true)").characters)
        guard !gallery.selection.isEmpty else { return total }
        return String(localized: "\(gallery.selection.count.formatted()) of \(total) selected")
    }

    private func batchText(_ batch: PhotoBatch) -> String {
        let current = min(batch.done + 1, batch.photos.count)
        return switch batch.purpose {
        case .save: String(localized: "Saving \(current) of \(batch.photos.count)")
        case .copy: String(localized: "Copying \(current) of \(batch.photos.count)")
        case .open, .quickLook: String(localized: "Getting \(current) of \(batch.photos.count)")
        }
    }
}

/// A date heading, pinned while its photos scroll under it.
private struct SectionHeading: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
            Text(count, format: .number)
                .foregroundStyle(.secondary)
            Spacer()
        }
        // The grid's row spacing parts it from its photos.
        .padding(.top, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Plain bold text that scrolls with its photos: pinned, its band
        // stayed over the grid and read as a separator that didn't move.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One thumbnail. It asks for its picture when it comes into view, and
/// the ask is dropped if it scrolls away first.
/// Each grid photo's thumbnail and its picture's frame on the page, and
/// where the viewer shows its photo: written as they lay out, read when a
/// photo opens or closes. A plain box: writing it redraws nothing.
final class CellFrames {
    var thumbnails: [PhonePhoto: URL] = [:]
    var frames: [PhonePhoto: CGRect] = [:]
    var viewerArea: CGRect = .zero
}

/// The photo on its way between its cell and the viewer: the picture the
/// cell shows, at `rect` on the page, which animates.
private struct MovingPhoto: View {
    let photo: PhonePhoto
    let thumbnail: URL?
    let rect: CGRect

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .named(PhotoGalleryView.page)).origin
            PhotoImage(url: thumbnail, isVideo: photo.isVideo, contentMode: .fill)
                .frame(width: rect.width, height: rect.height)
                .clipShape(.rect(cornerRadius: 4, style: .continuous))
                .position(x: rect.midX - origin.x, y: rect.midY - origin.y)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

private struct GalleryCell: View {
    let frames: CellFrames
    /// Its photo is in the viewer, or on its way: hidden here, though still
    /// laid out, so its frame is known for the way back.
    let isOpen: Bool
    let photo: PhonePhoto
    let gallery: PhotoGallery
    let isSelected: Bool
    let isFocused: Bool
    @State private var thumbnail: URL?

    var body: some View {
        // Each photo whole, at its own shape, centred in its square as
        // Photos shows them; the rings and badges sit on the photo itself.
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { picture.opacity(isOpen ? 0 : 1) }
            .contentShape(.rect)
            .onAppear { if thumbnail == nil { thumbnail = gallery.thumbnailInMemory(photo) } }
            .task(id: photo) {
                thumbnail = await gallery.thumbnail(for: photo)
                frames.thumbnails[photo] = thumbnail
            }
            .help(Text("\(photo.name), \(photo.modified.formatted(date: .abbreviated, time: .shortened))"))
            .accessibilityElement()
            .accessibilityLabel(PhotoLabels.accessibility(photo, thumbnail: thumbnail))
            .accessibilityAddTraits(isSelected ? [.isImage, .isSelected] : .isImage)
    }

    private var picture: some View {
        PhotoImage(url: thumbnail, isVideo: photo.isVideo, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 4, style: .continuous))
            // Where it is on the page, for the photo flying to and from it.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PhotoGalleryView.page)) } action: {
                frames.frames[photo] = $0
            }
            .overlay {
                if photo.isVideo { VideoDurationBadge(url: thumbnail) }
            }
            // As Photos marks a selected photo: a blue rounded border a
            // little outside it, with a gap, and no tint over the picture.
            .overlay {
                if isSelected || isFocused {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(isSelected ? 1 : 0.5), lineWidth: 3.5)
                        .padding(-6)
                }
            }

    }
}

// MARK: - Dragging

/// On macOS 26, a cell drags the whole selection when it's part of it;
/// before that, SwiftUI can drag only one item, the cell's own photo.
private struct PhotoDragSource: ViewModifier {
    let photo: PhonePhoto
    let deviceId: String
    let space: Namespace.ID

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.draggable(containerItemID: photo, containerNamespace: space)
        } else {
            content.onDrag { RecentPhotos.shared.itemProvider(for: photo, on: deviceId) }
        }
    }
}

private struct MultiPhotoDrag: ViewModifier {
    let gallery: PhotoGallery
    let deviceId: String
    let space: Namespace.ID

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .dragContainer(for: PhotoDragItem.self, in: space) { ids in
                    ids.map { PhotoDragItem(photo: $0, deviceId: deviceId) }
                }
                .dragContainerSelection(gallery.selection.ordered(in: gallery.photos), containerNamespace: space)
        } else {
            content
        }
    }
}
