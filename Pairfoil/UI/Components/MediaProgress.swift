//
//  MediaProgress.swift
//  Pairfoil
//
//  How far into the phone's track playback is. The phone reports the
//  position only now and then, so it's run forward here at the speed the
//  phone reports.
//

import SwiftUI

struct MediaProgress: View {
    let track: NowPlaying
    /// Moves the phone's player there, in milliseconds. Nil draws a bar
    /// that can't be dragged.
    var onSeek: ((Int) -> Void)?
    /// Elapsed and remaining time beside the bar.
    var showsTimes = true

    /// Where a drag is, shown instead of the phone's position until the
    /// drag ends, so the phone's next report doesn't pull it back.
    @State private var draft: Double?
    @State private var isDragging = false
    @Environment(\.isOffScreen) private var isOffScreen

    var body: some View {
        // Redraws only while playing, and on screen; a paused track's
        // position doesn't move.
        TimelineView(.animation(minimumInterval: 0.5, paused: !track.isPlaying || isOffScreen)) { context in
            let position = draft ?? Double(track.position(at: context.date))
            let length = Double(track.length)
            HStack(spacing: 8) {
                if showsTimes {
                    time(position).frame(minWidth: 36, alignment: .leading)
                }
                bar(position: position, length: length)
                if showsTimes {
                    time(max(0, length - position), prefix: "-").frame(minWidth: 40, alignment: .trailing)
                }
            }
            .accessibilityElement(children: .contain)
        }
        // The phone's report after a seek takes over from the drag.
        .onChange(of: track.positionDate) {
            if !isDragging { draft = nil }
        }
    }

    @ViewBuilder
    private func bar(position: Double, length: Double) -> some View {
        let value = min(max(position, 0), length)
        if let onSeek, track.canSeek {
            Slider(value: Binding(
                get: { value },
                set: { newValue in
                    draft = newValue
                    // Arrow keys and VoiceOver move it without a drag, so
                    // there's no drag end to send it on.
                    if !isDragging { seek(onSeek) }
                }
            ), in: 0...length) {
                Text("Position")
            } onEditingChanged: { editing in
                isDragging = editing
                if !editing { seek(onSeek) }
            }
            .labelsHidden()
            .controlSize(.small)
            .accessibilityValue(Text("\(Self.format(value)) of \(Self.format(length))"))
        } else {
            ProgressView(value: value, total: length)
                .progressViewStyle(.linear)
                .accessibilityLabel(Text("Position"))
                .accessibilityValue(Text("\(Self.format(value)) of \(Self.format(length))"))
        }
    }

    private func seek(_ onSeek: (Int) -> Void) {
        guard let target = draft else { return }
        onSeek(Int(target))
        // Kept until the phone reports where it went, so the bar doesn't
        // jump back meanwhile; given up on if the phone never says.
        Task {
            try? await Task.sleep(for: .seconds(2))
            if !isDragging, draft == target { draft = nil }
        }
    }

    private func time(_ milliseconds: Double, prefix: String = "") -> some View {
        Text(verbatim: prefix + Self.format(milliseconds))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    /// "3:07", or "1:02:07" for an hour or more.
    nonisolated static func format(_ milliseconds: Double) -> String {
        let duration = Duration.milliseconds(Int64(max(0, milliseconds)))
        let pattern: Duration.TimeFormatStyle.Pattern = milliseconds >= 3_600_000 ? .hourMinuteSecond : .minuteSecond
        return duration.formatted(.time(pattern: pattern))
    }
}
