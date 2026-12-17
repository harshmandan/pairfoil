//
//  NetworkDiagnostics.swift
//  Pairfoil
//
//  The facts behind "Can't find your phone?" and what they suggest. Pure:
//  the live readings (DiagnosticsReader) feed it, and tests feed it made-up
//  networks. Nothing here changes any setting.
//

import Foundation

/// One address on one of this Mac's network interfaces.
nonisolated struct InterfaceAddress: Hashable, Sendable {
    let interface: String
    let address: String

    var isIPv6: Bool { address.contains(":") }
    var kind: AddressKind { AddressKind(address) }
    var interfaceKind: InterfaceKind { InterfaceKind(interface) }
}

/// What an address is, as far as reaching a phone goes.
nonisolated enum AddressKind: Hashable, Sendable {
    case loopback
    case linkLocal
    /// 10/8, 172.16/12, 192.168/16: a home or office network.
    case privateIPv4
    /// 100.64/10 or fd7a:115c:a1e0::/48.
    case tailscale
    /// fc00::/7, the IPv6 counterpart of a private address.
    case uniqueLocalIPv6
    case publicIPv4
    case globalIPv6
    case other

    init(_ raw: String) {
        // A link-local IPv6 address carries its interface: fe80::1%en0.
        let address = raw.split(separator: "%").first.map(String.init)?.lowercased() ?? raw
        if TailscaleDiscovery.isTailscaleAddress(address) {
            self = .tailscale
        } else if address.contains(":") {
            self = Self.ipv6Kind(address)
        } else {
            self = Self.ipv4Kind(address)
        }
    }

    private static func ipv4Kind(_ address: String) -> AddressKind {
        let octets = address.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy((0...255).contains) else { return .other }
        switch (octets[0], octets[1]) {
        case (127, _): return .loopback
        case (169, 254): return .linkLocal
        case (10, _), (192, 168): return .privateIPv4
        case (172, 16...31): return .privateIPv4
        case (0, _), (224...255, _): return .other
        default: return .publicIPv4
        }
    }

    private static func ipv6Kind(_ address: String) -> AddressKind {
        if address == "::1" { return .loopback }
        let firstGroup = address.split(separator: ":", omittingEmptySubsequences: false).first ?? ""
        guard let value = UInt16(firstGroup, radix: 16) else { return .other }
        if value & 0xFFC0 == 0xFE80 { return .linkLocal }
        if value & 0xFE00 == 0xFC00 { return .uniqueLocalIPv6 }
        if value & 0xE000 == 0x2000 { return .globalIPv6 }
        return .other
    }

    /// Whether KDE Connect on Android takes a connection from it. It drops
    /// public addresses without a word (KDE meta#34, bug 521261), keeping
    /// private, link-local, CGNAT (Tailscale) and unique-local ones.
    var isAcceptedByAndroid: Bool {
        switch self {
        case .loopback, .linkLocal, .privateIPv4, .tailscale, .uniqueLocalIPv6: true
        case .publicIPv4, .globalIPv6, .other: false
        }
    }
}

nonisolated enum InterfaceKind: Hashable, Sendable {
    /// en0, en1…: Wi-Fi or Ethernet. Which one isn't knowable without
    /// asking CoreWLAN, and doesn't change the advice.
    case network
    /// utun, ipsec, ppp: VPNs, Tailscale, and some of macOS's own services.
    case tunnel
    /// bridge100: Internet Sharing, or a virtual machine's network.
    case bridge
    case loopback
    /// AirDrop's awdl and llw, and other links nobody needs to see.
    case system

    init(_ name: String) {
        func starts(_ prefixes: String...) -> Bool { prefixes.contains { name.hasPrefix($0) } }
        if starts("en") { self = .network }
        else if starts("utun", "ipsec", "ppp", "tun", "tap", "wg") { self = .tunnel }
        else if starts("bridge") { self = .bridge }
        else if starts("lo") { self = .loopback }
        else { self = .system }
    }
}

/// Which of the sockets phones need are open in this process.
nonisolated struct ListenerState: Equatable, Sendable {
    /// The TCP port Pairfoil accepts connections on, if it's listening.
    var tcpPort: UInt16?
    /// UDP 1716, where phones' announcements arrive.
    var udpBound: Bool

    /// From this process's sockets: the listener's port counts only if a
    /// socket is actually listening on it, as a failed bind leaves the
    /// port the service last chose.
    static func from(sockets: [OwnSocket], expectedTCPPort: UInt16) -> ListenerState {
        let tcp = expectedTCPPort != 0
            && sockets.contains { $0.isTCP && $0.isListening && $0.localPort == expectedTCPPort }
        let udp = sockets.contains { !$0.isTCP && $0.localPort == UDPDiscoveryService.defaultPort }
        return ListenerState(tcpPort: tcp ? expectedTCPPort : nil, udpBound: udp)
    }
}

nonisolated struct OwnSocket: Hashable, Sendable {
    let isTCP: Bool
    let localPort: UInt16
    let isListening: Bool
}

/// Something heard recently, with the device's name where it's known.
nonisolated struct HeardDevice: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Sendable { case announcement, bonjour, failedConnection }

    let id: UUID
    let source: Source
    let name: String?
    let host: String
    let date: Date
}

/// Everything the panel shows, read at one moment.
nonisolated struct DiagnosticsSnapshot: Equatable, Sendable {
    var addresses: [InterfaceAddress]
    var listeners: ListenerState
    var localNetworkOff: Bool
    var heard: [HeardDevice]
    /// Addresses of devices connected now.
    var connectedHosts: [String]
    /// Tailscale's own answer, when it's running.
    var tailscaleIP: String?

    /// Addresses worth showing: not loopback or AirDrop, and not the
    /// link-local-only tunnels macOS keeps for its own services.
    var visibleAddresses: [InterfaceAddress] {
        addresses.filter { address in
            switch address.interfaceKind {
            case .loopback, .system: false
            case .tunnel: address.kind != .linkLocal
            case .network, .bridge: true
            }
        }
    }

    /// Wi-Fi and Ethernet addresses, where phones on the same network are.
    var localNetworkAddresses: [InterfaceAddress] {
        addresses.filter { [.network, .bridge].contains($0.interfaceKind) && $0.kind != .linkLocal }
    }
}

nonisolated enum DiagnosticHint: Hashable, Sendable {
    case localNetworkOff
    case tcpNotListening
    case tcpOnOtherPort(UInt16)
    case udpNotBound
    /// No Wi-Fi or Ethernet address at all.
    case noLocalNetwork
    /// This Mac's only local IPv4 address is public, so Android ignores it.
    case publicAddress(String)
    /// No usable IPv4, only global IPv6, which Android also drops.
    case onlyGlobalIPv6(String)
    /// A device was heard from or dialled at a public address.
    case peerOnPublicAddress(String)
    /// VPN tunnels that may carry or block the local network.
    case vpn([String])
    case tailscale(String)
    /// Nothing announced itself and nothing is connected.
    case nothingHeard
    /// KDE Connect's own "Trusted networks" setting; always worth a look.
    case trustedNetworks

    var severity: Severity {
        switch self {
        case .localNetworkOff, .tcpNotListening, .udpNotBound, .noLocalNetwork, .publicAddress, .onlyGlobalIPv6, .peerOnPublicAddress:
            .problem
        case .vpn, .nothingHeard:
            .warning
        case .tcpOnOtherPort, .tailscale, .trustedNetworks:
            .info
        }
    }

    enum Severity: Int, Comparable, Sendable {
        case problem, warning, info
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Problems first, then warnings, then tips, each in the order found.
    static func hints(for snapshot: DiagnosticsSnapshot) -> [DiagnosticHint] {
        var hints: [DiagnosticHint] = []
        if snapshot.localNetworkOff { hints.append(.localNetworkOff) }

        switch snapshot.listeners.tcpPort {
        case nil: hints.append(.tcpNotListening)
        case let port? where port != UDPDiscoveryService.defaultPort: hints.append(.tcpOnOtherPort(port))
        default: break
        }
        if !snapshot.listeners.udpBound { hints.append(.udpNotBound) }

        let local = snapshot.localNetworkAddresses
        let localIPv4 = local.filter { !$0.isIPv6 }
        if local.isEmpty {
            hints.append(.noLocalNetwork)
        } else if !localIPv4.isEmpty, !localIPv4.contains(where: \.kind.isAcceptedByAndroid),
                  let first = localIPv4.first {
            hints.append(.publicAddress(first.address))
        } else if localIPv4.isEmpty, !local.contains(where: \.kind.isAcceptedByAndroid),
                  let global = local.first(where: { $0.kind == .globalIPv6 }) {
            hints.append(.onlyGlobalIPv6(global.address))
        }

        let peerHosts = snapshot.heard.map(\.host) + snapshot.connectedHosts
        if let publicPeer = peerHosts.first(where: { !AddressKind($0).isAcceptedByAndroid }) {
            hints.append(.peerOnPublicAddress(publicPeer))
        }

        let tunnels = snapshot.addresses.filter { $0.interfaceKind == .tunnel && $0.kind != .linkLocal }
        let vpnNames = Set(tunnels.filter { $0.kind != .tailscale }.map(\.interface)).sorted()
        if !vpnNames.isEmpty { hints.append(.vpn(vpnNames)) }
        if let tailscale = snapshot.tailscaleIP ?? tunnels.first(where: { $0.kind == .tailscale })?.address {
            hints.append(.tailscale(tailscale))
        }

        if snapshot.heard.allSatisfy({ $0.source == .failedConnection }), snapshot.connectedHosts.isEmpty {
            hints.append(.nothingHeard)
        }
        hints.append(.trustedNetworks)
        // Stable: hints of one severity keep the order they were found in.
        return hints.enumerated()
            .sorted { ($0.element.severity, $0.offset) < ($1.element.severity, $1.offset) }
            .map(\.element)
    }
}
