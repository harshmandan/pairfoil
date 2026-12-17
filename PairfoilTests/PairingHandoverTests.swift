//
//  PairingHandoverTests.swift
//  PairfoilTests
//
//  A phone that opens a new connection in the middle of pairing: the request
//  goes on there, with the same key, and only if it's the same phone by its
//  certificate. Someone else using its ID gets nothing. Real connections
//  over loopback, with their own trust stores.
//

import CryptoKit
import Foundation
import Darwin
import Testing
@testable import Pairfoil

private final class Side: DeviceConnectionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var connected = false
    /// What a new connection is told it replaces.
    let previous: DeviceConnection?

    init(previous: DeviceConnection? = nil) { self.previous = previous }

    func deviceConnectionDidConnect(_ connection: DeviceConnection) { lock.withLock { connected = true } }
    func deviceConnectionDidDisconnect(_ connection: DeviceConnection) {}
    func deviceConnection(_ connection: DeviceConnection, didReceivePacket packet: NetworkPacket) {}
    func deviceConnection(_ connection: DeviceConnection, didUpdatePairState state: PairState) {}
    func deviceConnection(_ connection: DeviceConnection, previousConnectionTo deviceId: String) -> DeviceConnection? { previous }
    var isConnected: Bool { lock.withLock { connected } }
}

/// Both ends of one connection. `delegates` keeps them alive: a connection
/// holds its delegate weakly.
private struct Link {
    let mac: DeviceConnection
    let phone: DeviceConnection
    let delegates: [Side]

    func close() { mac.disconnect(); phone.disconnect() }
}

/// A certificate that isn't this Mac's, for someone else claiming an ID.
private func otherIdentity() throws -> SecIdentity {
    let key = P256.Signing.PrivateKey()
    let certificate = try SelfSignedIdentity.makeCertificate(commonName: DeviceIdentity.shared.deviceId, key: key)
    let bundle = try SelfSignedIdentity.makePKCS12(key: key, certificate: certificate, passphrase: "unit test", friendlyName: "test")
    return try #require(DeviceIdentity.importPKCS12(bundle, passphrase: "unit test"))
}

private func listener() throws -> (fd: Int32, port: Int) {
    let server = SocketAddress.listener(port: 0)
    try #require(server >= 0)
    try #require(listen(server, 1) == 0)
    var address = sockaddr_in6()
    var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
    _ = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(server, $0, &length) }
    }
    return (server, Int(UInt16(bigEndian: address.sin6_port)))
}

@MainActor
@Suite(.serialized)
struct PairingHandoverTests {
    private let suites = (mac: "PairingHandover.mac.\(UUID().uuidString)", phone: "PairingHandover.phone.\(UUID().uuidString)")
    private let macTrust: TrustStore
    private let phoneTrust: TrustStore
    /// Both ends are this Mac's identity, so this is the phone's ID too.
    private let id = DeviceIdentity.shared.deviceId

    init() {
        macTrust = TrustStore(defaults: UserDefaults(suiteName: suites.mac)!)
        phoneTrust = TrustStore(defaults: UserDefaults(suiteName: suites.phone)!)
    }

    private func cleanUp() {
        UserDefaults.standard.removePersistentDomain(forName: suites.mac)
        UserDefaults.standard.removePersistentDomain(forName: suites.phone)
    }

    /// The phone dialling a listener; returns what the Mac accepted.
    private func dial(as identity: SecIdentity? = nil, delegate: Side) async throws
        -> (phone: DeviceConnection, accepted: (fd: Int32, host: String, port: Int)) {
        let server = try listener()
        defer { close(server.fd) }
        let phone = DeviceConnection(host: "127.0.0.1", port: server.port, targetDeviceId: id, isOutgoing: true)
        phone.delegate = delegate
        phone.trustStore = phoneTrust
        phone.tlsIdentity = identity
        phone.connect()
        let accepted = try #require(await Task.detached { SocketAddress.accept(server.fd) }.value)
        return (phone, (accepted.fd, accepted.host, accepted.port))
    }

    private func link(as identity: SecIdentity? = nil, macReplaces: DeviceConnection? = nil,
                      phoneReplaces: DeviceConnection? = nil) async throws -> Link {
        let phoneSide = Side(previous: phoneReplaces), macSide = Side(previous: macReplaces)
        let (phone, accepted) = try await dial(as: identity, delegate: phoneSide)
        let mac = DeviceConnection(socketFD: accepted.fd, host: accepted.host, port: accepted.port)
        mac.delegate = macSide
        mac.trustStore = macTrust
        mac.connect()
        #expect(try await eventually { phoneSide.isConnected && macSide.isConnected })
        return Link(mac: mac, phone: phone, delegates: [phoneSide, macSide])
    }

    @Test func theRequestGoesOnWithTheSameKey() async throws {
        defer { cleanUp() }
        let first = try await link()
        defer { first.close() }
        first.mac.requestPairing()
        #expect(try await eventually { first.phone.pairState == .requestedByPeer })
        let key = try #require(first.mac.verificationKey)
        let deadline = try #require(first.mac.pairingDeadline)

        let second = try await link(macReplaces: first.mac, phoneReplaces: first.phone)
        defer { second.close() }
        #expect(second.mac.pairState == .requested)
        #expect(second.phone.pairState == .requestedByPeer)
        #expect(second.mac.verificationKey == key)
        #expect(second.phone.verificationKey == key)
        // Not a fresh 30 s each time the phone reconnects.
        #expect(second.mac.pairingDeadline == deadline)
        #expect(first.mac.pairState == .notPaired && first.mac.verificationKey == nil)

        second.phone.acceptPairing()
        #expect(try await eventually { second.mac.pairState == .paired && second.phone.pairState == .paired })
        #expect(macTrust.isTrusted(deviceId: id))
    }

    /// Accepted on the phone just before it noticed the new connection, and
    /// on the Mac by a window still holding the old one.
    @Test func anAnswerOnTheOldConnectionCounts() async throws {
        defer { cleanUp() }
        let first = try await link()
        defer { first.close() }
        first.mac.requestPairing()
        #expect(try await eventually { first.phone.pairState == .requestedByPeer })
        let second = try await link(macReplaces: first.mac)
        defer { second.close() }
        #expect(second.mac.pairState == .requested)
        first.phone.acceptPairing()
        #expect(try await eventually { second.mac.pairState == .paired })
        #expect(first.mac.pairState == .notPaired)

        macTrust.remove(deviceId: id, reason: "unit test")
        phoneTrust.remove(deviceId: id, reason: "unit test")
        let third = try await link()
        defer { third.close() }
        third.phone.requestPairing()
        #expect(try await eventually { third.mac.pairState == .requestedByPeer })
        let fourth = try await link(macReplaces: third.mac, phoneReplaces: third.phone)
        defer { fourth.close() }
        third.mac.acceptPairing()
        #expect(try await eventually { fourth.mac.pairState == .paired && fourth.phone.pairState == .paired })
    }

    @Test func someoneElseUsingTheIdInheritsNothing() async throws {
        defer { cleanUp() }
        let first = try await link()
        defer { first.close() }
        first.mac.requestPairing()
        #expect(try await eventually { first.phone.pairState == .requestedByPeer })
        let key = try #require(first.mac.verificationKey)

        let impostor = try await link(as: otherIdentity(), macReplaces: first.mac)
        defer { impostor.close() }
        #expect(impostor.mac.pairState == .notPaired)
        #expect(impostor.mac.verificationKey == nil)
        // "Accepting" a request it was never sent does nothing either.
        impostor.phone.send(packet: NetworkPacket(type: PacketType.pair, body: ["pair": true]))
        try await Task.sleep(for: .milliseconds(300))
        #expect(impostor.mac.pairState == .notPaired)
        #expect(!macTrust.isTrusted(deviceId: id))

        // The real one carries on.
        #expect(first.mac.verificationKey == key)
        first.phone.acceptPairing()
        #expect(try await eventually { first.mac.pairState == .paired })
        #expect(SocketTLS.fingerprintsMatch(macTrust.pairedDevice(for: id)?.certificateFingerprint,
                                            DeviceIdentity.shared.certificateFingerprint))
    }

    @Test func aClosedConnectionCantBeAcceptedOn() async throws {
        defer { cleanUp() }
        let first = try await link()
        first.phone.requestPairing()
        #expect(try await eventually { first.mac.pairState == .requestedByPeer })
        first.close()
        #expect(try await eventually { first.mac.isDisconnected })
        first.mac.acceptPairing()
        try await Task.sleep(for: .milliseconds(200))
        #expect(!macTrust.isTrusted(deviceId: id))
        first.mac.abandonPairing()
        #expect(try await eventually { first.mac.pairState == .notPaired })
    }

    @Test func aRenamedPhoneIsKnownByItsNewName() async throws {
        defer { cleanUp() }
        macTrust.add(device: PairedDevice(deviceId: id, deviceName: "Old Name", deviceType: .phone,
                                          certificateFingerprint: DeviceIdentity.shared.certificateFingerprint))
        let first = try await link()
        defer { first.close() }
        #expect(macTrust.pairedDevice(for: id)?.deviceName == first.mac.peerDeviceInfo?.deviceName)
        #expect(macTrust.pairedDevice(for: id)?.deviceName != "Old Name")

        // Not on the word of someone else.
        macTrust.update(deviceId: id) { $0.deviceName = "Old Name" }
        let impostor = try await link(as: otherIdentity())
        defer { impostor.close() }
        #expect(macTrust.pairedDevice(for: id)?.deviceName == "Old Name")
    }

    // MARK: - The service

    /// A phone connecting to a service of its own storage.
    private func connect(to service: PairfoilService, as identity: SecIdentity? = nil) async throws -> (DeviceConnection, Side) {
        let side = Side()
        let (phone, accepted) = try await dial(as: identity, delegate: side)
        service.didAcceptConnection(socketFD: accepted.fd, clientIP: accepted.host, clientPort: accepted.port)
        #expect(try await eventually { side.isConnected })
        return (phone, side)
    }

    @Test func theServiceShowsTheSameKeyAcrossConnections() async throws {
        defer { cleanUp() }
        let fixture = try ForgettingFixture()
        defer { fixture.cleanUp() }
        let service = fixture.service
        let first = try await connect(to: service)
        defer { first.0.disconnect() }
        #expect(try await eventually { service.connectedDevices[id] != nil })
        #expect(!service.isPairingUnderWay)
        service.requestPair(with: DeviceIdentity.shared.toDeviceInfo())
        #expect(try await eventually { service.outgoingPairingKeys[id] != nil })
        let key = service.outgoingPairingKeys[id]
        let original = service.connectedDevices[id]
        // No announcements meanwhile: each would bring another connection.
        #expect(service.isPairingUnderWay)

        // Someone else with its ID doesn't get in the way.
        let impostor = try await connect(to: service, as: otherIdentity())
        #expect(try await eventually { impostor.0.isDisconnected })
        #expect(service.connectedDevices[id] === original)
        #expect(service.outgoingPairingKeys[id] == key)

        // A new connection while the old one is up.
        let second = try await connect(to: service)
        defer { second.0.disconnect() }
        #expect(try await eventually { service.connectedDevices[id] !== original })
        #expect(service.connectedDevices[id]?.pairState == .requested)
        #expect(service.outgoingPairingKeys[id] == key)

        // And one that comes just after the old one closed.
        second.0.disconnect()
        #expect(try await eventually { service.connectedDevices[id] == nil })
        #expect(service.outgoingPairingKeys[id] == key)
        #expect(service.isPairingUnderWay)
        let third = try await connect(to: service)
        #expect(try await eventually { service.connectedDevices[id]?.pairState == .requested })
        #expect(service.outgoingPairingKeys[id] == key)
        #expect(service.heldPairings.isEmpty)

        // Declined there: over, everywhere.
        third.0.send(packet: NetworkPacket(type: PacketType.pair, body: ["pair": false]))
        #expect(try await eventually { service.outgoingPairingKeys[id] == nil })
        #expect(try await eventually { !service.isPairingUnderWay })
    }

    /// A connection that only claims a paired phone's ID doesn't stop the
    /// search for the real one; a phone not paired yet just counts.
    @Test func onlyAVerifiedConnectionCountsForAPairedPhone() throws {
        defer { cleanUp() }
        let fixture = try ForgettingFixture()
        defer { fixture.cleanUp() }
        let service = fixture.service
        let claimed = DeviceConnection(host: "10.0.0.66", port: 1716, targetDeviceId: id, isOutgoing: true)
        service.connectionLock.withLock { service.activeConnections[id] = claimed }
        #expect(service.isDeviceConnected(deviceId: id))
        #expect(service.connectedHosts() == ["10.0.0.66"])
        fixture.pair(id)
        #expect(!service.isDeviceConnected(deviceId: id))
        #expect(service.connectedHosts().isEmpty)
    }

    @Test func actionsSayWhyNothingWasSent() throws {
        defer { cleanUp() }
        let fixture = try ForgettingFixture()
        defer { fixture.cleanUp() }
        let service = fixture.service
        #expect(service.ringPhone(id) == .noDevice)
        fixture.pair(id)
        let name = try #require(fixture.trustStore.pairedDevice(for: id)?.deviceName)
        #expect(service.ringPhone(id) == .disconnected(name: name))
        #expect(service.share(text: "https://kde.org", to: id) == .disconnected(name: name))
        #expect(service.sendFiles([], to: id) == .disconnected(name: name))
        #expect(service.sendText("", to: id) == .noText)
        #expect(service.sendSMS("", to: ["1"], threadId: nil, subId: nil, attachments: [], from: id) == .noText)
        // Connected, as far as anyone can tell, but not verified.
        service.connectedDevices[id] = DeviceConnection(host: "10.0.0.66", port: 1716, targetDeviceId: id, isOutgoing: true)
        #expect(service.sendText("hi", to: id) == .disconnected(name: name))
    }
}
