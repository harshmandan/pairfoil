//
//  PhotoViewer.swift
//  Pairfoil
//
//  One photo large, over the Photos grid: fetched whole when shown, with
//  its thumbnail meanwhile. Left and right step through the album, space
//  or Escape go back to the grid. Only the photo on screen is fetched, so
//  stepping past ten photos costs ten, not the album. A video plays only
//  when asked, since it can be hundreds of MB.
//

import AVKit
import ImageIO
import SwiftUI

struct PhotoViewer: View {
    let photos: [PhonePhoto]
    let photo: PhonePhoto
    let deviceId: String
    let select: (PhonePhoto) -> Void
    let close: () -> Void
    /// The photos to page through. False while the photo flies between its
    /// thumbnail and here (drawn over this view by PhotoGalleryView): the
    /// page stays empty under it.
    var showsCarousel = true
    /// Where its photos go on the gallery page, for the photo flying in.
    var photoArea: (CGRect) -> Void = { _ in }
    var library = RecentPhotos.shared
    /// How much of the page the floating sidebar covers.
    @State private var sidebarInset: CGFloat = 0
    @State private var size: CGSize = .zero

    @FocusState private var isFocused: Bool

    private var index: Int? { photos.firstIndex(of: photo) }

    /// Pinch zoom: 1 fits the window; more shows the photo larger, dragged
    /// to see the rest.
    @State private var zoom: CGFloat = 1
    @State private var zoomAtStart: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panAtStart: CGSize = .zero
    /// Where a pinch began: the photo grows from there, not its middle.
    @State private var zoomAnchor: UnitPoint = .center
    /// The photo the carousel is on, as it scrolls.
    @State private var current: PhonePhoto?

    var body: some View {
        ZStack {
            // Made at once, hidden under the photo flying in, so it's on
            // the right page by the time it shows. Made only on landing, it
            // started on the first page and showed another photo for a frame.
            carousel
                .opacity(showsCarousel ? 1 : 0)
                // The page runs under the floating sidebar, and the carousel
                // took its width as an inset before the first photo, which
                // then sat off-centre with the next one showing. No inset:
                // it starts beside the sidebar.
                .padding(.leading, sidebarInset)
                .ignoresSafeArea(.container, edges: .leading)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("photosPage")) } action: { photoArea($0) }
                // Zoomed, the photo runs up under the toolbar, as Photos'.
                .ignoresSafeArea(edges: zoom > 1 ? .top : [])
                .overlay(alignment: .top) { ToolbarBlurBand(isOn: zoom > 1) }
            HStack {
                stepButton(-1, systemImage: "chevron.left", label: "Newer")
                Spacer()
                stepButton(1, systemImage: "chevron.right", label: "Older")
            }
            .padding(.horizontal, 12)
        }
        // The pages' neutral grey: the window's own colour takes a tint from
        // the wallpaper. It fades in and out with the viewer; the photo
        // itself moves (see PhotoGalleryView).
        .background(Color.pageBackground)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.leading } action: { sidebarInset = $0 }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .toolbar { toolbar }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onAppear {
            current = photo
            isFocused = true
        }
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .onKeyPress(.space) { dismiss(); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        // Escape reaches here whatever holds the focus.
        .onExitCommand(perform: dismiss)
    }

    /// Every photo side by side, one page each, as a carousel: a two-finger
    /// swipe moves them with the fingers and settles on the next, the
    /// arrows scroll to it. Lazy, so only the ones on screen are fetched.
    private var carousel: some View {
        ScrollViewReader { reader in
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(photos) { item in
                    let isShown = item == photo
                    PhotoSlide(photo: item, deviceId: deviceId, library: library)
                        .scaleEffect(isShown ? zoom : 1, anchor: zoomAnchor)
                        .offset(isShown ? pan : .zero)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(isShown && zoom > 1 ? 0 : 16)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .clipped()
                        .id(item)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.never)
        // Zoomed, the fingers move the photo, not to the next one.
        .scrollDisabled(zoom > 1)
        .contentShape(.rect)
        .gesture(magnify.simultaneously(with: drag))
        .onTapGesture(count: 2) { toggleZoom() }
        // The page settled on another photo: it's the one shown now.
        .onChange(of: current) {
            // Only once it shows: while it settles on its page under the
            // flying photo, the page it passes isn't a choice.
            guard showsCarousel, let current, current != photo else { return }
            resetZoom()
            select(current)
        }
        .onChange(of: photo) {
            if current != photo { current = photo }
        }
        // Each page is the viewer's width. When that changes (it settles
        // after the first layout, or the window is resized), the offset
        // stayed at the old width, between two photos: back onto this one.
        // Made when the flying photo lands, it started on the first page,
        // not the photo opened: onto it at once (and again once laid out).
        .onAppear {
            snap(reader)
            DispatchQueue.main.async { snap(reader) }
        }
        .onChange(of: size.width) { snap(reader) }
        .onChange(of: showsCarousel) { if showsCarousel { snap(reader) } }
        // The sidebar's width arrives after the first layout too.
        .onChange(of: sidebarInset) { snap(reader) }
        }
    }

    /// Back onto the photo shown, at once.
    private func snap(_ reader: ScrollViewProxy) {
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { reader.scrollTo(current ?? photo) }
    }

    /// The photo's name and when it was taken in the middle of the toolbar,
    /// its actions and Close at the end, where the grid's own controls were.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // Plain words in the middle, as Photos' title: no glass behind them.
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .principal) { title }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) { title }
        }
        // Preview, Copy and Download together; Close on its own.
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Preview", systemImage: "eye") { library.open(photo, on: deviceId) }
                .help("Open in Preview")
            Button("Copy", systemImage: "doc.on.doc") { library.copy(photo, on: deviceId) }
                .help("Copy")
            Button("Download", systemImage: "arrow.down.circle") { library.save(photo, on: deviceId) }
                .help("Save to \(DownloadFolder.shared.displayName)")
            if library.savedCopy(of: photo) != nil {
                Button("Show in Finder", systemImage: "folder") { library.showInFinder(photo) }
                    .help("Show in Finder")
            }
        }
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Close", systemImage: "xmark", action: dismiss)
                .keyboardShortcut(.cancelAction)
                .help("Back to Photos (Esc)")
        }
    }

    private var title: some View {
        VStack(spacing: 1) {
            Text(photo.name)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(details)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .monospacedDigit()
        }
        .fixedSize()
    }

    /// "17 Dec 2026 at 9:19 AM · 2 of 2,361": short enough not to be cut.
    private var details: String {
        var parts = [photo.modified.formatted(date: .abbreviated, time: .shortened)]
        if let index { parts.append(String(localized: "\((index + 1).formatted()) of \(photos.count.formatted())")) }
        return parts.joined(separator: " · ")
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                // A pinch from fit size grows from under the fingers.
                if zoomAtStart == 1, zoom == 1 { zoomAnchor = value.startAnchor }
                zoom = min(6, max(1, zoomAtStart * value.magnification))
            }
            .onEnded { _ in
                zoomAtStart = zoom
                if zoom <= 1.01 { resetZoom() }
            }
    }

    /// Moves a zoomed photo; nothing at fit size.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard zoom > 1 else { return }
                pan = CGSize(width: panAtStart.width + value.translation.width,
                             height: panAtStart.height + value.translation.height)
            }
            .onEnded { _ in panAtStart = pan }
    }

    /// Shrinks back into the grid, then closes.
    private func dismiss() {
        resetZoom()
        close()
    }

    private func toggleZoom() {
        withAnimation(.easeOut(duration: 0.2)) {
            if zoom > 1 { resetZoom() } else { zoom = 2.5; zoomAtStart = 2.5 }
        }
    }

    private func resetZoom() {
        zoomAnchor = .center
        zoom = 1
        zoomAtStart = 1
        pan = .zero
        panAtStart = .zero
    }

    private func stepButton(_ offset: Int, systemImage: String, label: LocalizedStringKey) -> some View {
        Button {
            _ = step(offset)
        } label: {
            Image(systemName: systemImage)
                .font(.title2.weight(.semibold))
                .frame(width: 36, height: 56)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
        .disabled(target(offset) == nil)
        .opacity(target(offset) == nil ? 0 : 1)
        .accessibilityLabel(Text(label))
    }

    private func target(_ offset: Int) -> PhonePhoto? {
        guard let index, photos.indices.contains(index + offset) else { return nil }
        return photos[index + offset]
    }

    private func step(_ offset: Int) -> KeyPress.Result {
        guard let next = target(offset) else { return .ignored }
        // Scrolls the carousel there, so it slides as a swipe does.
        withAnimation(.easeInOut(duration: 0.3)) { current = next }
        return .handled
    }

}


/// One photo, fetched whole when shown, with its thumbnail meanwhile. Its
/// own view, keyed by the photo, so as the next one slides in this one
/// keeps its own picture on the way out.
private struct PhotoSlide: View {
    let photo: PhonePhoto
    let deviceId: String
    let library: RecentPhotos

    @State private var image: NSImage?
    @State private var player: AVPlayer?
    @State private var problem: String?
    /// The video being fetched to play, stopped if the viewer moves on.
    @State private var fetchingVideo: Task<Void, Never>?

    var body: some View {
        picture
            .task(id: photo) { await load() }
            .onDisappear {
                player?.pause()
                fetchingVideo?.cancel()
                // The lazy stack keeps a page's state once it's off screen:
                // at up to 30 MB each, every photo paged past stayed in
                // memory. `load` gets it from the cache on disk if it's back.
                player = nil
                image = nil
            }
    }

    @ViewBuilder
    private var picture: some View {
        if let player {
            VideoPlayer(player: player)
        } else if let image {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .accessibilityLabel(label)
        } else {
            ZStack {
                // The thumbnail until the whole photo comes, fitted as the
                // photo will be: the photo flying in lands on exactly this.
                // Filling the page, it zoomed in once the flight landed.
                PhotoImage(url: RecentPhotos.shared.gallery(for: deviceId).thumbnailURLIfMade(photo),
                           isVideo: photo.isVideo, contentMode: .fit)
                if let progress = library.fetching[photo] {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .padding(10)
                        .background(.regularMaterial, in: .circle)
                } else {
                    VStack(spacing: 12) {
                        if photo.isVideo {
                            Button {
                                fetchingVideo = Task { await play() }
                            } label: {
                                Label("Play (\(photo.size.formatted(.byteCount(style: .file))))", systemImage: "play.fill")
                            }
                            .controlSize(.large)
                            .buttonStyle(.borderedProminent)
                            .help("Fetches the whole video from the phone")
                        }
                        // Under Play for a video, which then tries again.
                        if let problem {
                            Text(problem)
                                .padding(10)
                                .background(.regularMaterial, in: .rect(cornerRadius: 8))
                        }
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label)
        }
    }

    private var label: Text {
        let date = photo.modified.formatted(date: .abbreviated, time: .shortened)
        return photo.isVideo ? Text("Video, \(date)") : Text("Photo, \(date)")
    }

    /// Fetches the whole photo and shrinks it to screen size, off the main
    /// thread. Videos wait for Play.
    private func load() async {
        image = nil
        fetchingVideo?.cancel()
        fetchingVideo = nil
        player?.pause()
        player = nil
        problem = nil
        guard !photo.isVideo else { return }
        do {
            let url = try await library.file(for: photo, on: deviceId)
            let picture = await Task.detached { ImageScaler.scaled(url, maxPixels: 2800) }.value
            guard !Task.isCancelled else { return }
            if let picture {
                image = NSImage(cgImage: picture, size: .zero)
            } else {
                problem = String(localized: "This Mac can't show this kind of picture. Open it instead.")
            }
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    private func play() async {
        problem = nil
        do {
            let url = try await library.file(for: photo, on: deviceId)
            guard !Task.isCancelled else { return }
            let player = AVPlayer(url: url)
            self.player = player
            player.play()
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }
}



