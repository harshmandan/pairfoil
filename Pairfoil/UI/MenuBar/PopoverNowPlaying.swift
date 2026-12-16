//
//  PopoverNowPlaying.swift
//  Pairfoil
//
//  What the phone is playing: the album art, the track and its artist with
//  a thin progress bar under them, and previous, play/pause and next at the
//  trailing edge. The phone's media volume follows, while it can be set.
//

import SwiftUI

struct PopoverNowPlaying: View {
    let device: DeviceViewModel
    /// The phone's chip, on the All tab.
    var chip: PhoneChip.Info?
    /// Opens the phone's overview, where the full player is.
    let open: () -> Void

    private static let artSize: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PopoverSectionHeader(String(localized: "Now Playing"))
            PopoverRow(focusID: "now-playing",
                       accessibilityLabel: [device.nowPlayingTitle, device.nowPlayingArtist]
                           .compactMap { $0 }.joined(separator: ", "),
                       verticalPadding: 4,
                       action: open) {
                HStack(spacing: 10) {
                    art
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(device.nowPlayingTitle ?? "")
                                .font(PopoverMetrics.titleFont)
                                .lineLimit(1)
                            if let chip { PhoneChip(info: chip) }
                        }
                        if let artist = device.nowPlayingArtist, !artist.isEmpty {
                            Text(artist)
                                .font(PopoverMetrics.bodyFont)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        // A thin bar with no times: the popover is a glance,
                        // and the main window has the scrubber.
                        if let track = device.nowPlayingTrack, track.length > 0 {
                            MediaProgress(track: track, showsTimes: false)
                                .controlSize(.mini)
                                .padding(.top, 3)
                        }
                    }
                }
            } trailing: {
                HStack(spacing: 4) {
                    Button("Previous", systemImage: "backward.fill") { device.previousMedia() }
                    Button(device.nowPlayingIsPlaying ? "Pause" : "Play",
                           systemImage: device.nowPlayingIsPlaying ? "pause.fill" : "play.fill") {
                        device.playPauseMedia()
                    }
                    .contentTransition(.symbolEffect(.replace))
                    Button("Next", systemImage: "forward.fill") { device.nextMedia() }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .font(.system(size: 13))
            }
            PopoverVolume(device: device)
                .padding(.top, 6)
        }
    }

    @ViewBuilder private var art: some View {
        Group {
            if let image = device.albumArt {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.primary.opacity(0.1))
            }
        }
        .frame(width: Self.artSize, height: Self.artSize)
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }
}
