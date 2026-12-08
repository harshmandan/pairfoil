//
//  PacketConnectionTests.swift
//  PairfoilTests
//
//  Two DeviceConnections talking to each other over loopback, through the
//  plaintext identity line and the inverted TLS handshake, so the TLS read and
//  write callbacks every packet goes through are exercised end to end.
//

import Foundation
import Darwin
import Testing
@testable import Pairfoil

/// Records what a connection reports, from its queue.
private final class Recorder: DeviceConnectionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var connected = false
    private var disconnected = false
    private var states: [PairState] = []

    func deviceConnectionDidConnect(_ connection: DeviceConnection) { lock.withLock { connected = true } }
    func deviceConnectionDidDisconnect(_ connection: DeviceConnection) { lock.withLock { disconnected = true } }
    func deviceConnection(_ connection: DeviceConnection, didReceivePacket packet: NetworkPacket) {}
    func deviceConnection(_ connection: DeviceConnection, didUpdatePairState state: PairState) {
        lock.withLock { states.append(state) }
    }

    var isConnected: Bool { lock.withLock { connected } }
    var isDisconnected: Bool { lock.withLock { disconnected } }
    func saw(_ state: PairState) -> Bool { lock.withLock { states.contains(state) } }
}

@Suite(.serialized)
struct PacketConnectionTests {
    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    /// Connects an outgoing connection to an incoming one on loopback.
    private func connectedPair() async throws -> (outgoing: DeviceConnection, incoming: DeviceConnection,
                                                   outRecorder: Recorder, inRecorder: Recorder) {
        let server = SocketAddress.listener(port: 0)
        try #require(server >= 0)
        defer { close(server) }
        try #require(listen(server, 1) == 0)
        var address = sockaddr_in6()
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(server, $0, &length) }
        }
        let port = Int(UInt16(bigEndian: address.sin6_port))

        let outRecorder = Recorder()
        let outgoing = DeviceConnection(host: "127.0.0.1", port: port,
                                        targetDeviceId: DeviceIdentity.shared.deviceId, isOutgoing: true)
        outgoing.delegate = outRecorder
        outgoing.connect()

        let accepted = try #require(await Task.detached { SocketAddress.accept(server) }.value)
        let inRecorder = Recorder()
        let incoming = DeviceConnection(socketFD: accepted.fd, host: accepted.host, port: accepted.port)
        incoming.delegate = inRecorder
        incoming.connect()

        #expect(try await waitUntil { outRecorder.isConnected && inRecorder.isConnected })
        return (outgoing, incoming, outRecorder, inRecorder)
    }

    @Test func exchangesIdentitiesOverTLS() async throws {
        let pair = try await connectedPair()
        defer { pair.outgoing.disconnect(); pair.incoming.disconnect() }
        #expect(pair.outgoing.peerDeviceInfo?.deviceId == DeviceIdentity.shared.deviceId)
        #expect(pair.incoming.peerDeviceInfo?.deviceId == DeviceIdentity.shared.deviceId)
        #expect(SocketTLS.fingerprintsMatch(pair.outgoing.peerCertificateFingerprint, DeviceIdentity.shared.certificateFingerprint))
    }

    /// A packet of a few MB spans many TLS records and socket buffers, so the
    /// callbacks run out of room and resume partway through a record.
    @Test func carriesALargePacketBothWays() async throws {
        let pair = try await connectedPair()
        defer { pair.outgoing.disconnect(); pair.incoming.disconnect() }
        let padding = String(repeating: "0123456789abcdef", count: 200_000)
        func request() -> NetworkPacket {
            NetworkPacket(type: PacketType.pair, body: [
                "pair": true, "timestamp": Int64(Date().timeIntervalSince1970), "padding": padding,
            ])
        }
        pair.outgoing.send(packet: request())
        #expect(try await waitUntil { pair.inRecorder.saw(.requestedByPeer) })
        pair.incoming.send(packet: request())
        #expect(try await waitUntil { pair.outRecorder.saw(.requestedByPeer) })
    }

    /// The side that asks and the side that is asked show the same code,
    /// made from the request's timestamp, and only while the request is open.
    @Test func bothSidesShowTheSameVerificationKey() async throws {
        let pair = try await connectedPair()
        defer { pair.outgoing.disconnect(); pair.incoming.disconnect() }
        #expect(pair.outgoing.verificationKey == nil)
        pair.outgoing.requestPairing()
        #expect(try await waitUntil { pair.inRecorder.saw(.requestedByPeer) })
        let asked = try #require(pair.outgoing.verificationKey)
        #expect(asked.count == 8)
        #expect(asked == asked.uppercased())
        #expect(pair.incoming.verificationKey == asked)
        #expect(pair.incoming.pairingTimestamp == pair.outgoing.pairingTimestamp)
        pair.incoming.rejectPairing()
        #expect(try await waitUntil { pair.incoming.verificationKey == nil })
    }

    /// The far end closing is seen as the connection ending.
    @Test func noticesThePeerClosing() async throws {
        let pair = try await connectedPair()
        pair.outgoing.disconnect()
        #expect(try await waitUntil { pair.inRecorder.isDisconnected })
        #expect(pair.incoming.isDisconnected)
    }
}
