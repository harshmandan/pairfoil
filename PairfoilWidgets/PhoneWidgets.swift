//
//  PhoneWidgets.swift
//  PairfoilWidgets
//
//  Battery, unread texts and now playing, for the phone Pairfoil's menu bar
//  acts on.
//

import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Battery

struct PhoneBatteryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShared.Kind.battery, provider: SnapshotProvider()) { entry in
            PhoneWidgetContainer(entry: entry) { BatteryView(device: $0) }
        }
        .configurationDisplayName("Phone Battery")
        .description("Your phone's charge, from Pairfoil.")
        .supportedFamilies([.systemSmall])
    }
}

private struct BatteryView: View {
    let device: WidgetSnapshot.Device

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DeviceLabel(device: device)
            Spacer(minLength: 0)
            if let battery = device.battery {
                Image(systemName: symbol(for: battery))
                    .font(.title2)
                    .foregroundStyle(LowBattery.isLow(battery.level, charging: battery.isCharging) ? Color.red : Color.primary)
                Text("\(battery.level)%")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(battery.isCharging ? "Charging" : "Battery")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("No battery reported")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func symbol(for battery: WidgetSnapshot.Battery) -> String {
        if battery.isCharging { return "battery.100percent.bolt" }
        switch battery.level {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

// MARK: - Unread texts

struct UnreadTextsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShared.Kind.unread, provider: SnapshotProvider()) { entry in
            PhoneWidgetContainer(entry: entry) { UnreadView(device: $0) }
        }
        .configurationDisplayName("Unread Texts")
        .description("How many texts on your phone are unread, and who sent the latest.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct UnreadView: View {
    let device: WidgetSnapshot.Device

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DeviceLabel(device: device)
            Spacer(minLength: 0)
            Image(systemName: device.unread.count > 0 ? "message.badge.filled.fill" : "message")
                .font(.title2)
                .foregroundStyle(device.unread.count > 0 ? Color.accentColor : Color.secondary)
            Text(device.unread.count, format: .number)
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if let sender = device.unread.latestSender, device.unread.count > 0 {
                Text("Latest from \(sender)")
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            } else {
                Text(device.unread.count == 1 ? "unread text" : "unread texts")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Now playing

struct PhoneNowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShared.Kind.nowPlaying, provider: SnapshotProvider()) { entry in
            PhoneWidgetContainer(entry: entry) { NowPlayingView(device: $0) }
        }
        .configurationDisplayName("Phone Now Playing")
        .description("What's playing on your phone, with play, pause and next.")
        .supportedFamilies([.systemMedium])
    }
}

private struct NowPlayingView: View {
    let device: WidgetSnapshot.Device

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DeviceLabel(device: device)
            Spacer(minLength: 0)
            if let track = device.nowPlaying {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.headline)
                        .lineLimit(2)
                    if let artist = track.artist {
                        Text(artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let player = track.player {
                        Text(player)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: 12) {
                    Button(intent: PlayPausePhoneMediaIntent(deviceId: device.id)) {
                        Image(systemName: track.isPlaying ? "pause.fill" : "play.fill")
                            .frame(width: 28, height: 20)
                    }
                    .accessibilityLabel(track.isPlaying ? Text("Pause") : Text("Play"))
                    Button(intent: NextPhoneTrackIntent(deviceId: device.id)) {
                        Image(systemName: "forward.fill")
                            .frame(width: 28, height: 20)
                    }
                    .accessibilityLabel(Text("Next Track"))
                }
            } else {
                Text("Nothing playing")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Shared pieces

private struct DeviceLabel: View {
    let device: WidgetSnapshot.Device

    var body: some View {
        Label(device.name, systemImage: device.symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

/// The phone's view, or why there's none to show.
private struct PhoneWidgetContainer<Content: View>: View {
    let entry: PhoneEntry
    @ViewBuilder let content: (WidgetSnapshot.Device) -> Content

    var body: some View {
        Group {
            switch entry.state {
            case .phone(let device):
                content(device)
            case .noPhone(paired: true):
                StatusView(symbol: "iphone.slash", text: "No phone connected")
            case .noPhone(paired: false):
                StatusView(symbol: "iphone.gen3.badge.plus", text: "No phone paired. Pair one in Pairfoil.")
            case .notRunning:
                StatusView(symbol: "power", text: "Open Pairfoil to see your phone")
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

private struct StatusView: View {
    let symbol: String
    let text: LocalizedStringKey

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
