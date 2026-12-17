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
    /// Where a photo sits in the grid, in the page's space: it grows from
    /// there on opening and shrinks back on closing, as in Photos.
    var gridFrame: (PhonePhoto) -> CGRect? = { _ in nil }
    var library = RecentPhotos.shared
    /// Grown to full size; false while opening or closing.
    @State private var isPresented = false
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
    /// Two-finger swipes on the trackpad, sideways, step through photos.
    @State private var swipe = SwipeTracker()
    /// The side the next photo slides in from, as a carousel.
    @State private var slideFrom: Edge = .trailing

    var body: some View {
        ZStack {
            PhotoSlide(photo: photo, deviceId: deviceId, library: library)
                .scaleEffect(zoom, anchor: zoomAnchor)
                .offset(pan)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(zoom > 1 ? 0 : 16)
                .clipped()
                .contentShape(.rect)
                .gesture(magnify.simultaneously(with: drag))
                .onTapGesture(count: 2) { toggleZoom() }
                // Each photo its own view, so stepping slides the next one in.
                .id(photo)
                .transition(.push(from: slideFrom))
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
        // The pages' neutral grey: the window's own colour takes a tint
        // from the wallpaper, which showed blue around the photo.
        // Grows from the photo's place in the grid, the page dimming in
        // behind it, and shrinks back there on closing.
        .modifier(GrowFrom(rect: gridFrame(photo), size: size, isPresented: isPresented))
        .background(Color.pageBackground.opacity(isPresented ? 1 : 0))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .toolbar { toolbar }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onAppear {
            withAnimation(.spring(duration: 0.35, bounce: 0.1)) { isPresented = true }
            isFocused = true
            swipe.start { offset in _ = step(offset) }
        }
        .onChange(of: photo) {
            // The handler sees this photo, not the one shown when it began.
            swipe.onSwipe = { offset in _ = step(offset) }
        }
        .onChange(of: zoom) { swipe.isZoomed = zoom > 1 }
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .onKeyPress(.space) { dismiss(); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        // Escape reaches here whatever holds the focus.
        .onExitCommand(perform: dismiss)
        .onChange(of: photo) { resetZoom() }
        .onDisappear { swipe.stop() }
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
        withAnimation(.spring(duration: 0.3, bounce: 0)) {
            isPresented = false
        } completion: {
            close()
        }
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
        // The next photo slides in from its side, as a carousel.
        slideFrom = offset > 0 ? .trailing : .leading
        withAnimation(.easeInOut(duration: 0.28)) { select(next) }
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
                PhotoImage(url: RecentPhotos.shared.gallery(for: deviceId).thumbnailURLIfMade(photo), isVideo: photo.isVideo)
                    .scaledToFit()
                    .blur(radius: photo.isVideo ? 0 : 2)
                if let progress = library.fetching[photo] {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .padding(10)
                        .background(.regularMaterial, in: .circle)
                } else if photo.isVideo {
                    Button {
                        fetchingVideo = Task { await play() }
                    } label: {
                        Label("Play (\(photo.size.formatted(.byteCount(style: .file))))", systemImage: "play.fill")
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .help("Fetches the whole video from the phone")
                } else if let problem {
                    Text(problem)
                        .padding(10)
                        .background(.regularMaterial, in: .rect(cornerRadius: 8))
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
            let picture = await Task.detached { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2800,
                ] as CFDictionary)
            }.value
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

/// Scaled and moved onto a grid cell until presented.
private struct GrowFrom: ViewModifier {
    let rect: CGRect?
    let size: CGSize
    let isPresented: Bool

    func body(content: Content) -> some View {
        if let rect, size.width > 0, size.height > 0, !isPresented {
            let scale = max(rect.width / size.width, rect.height / size.height)
            content
                .scaleEffect(scale)
                .offset(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2)
                .opacity(0.4)
        } else {
            content.opacity(isPresented || rect == nil ? 1 : 0)
        }
    }
}


/// Two-finger swipes sideways on the trackpad, seen through the window's
/// scroll events: SwiftUI has no swipe gesture on the Mac. One step per
/// swipe, not per event, and not while the photo is zoomed (then the
/// fingers move it).
@MainActor
final class SwipeTracker {
    var onSwipe: (Int) -> Void = { _ in }
    var isZoomed = false
    private var monitor: Any?
    private var travel: CGFloat = 0
    private var stepped = false
    private static let distance: CGFloat = 60

    func start(_ onSwipe: @escaping (Int) -> Void) {
        self.onSwipe = onSwipe
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            // Only plain values cross into the main actor; the event stays here.
            let precise = event.hasPreciseScrollingDeltas
            let phase = event.phase.rawValue
            let (dx, dy) = (event.scrollingDeltaX, event.scrollingDeltaY)
            let consumed = MainActor.assumeIsolated {
                self?.handle(precise: precise, phase: NSEvent.Phase(rawValue: phase), dx: dx, dy: dy) ?? false
            }
            return consumed ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Whether the event was a sideways swipe, used up here.
    private func handle(precise: Bool, phase: NSEvent.Phase, dx: CGFloat, dy: CGFloat) -> Bool {
        guard precise, !isZoomed else { return false }
        if phase == .began {
            travel = 0
            stepped = false
        }
        guard abs(dx) > abs(dy) || travel != 0 else { return false }
        if phase == .changed || phase == .began {
            travel += dx
            if !stepped, abs(travel) > Self.distance {
                stepped = true
                // Fingers moving left bring in the next (older) photo.
                onSwipe(travel < 0 ? 1 : -1)
            }
        }
        if phase == .ended || phase == .cancelled { travel = 0 }
        // The momentum after a swipe is the swipe's too.
        return true
    }
}
