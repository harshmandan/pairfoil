//
//  PopoverNowPlaying.swift
//  Pairfoil
//
//  What the phone is playing: a row with the album art, the track and its
//  artist, and play/pause and next at the trailing edge.
//

import SwiftUI

struct PopoverNowPlaying: View {
    let device: DeviceViewModel
    /// Opens the phone's overview, where the full player is.
    let open: () -> Void

    var body: some View {
        PopoverSectionLabel(title: String(localized: "Now Playing"))
        VStack(alignment: .leading, spacing: 2) {
            MenuRow(title: device.nowPlayingTitle ?? "",
                    subtitle: device.nowPlayingArtist,
                    icon: .picture(device.albumArt, placeholder: "music.note"),
                    focusID: "now-playing",
                    action: open) {
                HStack(spacing: 10) {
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
            // A thin bar with no times: the popover is a glance, and the
            // main window has the scrubber.
            if let track = device.nowPlayingTrack, track.length > 0 {
                MediaProgress(track: track, showsTimes: false)
                    .controlSize(.mini)
                    .padding(.leading, PopoverMetrics.textInset + PopoverMetrics.iconSize + 9)
                    .padding(.trailing, PopoverMetrics.textInset)
                    .padding(.bottom, 3)
            }
        }
    }
}
