//
//  DiagnosticsView.swift
//  Pairfoil
//
//  "Can't find your phone?": what this Mac looks like to a phone, what
//  Pairfoil has heard, and what that suggests. Users kept asking why their
//  phone and Mac don't see each other, and the answer was in logs they
//  couldn't read. It only reads; the one action it offers is the existing
//  Connect by Address.
//

import AppKit
import SwiftUI

struct DiagnosticsView: View {
    /// Closes the panel and opens Connect by Address.
    let onConnectByAddress: () -> Void
    /// Tests and previews pass their own; the panel reads the live state.
    var read: () -> DiagnosticsSnapshot = { DiagnosticsReader.snapshot() }

    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: DiagnosticsSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Can't Find Your Phone?")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("What Pairfoil sees on this Mac's network. Checking changes no settings.")
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 12)

            ScrollView {
                if let snapshot {
                    DiagnosticsContent(snapshot: snapshot)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 16)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                }
            }

            HStack {
                Button("Copy Details") { copyDetails() }
                    .disabled(snapshot == nil)
                    .help("Copy these details to paste into a bug report")
                Button("Check Again") { refresh() }
                Spacer()
                Button("Connect by Address…") { onConnectByAddress() }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
            // The soft edge, not a rule: what scrolls under the buttons fades.
            .background {
                EdgeBlurBar(edge: .bottom) { Color.clear }
            }
        }
        .frame(width: 560, height: 620)
        .onAppear(perform: refresh)
    }

    private func refresh() {
        snapshot = read()
    }

    private func copyDetails() {
        guard let snapshot else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(DiagnosticsReport.text(for: snapshot), forType: .string)
    }
}

private struct DiagnosticsContent: View {
    let snapshot: DiagnosticsSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(DiagnosticHint.hints(for: snapshot), id: \.self) { hint in
                    HintRow(hint: hint)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    if snapshot.visibleAddresses.isEmpty {
                        Text("No network addresses.").foregroundStyle(.secondary)
                    }
                    ForEach(snapshot.visibleAddresses, id: \.self) { address in
                        DiagnosticRow {
                            Text(verbatim: address.address)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                            Text(address.interfaceLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } value: {
                            Text(address.kindLabel).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            } label: {
                Text("This Mac")
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    ListenerRow(
                        title: snapshot.listeners.tcpPort.map { "TCP \(String($0))" } ?? "TCP 1716",
                        detail: "Phones connect here",
                        isOK: snapshot.listeners.tcpPort != nil)
                    ListenerRow(title: "UDP 1716", detail: "Phones' announcements arrive here",
                                isOK: snapshot.listeners.udpBound)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            } label: {
                Text("Listening")
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    if snapshot.heard.isEmpty {
                        Text("Nothing yet. A phone with KDE Connect open on the same network usually shows up within a few seconds.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(snapshot.heard) { heard in
                        HeardRow(heard: heard)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            } label: {
                Text("Heard Recently")
            }
        }
    }
}

private struct HintRow: View {
    let hint: DiagnosticHint

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                // One width for every symbol, so the text lines up: the
                // triangle is wider than the circles.
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(hint.title).bold()
                Text(hint.detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if hint == .localNetworkOff {
                    Button("Open Privacy Settings") { Permissions.shared.openLocalNetworkSettings() }
                        .buttonStyle(.link)
                }
            }
        }
    }

    private var symbol: String {
        switch hint.severity {
        case .problem: "exclamationmark.triangle.fill"
        case .warning: "exclamationmark.circle"
        case .info: "info.circle"
        }
    }

    private var color: Color {
        switch hint.severity {
        case .problem: .red
        case .warning: .orange
        case .info: .secondary
        }
    }
}

private struct ListenerRow: View {
    let title: String
    let detail: LocalizedStringKey
    let isOK: Bool

    var body: some View {
        DiagnosticRow {
            Text(verbatim: title).font(.system(.body, design: .monospaced))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        } value: {
            Label(isOK ? "Listening" : "Not listening",
                  systemImage: isOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(isOK ? .green : .red)
        }
    }
}

private struct HeardRow: View {
    let heard: HeardDevice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(heard.source == .failedConnection ? .orange : .secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            DiagnosticRow {
                Text(description)
                Text(verbatim: heard.host)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } value: {
                RelativeTimeText(heard.date).foregroundStyle(.secondary)
            }
        }
    }

    private var description: String {
        switch (heard.source, heard.name) {
        case (.announcement, let name?): String(localized: "\(name) announced itself")
        case (.announcement, nil): String(localized: "A device announced itself")
        case (.bonjour, let name?): String(localized: "Found \(name) over Bonjour")
        case (.bonjour, nil): String(localized: "Found a device over Bonjour")
        case (.failedConnection, let name?): String(localized: "Couldn't connect to \(name)")
        case (.failedConnection, nil): String(localized: "Couldn't connect")
        }
    }

    private var symbol: String {
        switch heard.source {
        case .announcement: "dot.radiowaves.left.and.right"
        case .bonjour: "bonjour"
        case .failedConnection: "bolt.horizontal.circle"
        }
    }
}

/// A label on the left and its value on the right. LabeledContent only
/// lines values up like this inside a Form, and a Form's grouped style
/// would put a second background inside each GroupBox.
private struct DiagnosticRow<Label: View, Value: View>: View {
    @ViewBuilder let label: Label
    @ViewBuilder let value: Value

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) { label }
            Spacer(minLength: 12)
            value
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Words

extension DiagnosticHint {
    var title: LocalizedStringResource {
        switch self {
        case .localNetworkOff: "Local Network access is off"
        case .tcpNotListening: "Pairfoil isn't accepting connections"
        case .tcpOnOtherPort(let port): "Pairfoil is using port \(String(port))"
        case .udpNotBound: "Pairfoil can't hear phones' announcements"
        case .noLocalNetwork: "This Mac isn't on a local network"
        case .publicAddress: "This Mac has a public address"
        case .onlyGlobalIPv6: "This Mac has only a public IPv6 address"
        case .peerOnPublicAddress: "A device is on a public address"
        case .vpn: "A VPN is on"
        case .tailscale: "Tailscale is on"
        case .nothingHeard: "No phone has answered yet"
        case .trustedNetworks: "Check KDE Connect's trusted networks"
        }
    }

    var detail: LocalizedStringResource {
        switch self {
        case .localNetworkOff:
            "Without it Pairfoil can't find or reach anything on your Wi-Fi. Turn it on in System Settings › Privacy & Security › Local Network."
        case .tcpNotListening:
            "Every port from 1716 to 1764 is in use by other apps, so phones can't connect to this Mac. Quit KDE Connect or other copies of Pairfoil; Pairfoil tries again every 10 seconds."
        case .tcpOnOtherPort(let port):
            "Port 1716 is in use by another app (KDE Connect itself?), so Pairfoil listens on \(String(port)). Phones learn the new port by themselves."
        case .udpNotBound:
            "Another app holds UDP port 1716, often KDE Connect for desktop. Phones can't find this Mac by themselves until it quits. Connect by Address still works."
        case .noLocalNetwork:
            "Join the same Wi-Fi network as your phone, or connect both to Tailscale."
        case .publicAddress(let address):
            "\(address) is a public address. KDE Connect on Android ignores devices on public addresses and only talks to private ones such as 192.168.x.x, without saying why. This happens on some campus, office and hotel networks. Tailscale works around it."
        case .onlyGlobalIPv6(let address):
            "This Mac has no IPv4 address on the network, only \(address). KDE Connect on Android drops connections from public IPv6 addresses. Tailscale works around it."
        case .peerOnPublicAddress(let address):
            "Pairfoil heard from \(address), a public address. KDE Connect on Android won't connect across public addresses, so a phone there may never connect."
        case .vpn(let names):
            "This Mac has a VPN or tunnel on (\(names.joined(separator: ", "))). Some VPNs send all traffic, your local network included, through the tunnel, or block local devices. If your phone doesn't appear, try with the VPN off, or allow local network access in its settings."
        case .tailscale(let address):
            "This Mac is \(address) on your tailnet. A phone on the same tailnet can connect from anywhere: use Connect by Address with its Tailscale address or name."
        case .nothingHeard:
            "Open KDE Connect on your phone and check it's on the same Wi-Fi as this Mac. Guest networks, and many office and hotel networks, stop devices from seeing each other; Connect by Address or Tailscale can get around that."
        case .trustedNetworks:
            "KDE Connect on Android can be limited to trusted Wi-Fi networks. If this network isn't on its list, or the phone treats it as untrusted, the phone ignores this Mac without saying so. Look in KDE Connect › Settings › Trusted networks."
        }
    }
}

extension InterfaceAddress {
    var interfaceLabel: String {
        switch interfaceKind {
        case .network: String(localized: "\(interface), Wi-Fi or Ethernet")
        case .tunnel: kind == .tailscale ? String(localized: "\(interface), Tailscale") : String(localized: "\(interface), VPN or tunnel")
        case .bridge: String(localized: "\(interface), shared network")
        case .loopback, .system: interface
        }
    }

    var kindLabel: String {
        switch kind {
        case .privateIPv4: String(localized: "Private")
        case .tailscale: String(localized: "Tailscale")
        case .uniqueLocalIPv6: String(localized: "Private IPv6")
        case .linkLocal: String(localized: "Link-local")
        case .publicIPv4: String(localized: "Public")
        case .globalIPv6: String(localized: "Public IPv6")
        case .loopback, .other: ""
        }
    }
}

/// Plain text for a bug report. English, like the log, so whoever reads
/// the report can.
nonisolated enum DiagnosticsReport {
    static func text(for snapshot: DiagnosticsSnapshot, now: Date = .now) -> String {
        var lines = ["Pairfoil network check"]
        lines.append("Addresses:")
        for address in snapshot.visibleAddresses {
            lines.append("  \(address.interface) \(address.address) (\(address.kind))")
        }
        lines.append("TCP: " + (snapshot.listeners.tcpPort.map { "listening on \($0)" } ?? "not listening"))
        lines.append("UDP 1716: " + (snapshot.listeners.udpBound ? "bound" : "not bound"))
        lines.append("Local Network access: " + (snapshot.localNetworkOff ? "off" : "on or unknown"))
        if let tailscale = snapshot.tailscaleIP { lines.append("Tailscale: \(tailscale)") }
        lines.append("Connected: " + (snapshot.connectedHosts.isEmpty ? "none" : snapshot.connectedHosts.joined(separator: ", ")))
        lines.append("Heard:")
        for heard in snapshot.heard {
            // Names are left out: they're often the owner's name.
            lines.append("  \(heard.source) \(heard.host) \(Int(now.timeIntervalSince(heard.date)))s ago")
        }
        lines.append("Hints: " + DiagnosticHint.hints(for: snapshot).map { "\($0)" }.joined(separator: ", "))
        return lines.joined(separator: "\n")
    }
}
