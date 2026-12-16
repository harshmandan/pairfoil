//
//  PopoverMore.swift
//  Pairfoil
//
//  The ⋯ button at the popover's top and the real menu it opens: pausing
//  notifications, pairing, the window, Settings and Quit. And the banner
//  that says notifications are paused, with Resume.
//

import AppKit
import SwiftUI

/// What the More menu does, handed in by the popover, which knows how to
/// open its windows and close itself.
struct PopoverMoreActions {
    let pairPhone: () -> Void
    let openPairfoil: () -> Void
    let openSettings: () -> Void
}

struct PopoverMoreMenu: View {
    /// False with no phone paired: there's nothing to pause. A pause
    /// already running can still be ended.
    let canPause: Bool
    let actions: PopoverMoreActions
    var pause = PairfoilPause.shared
    var keepAwake = KeepAwake.shared
    var updates = UpdateController.shared

    var body: some View {
        Menu {
            // Rare states first, where they're seen; each only while it holds.
            if let release = updates.availableRelease {
                Button("Update to Pairfoil \(release.version.description)…") { updates.showWindow() }
            }
            if keepAwake.isOn {
                Button("Let This Mac Sleep") { keepAwake.turnOff() }
            }
            if updates.availableRelease != nil || keepAwake.isOn {
                Divider()
            }
            pauseItems
            Divider()
            Button("Pair a Phone…", action: actions.pairPhone)
            Button("Open Pairfoil", action: actions.openPairfoil)
            Button("Pairfoil Settings…", action: actions.openSettings)
                .keyboardShortcut(",", modifiers: .command)
            Divider()
            Button("Quit Pairfoil") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(.primary.opacity(0.06), in: .circle)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More")
        .help("More")
    }

    @ViewBuilder private var pauseItems: some View {
        if pause.isPaused {
            Button("Resume Notifications") { pause.resume() }
        } else if canPause {
            Menu("Pause Notifications") {
                Button("For 1 Hour") { pause.pause(for: 3600) }
                // Only while there's an evening still to come today.
                if PauseState.thisEvening(after: .now) != nil {
                    Button("Until This Evening") { pause.pauseUntilThisEvening() }
                }
                Button("Until Tomorrow Morning") { pause.pauseUntilTomorrow() }
                Divider()
                Button("Until I Resume") { pause.pauseIndefinitely() }
            }
        }
    }
}

/// Under the header while notifications are paused: until when, how long
/// is left, and Resume.
struct PopoverPauseBanner: View {
    var pause = PairfoilPause.shared

    var body: some View {
        if let until = pause.until {
            HStack(spacing: 10) {
                Image(systemName: "bell.slash.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: PopoverMetrics.iconSize, height: PopoverMetrics.iconSize)
                    .background(Circle().fill(.indigo))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Notifications Paused")
                        .font(PopoverMetrics.titleFont)
                    // The minutes left count down while the popover is open.
                    // The timeline's first date is the start of the minute,
                    // which would count one minute too many.
                    TimelineView(.everyMinute) { context in
                        Text(MenuBarFeed.pauseDetail(until: until, now: max(context.date, .now)))
                            .font(PopoverMetrics.statusFont)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                Button("Resume") { pause.resume() }
                    .help("Show notifications again")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: Metrics.Radius.tile, style: .continuous))
            .accessibilityElement(children: .combine)
        }
    }
}
