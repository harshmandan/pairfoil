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
    var library = RecentPhotos.shared

    @State private var image: NSImage?
    @State private var player: AVPlayer?
    @State private var problem: String?
    /// The video being fetched to play, stopped if the viewer moves on.
    @State private var fetchingVideo: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    private var index: Int? { photos.firstIndex(of: photo) }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                picture
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(16)
                HStack {
                    stepButton(-1, systemImage: "chevron.left", label: "Newer")
                    Spacer()
                    stepButton(1, systemImage: "chevron.right", label: "Older")
                }
                .padding(.horizontal, 12)
            }
            bar
        }
        .background(.background)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onAppear { isFocused = true }
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .onKeyPress(.space) { close(); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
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

    private var bar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(photo.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(photo.modified.formatted(date: .complete, time: .shortened)) · \(photo.size.formatted(.byteCount(style: .file)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let index {
                Text("\((index + 1).formatted()) of \(photos.count.formatted())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Group {
                Button("Copy", systemImage: "doc.on.doc") { library.copy(photo, on: deviceId) }
                Button("Save to \(DownloadFolder.shared.displayName)", systemImage: "arrow.down.circle") {
                    library.save(photo, on: deviceId)
                }
                if library.savedCopy(of: photo) != nil {
                    Button("Show in Finder", systemImage: "folder") { library.showInFinder(photo) }
                }
                Button("Open", systemImage: "arrow.up.forward.app") { library.open(photo, on: deviceId) }
                Button("Back to Photos", systemImage: "square.grid.2x2", action: close)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Divider() }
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
        select(next)
        return .handled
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
