//
//  NetworkDiagnosticsTests.swift
//  PairfoilTests
//
//  "Can't find your phone?" on made-up networks: how addresses are read,
//  which sockets count, and what the panel suggests.
//

import Foundation
import Testing
@testable import Pairfoil

struct AddressKindTests {
    @Test(arguments: [
        ("192.168.1.20", AddressKind.privateIPv4),
        ("10.0.0.5", .privateIPv4),
        ("172.16.4.1", .privateIPv4),
        ("172.31.255.1", .privateIPv4),
        ("172.32.0.1", .publicIPv4),
        ("100.101.102.103", .tailscale),
        ("100.63.0.1", .publicIPv4),
        ("141.30.2.9", .publicIPv4),
        ("169.254.10.2", .linkLocal),
        ("127.0.0.1", .loopback),
        ("fe80::1c2b:3aff:fe4d:5e6f%en0", .linkLocal),
        ("fd7a:115c:a1e0::1234", .tailscale),
        ("fd12:3456::1", .uniqueLocalIPv6),
        ("2a02:810d:1234::5", .globalIPv6),
        ("::1", .loopback),
        ("not an address", .other),
    ])
    func addressesAreClassified(address: String, expected: AddressKind) {
        #expect(AddressKind(address) == expected)
    }

    @Test func androidOnlyTakesPrivateAddresses() {
        #expect(AddressKind("192.168.1.2").isAcceptedByAndroid)
        #expect(AddressKind("100.70.1.2").isAcceptedByAndroid)
        #expect(AddressKind("fd00::2").isAcceptedByAndroid)
        #expect(!AddressKind("141.30.2.9").isAcceptedByAndroid)
        #expect(!AddressKind("2a02:810d::5").isAcceptedByAndroid)
    }

    @Test(arguments: [
        ("en0", InterfaceKind.network), ("en7", .network), ("utun3", .tunnel), ("ipsec0", .tunnel),
        ("bridge100", .bridge), ("lo0", .loopback), ("awdl0", .system), ("llw0", .system),
    ])
    func interfacesAreClassified(name: String, expected: InterfaceKind) {
        #expect(InterfaceKind(name) == expected)
    }
}

struct ListenerStateTests {
    private let listening = [
        OwnSocket(isTCP: true, localPort: 1716, isListening: true),
        OwnSocket(isTCP: false, localPort: 1716, isListening: false),
        // An open connection on the same port isn't the listener.
        OwnSocket(isTCP: true, localPort: 52000, isListening: false),
    ]

    @Test func bothOpenIsAllGood() {
        #expect(ListenerState.from(sockets: listening, expectedTCPPort: 1716) == ListenerState(tcpPort: 1716, udpBound: true))
    }

    @Test func aPortTheListenerChoseButIsntListeningOnDoesntCount() {
        #expect(ListenerState.from(sockets: listening, expectedTCPPort: 1717).tcpPort == nil)
        #expect(ListenerState.from(sockets: listening, expectedTCPPort: 0).tcpPort == nil)
    }

    @Test func aConnectionIsNotAListener() {
        let sockets = [OwnSocket(isTCP: true, localPort: 1716, isListening: false)]
        #expect(ListenerState.from(sockets: sockets, expectedTCPPort: 1716) == ListenerState(tcpPort: nil, udpBound: false))
    }
}

struct DiagnosticHintTests {
    private func snapshot(
        addresses: [(String, String)] = [("en0", "192.168.1.20"), ("en0", "fe80::1%en0")],
        tcpPort: UInt16? = 1716, udpBound: Bool = true, localNetworkOff: Bool = false,
        heard: [(HeardDevice.Source, String)] = [(.announcement, "192.168.1.31")],
        connected: [String] = [], tailscaleIP: String? = nil
    ) -> DiagnosticsSnapshot {
        DiagnosticsSnapshot(
            addresses: addresses.map { InterfaceAddress(interface: $0.0, address: $0.1) },
            listeners: ListenerState(tcpPort: tcpPort, udpBound: udpBound),
            localNetworkOff: localNetworkOff,
            heard: heard.map { HeardDevice(id: UUID(), source: $0.0, name: "Pixel", host: $0.1, date: .now) },
            connectedHosts: connected,
            tailscaleIP: tailscaleIP)
    }

    @Test func aHealthyNetworkOnlyGetsTheTrustedNetworksTip() {
        #expect(DiagnosticHint.hints(for: snapshot()) == [.trustedNetworks])
    }

    @Test func listenerProblemsComeFirst() {
        let hints = DiagnosticHint.hints(for: snapshot(tcpPort: nil, udpBound: false, localNetworkOff: true))
        #expect(Array(hints.prefix(3)) == [.localNetworkOff, .tcpNotListening, .udpNotBound])
        #expect(hints.last == .trustedNetworks)
    }

    @Test func anotherTCPPortIsOnlyATip() {
        let hints = DiagnosticHint.hints(for: snapshot(tcpPort: 1717))
        #expect(hints == [.tcpOnOtherPort(1717), .trustedNetworks])
    }

    /// KDE meta#34: Android drops a Mac on a public address without a word.
    @Test func aPublicAddressOnWiFiIsCalledOut() {
        let hints = DiagnosticHint.hints(for: snapshot(addresses: [("en0", "141.30.2.9")], heard: [(.announcement, "141.30.2.40")]))
        #expect(hints.contains(.publicAddress("141.30.2.9")))
        #expect(hints.contains(.peerOnPublicAddress("141.30.2.40")))
        #expect(hints.first?.severity == .problem)
    }

    @Test func aPrivateAddressBesideAPublicOneIsFine() {
        let hints = DiagnosticHint.hints(for: snapshot(addresses: [("en0", "141.30.2.9"), ("en1", "192.168.0.4")]))
        #expect(!hints.contains(.publicAddress("141.30.2.9")))
    }

    @Test func onlyGlobalIPv6IsCalledOut() {
        let hints = DiagnosticHint.hints(for: snapshot(addresses: [("en0", "fe80::1%en0"), ("en0", "2a02:810d::5")]))
        #expect(hints.contains(.onlyGlobalIPv6("2a02:810d::5")))
    }

    @Test func globalIPv6BesideAPrivateIPv4IsFine() {
        let hints = DiagnosticHint.hints(for: snapshot(addresses: [("en0", "192.168.1.20"), ("en0", "2a02:810d::5")]))
        #expect(hints == [.trustedNetworks])
    }

    @Test func noWiFiOrEthernetAddressIsAProblem() {
        let hints = DiagnosticHint.hints(for: snapshot(addresses: [("lo0", "127.0.0.1"), ("en0", "fe80::1%en0")]))
        #expect(hints.first == .noLocalNetwork)
    }

    @Test func aVPNIsNamedButTailscaleAndSystemTunnelsAreNot() {
        let hints = DiagnosticHint.hints(for: snapshot(addresses: [
            ("en0", "192.168.1.20"),
            ("utun0", "fe80::abcd%utun0"),       // macOS's own, link-local only
            ("utun4", "100.88.1.2"),             // Tailscale
            ("utun6", "10.8.0.3"),               // a VPN
            ("utun6", "fd00:8::3"),
        ]))
        #expect(hints.contains(.vpn(["utun6"])))
        #expect(hints.contains(.tailscale("100.88.1.2")))
    }

    @Test func tailscalesOwnAnswerWinsOverTheTunnelAddress() {
        let hints = DiagnosticHint.hints(for: snapshot(tailscaleIP: "100.64.0.9"))
        #expect(hints.contains(.tailscale("100.64.0.9")))
    }

    @Test func silenceSuggestsCheckingTheNetwork() {
        #expect(DiagnosticHint.hints(for: snapshot(heard: [])).contains(.nothingHeard))
        // Only failed dials is still silence from phones.
        #expect(DiagnosticHint.hints(for: snapshot(heard: [(.failedConnection, "192.168.1.31")])).contains(.nothingHeard))
        // A connected phone isn't silence, even with nothing announced.
        #expect(!DiagnosticHint.hints(for: snapshot(heard: [], connected: ["192.168.1.31"])).contains(.nothingHeard))
    }

    @Test func visibleAddressesLeaveOutLoopbackAirDropAndSystemTunnels() {
        let shown = snapshot(addresses: [
            ("lo0", "127.0.0.1"), ("awdl0", "fe80::1%awdl0"), ("utun0", "fe80::2%utun0"),
            ("en0", "192.168.1.20"), ("utun4", "100.88.1.2"),
        ]).visibleAddresses.map(\.address)
        #expect(shown == ["192.168.1.20", "100.88.1.2"])
    }
}

@MainActor
struct DiagnosticsGatheringTests {
    @Test func eventsBecomeNamedRowsNewestFirst() {
        let events = DiscoveryEvents()
        let start = Date(timeIntervalSince1970: 1000)
        events.record(.identity(deviceId: "a", name: "Pixel"), host: "192.168.1.31", at: start)
        events.record(.bonjour(deviceId: "b"), host: "192.168.1.32", at: start.addingTimeInterval(1))
        events.record(.dialFailed(deviceId: "c"), host: "192.168.1.33", at: start.addingTimeInterval(2))
        events.record(.dialFailed(deviceId: nil), host: "192.168.1.34", at: start.addingTimeInterval(3))

        let rows = DiagnosticsReader.heard(from: events.events, names: ["b": "Galaxy", "c": "Old Phone"])
        #expect(rows.map(\.host) == ["192.168.1.34", "192.168.1.33", "192.168.1.32", "192.168.1.31"])
        #expect(rows.map(\.name) == [nil, "Old Phone", "Galaxy", "Pixel"])
        #expect(rows.map(\.source) == [.failedConnection, .failedConnection, .bonjour, .announcement])
    }

    @Test func aRepeatedAnnouncementMovesUpInsteadOfPilingUp() {
        let events = DiscoveryEvents()
        let start = Date(timeIntervalSince1970: 1000)
        events.record(.identity(deviceId: "a", name: "Pixel"), host: "192.168.1.31", at: start)
        events.record(.bonjour(deviceId: "b"), host: "192.168.1.32", at: start.addingTimeInterval(1))
        events.record(.identity(deviceId: "a", name: "Pixel"), host: "192.168.1.31", at: start.addingTimeInterval(5))
        #expect(events.events.count == 2)
        #expect(events.events.first?.date == start.addingTimeInterval(5))
    }

    @Test func theListKeepsOnlyTheLatest() {
        let events = DiscoveryEvents()
        for index in 0..<(DiscoveryEvents.limit + 10) {
            events.record(.bonjour(deviceId: "d\(index)"), host: "192.168.1.\(index % 250)")
        }
        #expect(events.events.count == DiscoveryEvents.limit)
    }

    /// The real readers, on this Mac: they must not crash and must find
    /// at least the loopback address and this test's own UDP socket.
    @Test func theLiveReadersSeeThisMacAndThisProcess() throws {
        #expect(DiagnosticsReader.interfaceAddresses().contains { $0.address == "127.0.0.1" })

        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(bound == 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(fd, $0, &length) }
        }
        let port = UInt16(bigEndian: address.sin_port)
        #expect(DiagnosticsReader.ownSockets().contains(OwnSocket(isTCP: false, localPort: port, isListening: false)))
    }

    @Test func theReportLeavesOutDeviceNames() {
        let snapshot = DiagnosticsSnapshot(
            addresses: [InterfaceAddress(interface: "en0", address: "192.168.1.20")],
            listeners: ListenerState(tcpPort: 1716, udpBound: true), localNetworkOff: false,
            heard: [HeardDevice(id: UUID(), source: .announcement, name: "Alice's Pixel", host: "192.168.1.31", date: .now)],
            connectedHosts: [], tailscaleIP: nil)
        let report = DiagnosticsReport.text(for: snapshot)
        #expect(report.contains("192.168.1.31"))
        #expect(report.contains("listening on 1716"))
        #expect(!report.contains("Alice"))
    }
}
