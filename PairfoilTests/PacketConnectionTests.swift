//
//  PacketConnectionTests.swift
//  PairfoilTests
//
//  Two DeviceConnections talking to each other over loopback, through the
//  plaintext identity line and the inverted TLS handshake, so the TLS read and
//  write callbacks every packet goes through are exercised end to end, and
//  the connection must settle on TLS 1.2 (SecureTransport goes no higher).
//  Also what an unpaired peer is no longer allowed to do: dawdle over its
//  identity, send too much, or change who it says it is.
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
    private var packetTypes: [String] = []

    func deviceConnectionDidConnect(_ connection: DeviceConnection) { lock.withLock { connected = true } }
    func deviceConnectionDidDisconnect(_ connection: DeviceConnection) { lock.withLock { disconnected = true } }
    func deviceConnection(_ connection: DeviceConnection, didReceivePacket packet: NetworkPacket) {
        lock.withLock { packetTypes.append(packet.type) }
    }
    func deviceConnection(_ connection: DeviceConnection, didUpdatePairState state: PairState) {
        lock.withLock { states.append(state) }
    }

    var isConnected: Bool { lock.withLock { connected } }
    var isDisconnected: Bool { lock.withLock { disconnected } }
    func saw(_ state: PairState) -> Bool { lock.withLock { states.contains(state) } }
    func received(_ type: String) -> Bool { lock.withLock { packetTypes.contains(type) } }
}

/// A trust store of its own, so pairing in a test doesn't touch the app's.
private final class ScratchTrust: @unchecked Sendable {
    let suite = "PacketConnectionTests.\(UUID().uuidString)"
    let store: TrustStore

    init() {
        store = TrustStore(defaults: UserDefaults(suiteName: suite)!)
    }

    func cleanUp() { UserDefaults.standard.removePersistentDomain(forName: suite) }
}

/// A connected pair of local sockets that never raise SIGPIPE.
private func socketPair() throws -> (Int32, Int32) {
    var fds: [Int32] = [-1, -1]
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
    for fd in fds { SocketAddress.set(fd, SOL_SOCKET, SO_NOSIGPIPE, 1) }
    return (fds[0], fds[1])
}

private func write(_ fd: Int32, _ text: String) {
    let data = Data(text.utf8)
    _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, data.count) }
}

/// Our own identity line, as the dialling side sends it before TLS.
private func identityLine(targetDeviceId: String = DeviceIdentity.shared.deviceId) throws -> String {
    let packet = DeviceIdentity.shared.toDeviceInfo()
        .toConnectionPacket(targetDeviceId: targetDeviceId, targetProtocolVersion: NetworkPacket.protocolVersion)
    return try #require(String(data: try packet.serialize(), encoding: .utf8))
}

/// Passes bytes between two sockets, first letting `rewrite` change the
/// plaintext identity line going from `client` to `server`. Stands in for
/// someone on the network between the two devices.
private final class Relay: @unchecked Sendable {
    private let lock = NSLock()
    private var open = 2
    private let client: Int32
    private let server: Int32

    init(client: Int32, server: Int32, rewrite: @escaping @Sendable ([String: Any]) -> [String: Any]) {
        self.client = client
        self.server = server
        Thread.detachNewThread { [self] in
            var line = Data()
            var byte: UInt8 = 0
            while Darwin.read(client, &byte, 1) == 1, byte != UInt8(ascii: "\n") { line.append(byte) }
            if var object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
               let body = object["body"] as? [String: Any] {
                object["body"] = rewrite(body)
                line = (try? JSONSerialization.data(withJSONObject: object)) ?? line
            }
            line.append(UInt8(ascii: "\n"))
            _ = line.withUnsafeBytes { Darwin.write(server, $0.baseAddress, line.count) }
            self.pump(from: client, to: server)
        }
        Thread.detachNewThread { [self] in self.pump(from: server, to: client) }
    }

    private func pump(from source: Int32, to destination: Int32) {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = Darwin.read(source, &buffer, buffer.count)
            if n <= 0 || Darwin.write(destination, buffer, n) != n { break }
        }
        shutdown(client, SHUT_RDWR)
        shutdown(server, SHUT_RDWR)
        // The last pump out closes both.
        if lock.withLock({ open -= 1; return open == 0 }) {
            close(client)
            close(server)
        }
    }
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

    /// A loopback listener on a free port.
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

    /// An incoming connection reading from one end of a socket pair; the
    /// test plays the peer on the other end.
    private func incomingFromTest() throws -> (connection: DeviceConnection, recorder: Recorder, peer: Int32) {
        let (ours, peer) = try socketPair()
        let recorder = Recorder()
        let connection = DeviceConnection(socketFD: ours, host: "127.0.0.1", port: 1)
        connection.delegate = recorder
        connection.connect()
        return (connection, recorder, peer)
    }

    /// Connects an outgoing connection to an incoming one on loopback.
    /// `incomingTrust` is who the incoming side counts as paired.
    private func connectedPair(unpairedPacketLimit: Int? = nil,
                               outgoingTrust: TrustStore? = nil, incomingTrust: TrustStore? = nil) async throws
        -> (outgoing: DeviceConnection, incoming: DeviceConnection, outRecorder: Recorder, inRecorder: Recorder) {
        let server = try listener()
        defer { close(server.fd) }

        let outRecorder = Recorder()
        let outgoing = DeviceConnection(host: "127.0.0.1", port: server.port,
                                        targetDeviceId: DeviceIdentity.shared.deviceId, isOutgoing: true)
        outgoing.delegate = outRecorder
        if let unpairedPacketLimit { outgoing.unpairedPacketLimit = unpairedPacketLimit }
        if let outgoingTrust { outgoing.trustStore = outgoingTrust }
        outgoing.connect()

        let accepted = try #require(await Task.detached { SocketAddress.accept(server.fd) }.value)
        let inRecorder = Recorder()
        let incoming = DeviceConnection(socketFD: accepted.fd, host: accepted.host, port: accepted.port)
        incoming.delegate = inRecorder
        if let unpairedPacketLimit { incoming.unpairedPacketLimit = unpairedPacketLimit }
        if let incomingTrust { incoming.trustStore = incomingTrust }
        incoming.connect()

        #expect(try await waitUntil { outRecorder.isConnected && inRecorder.isConnected })
        return (outgoing, incoming, outRecorder, inRecorder)
    }

    /// An outgoing connection dialling `targetDeviceId` and an incoming one,
    /// with a relay between them that rewrites the plaintext identity.
    private func relayedPair(targetDeviceId: String,
                             rewrite: @escaping @Sendable ([String: Any]) -> [String: Any]) async throws
        -> (outgoing: DeviceConnection, incoming: DeviceConnection, outRecorder: Recorder, inRecorder: Recorder) {
        let server = try listener()
        defer { close(server.fd) }

        let outRecorder = Recorder()
        let outgoing = DeviceConnection(host: "127.0.0.1", port: server.port, targetDeviceId: targetDeviceId, isOutgoing: true)
        outgoing.delegate = outRecorder
        outgoing.connect()
        let accepted = try #require(await Task.detached { SocketAddress.accept(server.fd) }.value)

        let (ours, relayEnd) = try socketPair()
        _ = Relay(client: accepted.fd, server: relayEnd, rewrite: rewrite)
        let inRecorder = Recorder()
        let incoming = DeviceConnection(socketFD: ours, host: "127.0.0.1", port: 2)
        incoming.delegate = inRecorder
        incoming.connect()
        return (outgoing, incoming, outRecorder, inRecorder)
    }

    @Test func exchangesIdentitiesOverTLS() async throws {
        let pair = try await connectedPair()
        defer { pair.outgoing.disconnect(); pair.incoming.disconnect() }
        #expect(pair.outgoing.peerDeviceInfo?.deviceId == DeviceIdentity.shared.deviceId)
        #expect(pair.incoming.peerDeviceInfo?.deviceId == DeviceIdentity.shared.deviceId)
        #expect(SocketTLS.fingerprintsMatch(pair.outgoing.peerCertificateFingerprint, DeviceIdentity.shared.certificateFingerprint))
        #expect(SocketTLS.fingerprintsMatch(pair.incoming.peerCertificateFingerprint, DeviceIdentity.shared.certificateFingerprint))
        #expect(pair.outgoing.tlsVersion == "TLS 1.2")
        #expect(pair.incoming.tlsVersion == "TLS 1.2")
    }

    /// A packet of a few MB spans many TLS records and socket buffers, so the
    /// read and write callbacks run out of room and resume partway through a
    /// record. Only a
    /// paired device may send that much, so the limit is raised here rather
    /// than pairing for real.
    @Test func carriesALargePacketBothWays() async throws {
        let pair = try await connectedPair(unpairedPacketLimit: DeviceConnection.maxPacketBytes)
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
        #expect(!pair.outRecorder.isDisconnected && !pair.inRecorder.isDisconnected)
    }

    /// Two devices that have never met pair: the request, the accept, and
    /// each pinning the certificate the other presented. Then plugin
    /// traffic flows, which it doesn't before.
    @Test func pairsTwoUnpairedDevices() async throws {
        let outTrust = ScratchTrust(), inTrust = ScratchTrust()
        defer { outTrust.cleanUp(); inTrust.cleanUp() }
        let pair = try await connectedPair(outgoingTrust: outTrust.store, incomingTrust: inTrust.store)
        defer { pair.outgoing.disconnect(); pair.incoming.disconnect() }
        #expect(pair.outgoing.pairState == .notPaired && pair.incoming.pairState == .notPaired)

        pair.outgoing.send(packet: NetworkPacket(type: PacketType.ping, body: [:]))
        pair.outgoing.requestPairing()
        #expect(try await waitUntil { pair.inRecorder.saw(.requestedByPeer) })
        pair.incoming.acceptPairing()
        #expect(try await waitUntil { pair.outRecorder.saw(.paired) && pair.inRecorder.saw(.paired) })

        let pinned = DeviceIdentity.shared.certificateFingerprint
        let id = DeviceIdentity.shared.deviceId
        #expect(SocketTLS.fingerprintsMatch(outTrust.store.pairedDevice(for: id)?.certificateFingerprint, pinned))
        #expect(SocketTLS.fingerprintsMatch(inTrust.store.pairedDevice(for: id)?.certificateFingerprint, pinned))

        pair.outgoing.send(packet: NetworkPacket(type: PacketType.ping, body: [:]))
        #expect(try await waitUntil { pair.inRecorder.received(PacketType.ping) })
    }

    /// A device whose ID is paired but whose certificate isn't the pinned
    /// one (someone else claiming to be the phone) isn't treated as paired,
    /// and its plugin packets go nowhere.
    @Test func refusesAPairedIdWithAnotherCertificate() async throws {
        let inTrust = ScratchTrust()
        defer { inTrust.cleanUp() }
        inTrust.store.add(device: PairedDevice(deviceId: DeviceIdentity.shared.deviceId, deviceName: "Phone",
                                               deviceType: .phone, certificateFingerprint: String(repeating: "ab:", count: 31) + "ab"))
        let pair = try await connectedPair(incomingTrust: inTrust.store)
        defer { pair.outgoing.disconnect(); pair.incoming.disconnect() }

        #expect(try await waitUntil { pair.incoming.hasCertificateMismatch })
        #expect(pair.incoming.pairState == .notPaired)
        #expect(!pair.inRecorder.saw(.paired))
        pair.outgoing.send(packet: NetworkPacket(type: PacketType.ping, body: [:]))
        try await Task.sleep(for: .milliseconds(300))
        #expect(!pair.inRecorder.received(PacketType.ping))
    }

    /// An unpaired peer sending more than a pairing could need is dropped.
    @Test func dropsAnUnpairedPeerSendingALargePacket() async throws {
        let pair = try await connectedPair()
        defer { pair.outgoing.disconnect(); pair.incoming.disconnect() }
        let padding = String(repeating: "x", count: DeviceConnection.maxUnpairedPacketBytes + 1)
        pair.outgoing.send(packet: NetworkPacket(type: PacketType.pair, body: [
            "pair": true, "timestamp": Int64(Date().timeIntervalSince1970), "padding": padding,
        ]))
        #expect(try await waitUntil { pair.inRecorder.isDisconnected })
        #expect(!pair.inRecorder.saw(.requestedByPeer))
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

    /// The phone unpairing from its side (`pair: false` from a verified
    /// peer) forgets what was stored for it, through the same path as
    /// unpairing on the Mac, and nothing stored for another phone.
    @MainActor
    @Test func aPhoneUnpairingForgetsWhatWasStoredForIt() async throws {
        let phone = DeviceIdentity.shared.deviceId
        let other = "kept_phone_000000000000000000002"
        let fixture = try ForgettingFixture { ForgettingFixture.storeSharedValues(for: [phone, other], in: $0) }
        defer { fixture.cleanUp() }
        // Both ends are this Mac's identity, so it is the "phone" here.
        fixture.pair(phone, fingerprint: DeviceIdentity.shared.certificateFingerprint)
        fixture.pair(other)
        let phoneFiles = try fixture.storeData(for: phone)
        let otherFiles = try fixture.storeData(for: other)
        fixture.receiveTexts(from: phone)
        fixture.receiveTexts(from: other)
        #expect(try await eventually { fixture.hasAllData(for: phone, files: phoneFiles) })

        let pair = try await connectedPair(incomingTrust: fixture.trustStore)
        defer { pair.outgoing.disconnect(); pair.incoming.disconnect() }
        #expect(try await eventually { pair.inRecorder.saw(.paired) })

        pair.outgoing.send(packet: NetworkPacket(type: PacketType.pair, body: ["pair": false]))

        #expect(try await eventually { fixture.hasNoData(for: phone, files: phoneFiles) })
        #expect(!fixture.trustStore.isTrusted(deviceId: phone))
        #expect(fixture.hasAllData(for: other, files: otherFiles))
    }

    /// The far end closing is seen as the connection ending, whichever end
    /// it is.
    @Test func noticesThePeerClosing() async throws {
        let pair = try await connectedPair()
        pair.outgoing.disconnect()
        #expect(try await waitUntil { pair.inRecorder.isDisconnected })
        #expect(pair.incoming.isDisconnected)

        let second = try await connectedPair()
        second.incoming.disconnect()
        #expect(try await waitUntil { second.outRecorder.isDisconnected })
        #expect(second.outgoing.isDisconnected)
    }

    // MARK: - Before TLS

    /// A peer that sends its identity a byte at a time, each just inside the
    /// old per-read timeout, is dropped once the one overall deadline passes.
    @Test func dropsASlowIdentityLine() async throws {
        let (connection, recorder, peer) = try incomingFromTest()
        defer { connection.disconnect(); close(peer) }
        let line = try identityLine()
        let started = Date()
        let dribble = Task.detached {
            for character in line.prefix(20) {
                write(peer, String(character))
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        defer { dribble.cancel() }
        #expect(try await waitUntil { recorder.isDisconnected })
        let elapsed = Date().timeIntervalSince(started)
        #expect(elapsed >= DeviceConnection.identityTimeout - 0.2)
        #expect(elapsed < DeviceConnection.identityTimeout + 1.5)
        #expect(!recorder.isConnected)
    }

    /// Silence counts too.
    @Test func dropsAPeerThatSaysNothing() async throws {
        let (connection, recorder, peer) = try incomingFromTest()
        defer { connection.disconnect(); close(peer) }
        #expect(try await waitUntil { recorder.isDisconnected })
    }

    /// More than KDE Connect's 8 KB without a newline is not an identity,
    /// and is refused without waiting for the deadline.
    @Test func dropsAnOversizeIdentityLine() async throws {
        let (connection, recorder, peer) = try incomingFromTest()
        defer { connection.disconnect(); close(peer) }
        let started = Date()
        write(peer, String(repeating: "a", count: DeviceConnection.maxIdentityLineBytes + 100))
        #expect(try await waitUntil { recorder.isDisconnected })
        #expect(Date().timeIntervalSince(started) < DeviceConnection.identityTimeout)
    }

    /// A connection meant for another device isn't answered.
    @Test func dropsAnIdentityAddressedToSomeoneElse() async throws {
        let (connection, recorder, peer) = try incomingFromTest()
        defer { connection.disconnect(); close(peer) }
        write(peer, try identityLine(targetDeviceId: "someone_else_00000000000000000000") + "\n")
        #expect(try await waitUntil { recorder.isDisconnected })
        #expect(!recorder.isConnected)
    }

    /// The line is read up to its newline and not a byte further: what
    /// follows belongs to TLS.
    @Test func readsTheIdentityLineAndNothingAfterIt() throws {
        let (ours, peer) = try socketPair()
        defer { close(ours); close(peer) }
        SocketAddress.setNonBlocking(ours)
        write(peer, "{\"hello\":1}\nTLS")
        let line = SocketTLS.readLine(fd: ours, maxBytes: 100, deadline: Date().addingTimeInterval(1))
        #expect(line == .success(Data("{\"hello\":1}".utf8)))
        var rest = [UInt8](repeating: 0, count: 16)
        #expect(Darwin.read(ours, &rest, rest.count) == 3)
        #expect(Array(rest.prefix(3)) == Array("TLS".utf8))
    }

    @Test func readsALineThatArrivesInPieces() async throws {
        let (ours, peer) = try socketPair()
        defer { close(ours); close(peer) }
        SocketAddress.setNonBlocking(ours)
        let writer = Task.detached {
            for piece in ["{\"a\":", "2", "}\n"] {
                write(peer, piece)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let line = SocketTLS.readLine(fd: ours, maxBytes: 100, deadline: Date().addingTimeInterval(2))
        await writer.value
        #expect(line == .success(Data("{\"a\":2}".utf8)))
    }

    // MARK: - After TLS

    /// The identity after TLS names a different device than the plaintext
    /// one: the incoming side drops it.
    @Test func dropsAPeerWhoseIdentityChangesAfterTLS() async throws {
        let pair = try await relayedPair(targetDeviceId: DeviceIdentity.shared.deviceId) { body in
            var body = body
            body["deviceId"] = "impostor_000000000000000000000000"
            return body
        }
        defer { pair.outgoing.disconnect(); pair.incoming.disconnect() }
        #expect(try await waitUntil { pair.inRecorder.isDisconnected })
        #expect(!pair.inRecorder.isConnected)
        #expect(pair.incoming.peerDeviceInfo == nil)
    }

    /// The device that answers is not the one we dialled (an address that
    /// now belongs to another phone): the outgoing side drops it.
    @Test func dropsADialledPeerThatIsSomeoneElse() async throws {
        let dialled = "dialled_000000000000000000000000"
        let pair = try await relayedPair(targetDeviceId: dialled) { body in
            // Let the incoming side accept it, so the check that fires is
            // the outgoing side's.
            var body = body
            body["targetDeviceId"] = DeviceIdentity.shared.deviceId
            return body
        }
        defer { pair.outgoing.disconnect(); pair.incoming.disconnect() }
        #expect(try await waitUntil { pair.outRecorder.isDisconnected })
        #expect(!pair.outRecorder.isConnected)
        #expect(pair.outgoing.peerDeviceInfo == nil)
        #expect(pair.outgoing.targetDeviceId == dialled)
    }

    // MARK: - Dialling

    /// An address nobody answers fails within the connect timeout, not the
    /// kernel's 75 s.
    @Test func givesUpOnAnUnreachableAddress() async throws {
        let recorder = Recorder()
        let connection = DeviceConnection(host: "10.255.255.1", port: 1716,
                                          targetDeviceId: DeviceIdentity.shared.deviceId, isOutgoing: true)
        connection.delegate = recorder
        let started = Date()
        connection.connect()
        #expect(try await waitUntil { recorder.isDisconnected })
        #expect(Date().timeIntervalSince(started) < DeviceConnection.connectTimeout + 1)
    }

    // MARK: - Accepting

    @Test func rateLimitsNewConnectionsPerAddress() {
        var limiter = ConnectionRateLimiter()
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let first = limiter.allow("192.168.1.5", now: start)
        let tooSoon = limiter.allow("192.168.1.5", now: start.addingTimeInterval(0.2))
        let otherHost = limiter.allow("192.168.1.6", now: start.addingTimeInterval(0.2))
        let later = limiter.allow("192.168.1.5", now: start.addingTimeInterval(0.6))
        #expect(first && !tooSoon && otherHost && later)
    }

    @Test func boundsHowManyAddressesItRemembers() {
        var limiter = ConnectionRateLimiter()
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let allowed = (0..<ConnectionRateLimiter.maxTracked).filter {
            limiter.allow("10.0.\($0 / 256).\($0 % 256)", now: start)
        }
        #expect(allowed.count == ConnectionRateLimiter.maxTracked)
        let overflow = limiter.allow("10.9.9.9", now: start)
        // Once the old entries expire there is room again.
        let afterExpiry = limiter.allow("10.9.9.9", now: start.addingTimeInterval(1))
        #expect(!overflow && afterExpiry)
    }
}
