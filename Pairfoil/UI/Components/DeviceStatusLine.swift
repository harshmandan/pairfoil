//
//  DeviceStatusLine.swift
//  Pairfoil
//
//  How a device is doing, said the same way everywhere: the menu bar, the
//  sidebar, the overview and Settings. Each used to build its own, and they
//  disagreed on order, on colour and on when to repeat the network.
//

import SwiftUI

/// One fact about a device's state, in the order a status line shows it.
enum DeviceStatusItem: Hashable {
    /// How this Mac reaches it: the local network or Tailscale.
    case connection(viaTailscale: Bool)
    case battery(percent: Int, charging: Bool)
    /// The phone's mobile network, such as "5G".
    case network(String)
    /// The phone's Do Not Disturb is on.
    case doNotDisturb
    case lastSeen(Date)
    /// A state with nothing more to it: "Ready to pair", "Not nearby".
    case note(String)

    /// What a paired device that isn't connected says.
    static func away(lastSeen: Date?) -> [DeviceStatusItem] {
        lastSeen.map { [.lastSeen($0)] } ?? [.note(String(localized: "Not nearby"))]
    }

    /// The line as words alone, "Wi-Fi · 82% · 5G", for help tags and
    /// VoiceOver.
    static func summary(_ items: [DeviceStatusItem]) -> String {
        items.map(\.text).joined(separator: " · ")
    }

    /// The line as VoiceOver says it, with pauses where the eye sees dots,
    /// which it otherwise reads out.
    static func spokenSummary(_ items: [DeviceStatusItem]) -> String {
        items.map(\.text).joined(separator: ", ")
    }

    /// The words, except for `lastSeen`, which `DeviceStatusLine` keeps
    /// up to date as it ages.
    var text: String {
        switch self {
        case .connection(let viaTailscale): viaTailscale ? "Tailscale" : String(localized: "Wi-Fi")
        case .battery(let percent, _): percent.formatted(.percent)
        case .network(let name): name
        case .doNotDisturb: String(localized: "Do Not Disturb")
        case .lastSeen(let date): String(localized: "Last seen \(date.formatted(.relative(presentation: .named)))")
        case .note(let text): text
        }
    }

    var systemImage: String? {
        switch self {
        case .connection(let viaTailscale): viaTailscale ? "point.3.connected.trianglepath.dotted" : "wifi"
        case .battery(let percent, let charging): DeviceSymbols.battery(percent, charging: charging)
        case .network: "cellularbars"
        case .doNotDisturb: "moon.fill"
        case .lastSeen, .note: nil
        }
    }

    /// Green says it's connected or charging, red that the battery is low
    /// and not charging; the rest is quiet.
    var tint: Color {
        switch self {
        case .connection: .green
        case .battery(let percent, let charging): charging ? .green : (percent < 20 ? .red : .secondary)
        // Indigo, as Focus is drawn in the menu bar and on the phone.
        case .doNotDisturb: .indigo
        case .network, .lastSeen, .note: .secondary
        }
    }
}

extension DeviceViewModel {
    /// How the device is doing, for `DeviceStatusLine`.
    var statusItems: [DeviceStatusItem] {
        switch status {
        case .connected:
            let connection = DeviceStatusItem.connection(viaTailscale: isViaTailscale)
            var items = [connection]
            if let batteryPercent { items.append(.battery(percent: batteryPercent, charging: isCharging)) }
            // A tablet on Wi-Fi reports "Wi-Fi" as its network: said once.
            // Compared with the phone's own word, not the localised one.
            if let networkType, !networkType.isEmpty, isViaTailscale || networkType != "Wi-Fi" {
                items.append(.network(networkType))
            }
            if phoneDoNotDisturb?.isEnabled == true { items.append(.doNotDisturb) }
            return items
        case .available:
            return [.note(isAwaitingPairing ? String(localized: "Waiting for phone…") : String(localized: "Ready to pair"))]
        case .offline:
            return DeviceStatusItem.away(lastSeen: lastSeen)
        }
    }
}

struct DeviceStatusLine: View {
    enum Style {
        /// Coloured symbols with their words, set apart: the overview's header.
        case pills
        /// Small coloured symbols with their words: the menu bar.
        case labels
        /// Words alone, joined with dots: the sidebar, Settings.
        case text
    }

    let items: [DeviceStatusItem]
    var style: Style = .text

    init(_ items: [DeviceStatusItem], style: Style = .text) {
        self.items = items
        self.style = style
    }

    init(device: DeviceViewModel, style: Style = .text) {
        self.init(device.statusItems, style: style)
    }

    var body: some View {
        switch style {
        case .pills:
            HStack(spacing: 14) {
                ForEach(items, id: \.self) { item in
                    if let symbol = item.systemImage {
                        StatusPill(text: item.text, systemImage: symbol, tint: item.tint)
                    } else {
                        words(item)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        case .labels:
            HStack(spacing: 10) {
                ForEach(items, id: \.self) { item in
                    if let symbol = item.systemImage {
                        Label {
                            Text(item.text)
                        } icon: {
                            Image(systemName: symbol).foregroundStyle(item.tint)
                        }
                    } else {
                        words(item)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        case .text:
            // "Last seen" is always alone, and is the one part that ages.
            if items.count == 1, let item = items.first {
                words(item)
            } else {
                Text(DeviceStatusItem.summary(items))
                    .accessibilityLabel(DeviceStatusItem.spokenSummary(items))
            }
        }
    }

    @ViewBuilder
    private func words(_ item: DeviceStatusItem) -> some View {
        if case .lastSeen(let date) = item {
            RelativeTimeText(date) { String(localized: "Last seen \($0)") }
        } else {
            Text(item.text)
        }
    }
}
