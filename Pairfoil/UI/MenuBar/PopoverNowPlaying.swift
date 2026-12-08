//
//  PopoverNowPlaying.swift
//  Pairfoil
//
//  What the phone is playing, with play, pause and next.
//

import SwiftUI

struct PopoverNowPlaying: View {
    let device: DeviceViewModel

    var body: some View {
        PopoverCard {
            VStack(spacing: 8) {
                trackRow
                // A thin bar with no times: the popover is a glance, and the
                // main window has the scrubber.
                if let track = device.nowPlayingTrack, track.length > 0 {
                    MediaProgress(track: track, showsTimes: false)
                        .controlSize(.mini)
                }
            }
        }
    }

    private var trackRow: some View {
        HStack(spacing: 10) {
            Group {
                if let image = device.albumArt {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "music.note")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.quaternary)
                }
            }
            .frame(width: 38, height: 38)
            .clipShape(.rect(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(device.nowPlayingTitle ?? "")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(device.nowPlayingArtist ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // "Song, Artist" in one stop, as the two lines read.
            .accessibilityElement(children: .combine)

            Spacer(minLength: 4)

            HStack(spacing: 12) {
                Button(device.nowPlayingIsPlaying ? "Pause" : "Play",
                       systemImage: device.nowPlayingIsPlaying ? "pause.fill" : "play.fill") {
                    device.playPauseMedia()
                }
                .contentTransition(.symbolEffect(.replace))
                Button("Next", systemImage: "forward.fill") { device.nextMedia() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.title3)
        }
    }
}
