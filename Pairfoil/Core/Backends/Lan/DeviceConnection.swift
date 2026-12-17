//
//  DeviceConnection.swift
//  Pairfoil
//

import Foundation
import Darwin

/// Called on the connection's own queue, never the main actor.
nonisolated protocol DeviceConnectionDelegate: AnyObject, Sendable {
    func deviceConnectionDidConnect(_ connection: DeviceConnection)
    func deviceConnectionDidDisconnect(_ connection: DeviceConnection)
    func deviceConnection(_ connection: DeviceConnection, didReceivePacket packet: NetworkPacket)
    func deviceConnection(_ connection: DeviceConnection, didUpdatePairState state: PairState)
    /// Whether a packet may go to this peer. The daemon answers from the
    /// device's plugin switches, so one gate covers every send path.
    func deviceConnection(_ connection: DeviceConnection, shouldSend packet: NetworkPacket) -> Bool
}

nonisolated extension DeviceConnectionDelegate {
    func deviceConnection(_ connection: DeviceConnection, shouldSend packet: NetworkPacket) -> Bool { true }
}

/// Does its socket and TLS work on its own serial queue, so it isn't tied to
/// the main actor; what the main thread reads goes through `stateLock`.
nonisolated final class DeviceConnection: @unchecked Sendable {
    /// Upper bound for the plaintext identity line read before TLS starts.
    /// KDE Connect's limit: an identity with every capability is about 2 KB.
    static let maxIdentityLineBytes = 8 * 1024
    /// Upper bound for one JSON packet from a paired device. Large SMS syncs
    /// reach a few MB; anything beyond this is a broken or hostile peer, and
    /// the stream cannot be resynced.
    static let maxPacketBytes = 32 * 1024 * 1024
    /// Before pairing a peer may only send its identity and pair packets, a
    /// few KB at most, so anyone on the network can't make us buffer 32 MB.
    static let maxUnpairedPacketBytes = 64 * 1024
    /// How long a peer has to send its identity, before TLS and again after.
    /// KDE Connect allows 1 s; a phone that just woke its Wi-Fi can be slower.
    static let identityTimeout: TimeInterval = 2
    /// How long an outgoing connection may take to be accepted, instead of
    /// the kernel's 75 s, so a phone that left doesn't stall the redials.
    static let connectTimeout: TimeInterval = 5
    private static let handshakeTimeout: TimeInterval = 10
    private static let writeTimeout: TimeInterval = 15
    /// All a peer gets before it is verified as paired.
    private static let preTrustPacketTypes: Set<String> = [PacketType.identity, PacketType.pair]

    let host: String
    let port: Int
    let isOutgoing: Bool
    /// Outgoing: the device we dialled. Incoming: the device the plaintext
    /// identity named. The identity sent after TLS must name the same one.
    var targetDeviceId: String?
    /// The key PairfoilService filed this connection under while it was
    /// pending ("out_<id>" or "in_<host>:<port>"). Kept here so it is removed
    /// by that key even if the peer turns out to be another device.
    var pendingKey: String?
    /// The largest packet an unpaired peer may send. Set before `connect()`;
    /// tests raise it to move large packets without pairing.
    var unpairedPacketLimit = DeviceConnection.maxUnpairedPacketBytes
    /// The protocol version the plaintext identity gave, which the one after
    /// TLS must repeat. Only touched on the connection's queue.
    private var plaintextProtocolVersion: Int?

    // State the connection's queue changes and the main thread reads, so
    // every access goes through stateLock.
    private let stateLock = NSLock()
    private var _peerDeviceInfo: DeviceInfo?
    private var _pairState: PairState = .notPaired
    private var _hasCertificateMismatch = false
    private var _isClosed = false
    private var _pendingPairingRequest = false

    private(set) var peerDeviceInfo: DeviceInfo? {
        get { stateLock.withLock { _peerDeviceInfo } }
        set { stateLock.withLock { _peerDeviceInfo = newValue } }
    }
    private var _peerCertificateFingerprint: String?
    private(set) var peerCertificateFingerprint: String? {
        get { stateLock.withLock { _peerCertificateFingerprint } }
        set { stateLock.withLock { _peerCertificateFingerprint = newValue } }
    }
    /// The peer's certificate in DER, for the pairing verification key.
    private var _peerCertificateData: Data?
    private(set) var peerCertificateData: Data? {
        get { stateLock.withLock { _peerCertificateData } }
        set { stateLock.withLock { _peerCertificateData = newValue } }
    }
    /// The timestamp of the pairing request in progress: ours when we asked,
    /// the peer's when it did. Both devices hash the same one into the
    /// verification key, as KDE Connect does.
    private var _pairingTimestamp: Int64?
    private(set) var pairingTimestamp: Int64? {
        get { stateLock.withLock { _pairingTimestamp } }
        set { stateLock.withLock { _pairingTimestamp = newValue } }
    }
    private(set) var pairState: PairState {
        get { stateLock.withLock { _pairState } }
        set { stateLock.withLock { _pairState = newValue } }
    }
    /// Set when the peer claims a paired device ID but presents a different
    /// certificate than the one pinned at pairing time.
    private(set) var hasCertificateMismatch: Bool {
        get { stateLock.withLock { _hasCertificateMismatch } }
        set { stateLock.withLock { _hasCertificateMismatch = newValue } }
    }

    /// The code KDE Connect shows on the phone while pairing, or nil when no
    /// pairing is in progress (as KDE: the key only means something for the
    /// request it was made from).
    var verificationKey: String? {
        guard pairState == .requested || pairState == .requestedByPeer,
              let timestamp = pairingTimestamp, let peer = peerCertificateData else { return nil }
        return VerificationKey.make(certificate: DeviceIdentity.shared.certificateData,
                                    peerCertificate: peer, timestamp: timestamp)
    }

    weak var delegate: DeviceConnectionDelegate?
    /// Who is paired. Tests set their own before `connect()`; the app uses
    /// the shared one.
    var trustStore = TrustStore.shared
    var pendingPairingRequest: Bool {
        get { stateLock.withLock { _pendingPairingRequest } }
        set { stateLock.withLock { _pendingPairingRequest = newValue } }
    }

    /// How the log names the peer: by address only once it's a paired device,
    /// so where other people's phones are isn't written down.
    private var logName: String {
        guard let id = targetDeviceId else { return "an unknown device" }
        return trustStore.isTrusted(deviceId: id) ? "\(host):\(port)" : "unpaired device \(id)"
    }

    /// The socket until TLS starts; from then on the TLS stream owns it.
    private var socketFD: Int32 = -1
    private var tls: (any TLSStream)?
    private let connectionQueue: DispatchQueue
    private var readBuffer = Data()
    /// How far readBuffer has been searched for a line end, so a large packet
    /// arriving in pieces is scanned once, not once per piece.
    private var scannedBytes = 0
    private var isEncrypted = false
    /// What TLS the connection settled on ("TLS 1.2"), for Settings.
    private var _tlsVersion: String?
    private(set) var tlsVersion: String? {
        get { stateLock.withLock { _tlsVersion } }
        set { stateLock.withLock { _tlsVersion = newValue } }
    }
    private let lock = NSLock()
    private(set) var isDisconnected: Bool {
        get { stateLock.withLock { _isClosed } }
        set { stateLock.withLock { _isClosed = newValue } }
    }

    init(host: String, port: Int, targetDeviceId: String? = nil, isOutgoing: Bool) {
        self.host = host
        self.port = port
        self.targetDeviceId = targetDeviceId
        self.isOutgoing = isOutgoing
        self.connectionQueue = DispatchQueue(label: "com.harshmandan.pairfoil.conn.\(host):\(port)", qos: .userInitiated)
    }

    init(socketFD: Int32, host: String, port: Int) {
        self.host = host
        self.port = port
        self.isOutgoing = false
        self.socketFD = socketFD
        self.connectionQueue = DispatchQueue(label: "com.harshmandan.pairfoil.conn.in.\(host):\(port)", qos: .userInitiated)
        // SocketAddress.accept has already set SO_NOSIGPIPE.
        SocketTLS.detectDeadPeerQuickly(socketFD)
    }

    deinit {
        PairfoilLog("[DeviceConnection] Deallocating connection for \(logName)")
        cleanupSocket()
    }

    func connect() {
        connectionQueue.async { [self] in
            if self.isOutgoing {
                self.performOutgoingConnection()
            } else {
                self.performIncomingHandshake()
            }
        }
    }

    private func performOutgoingConnection() {
        PairfoilLog("[DeviceConnection] Initiating outgoing TCP connection to \(logName)")
        guard let tcpPort = in_port_t(exactly: port), tcpPort != 0 else {
            PairfoilLog("[DeviceConnection] Invalid port: \(port)")
            self.delegate?.deviceConnectionDidDisconnect(self)
            return
        }
        guard let address = SocketAddress.make(host: host, port: tcpPort) else {
            PairfoilLog("[DeviceConnection] Invalid IP address: \(logName)")
            self.delegate?.deviceConnectionDidDisconnect(self)
            return
        }
        let fd = socket(Int32(address.storage.ss_family), SOCK_STREAM, 0)
        guard fd >= 0 else {
            PairfoilLog("[DeviceConnection] Failed to create socket: \(errno)")
            self.delegate?.deviceConnectionDidDisconnect(self)
            return
        }

        SocketAddress.set(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
        SocketTLS.detectDeadPeerQuickly(fd)

        // A blocking connect() to an address nobody answers waits 75 s, and
        // SO_SNDTIMEO doesn't shorten it.
        let connectError = SocketTLS.connect(fd, to: address.storage, length: address.length,
                                             deadline: Date().addingTimeInterval(Self.connectTimeout))
        guard connectError == 0 else {
            let reason = connectError == ETIMEDOUT ? "timed out" : String(cString: strerror(connectError))
            PairfoilLog("[DeviceConnection] Failed to connect to \(logName): \(reason)")
            close(fd)
            self.delegate?.deviceConnectionDidDisconnect(self)
            return
        }

        self.socketFD = fd
        PairfoilLog("[DeviceConnection] TCP connection established to \(logName)")

        guard let targetId = targetDeviceId else {
            PairfoilLog("[DeviceConnection] Missing targetDeviceId for outgoing connection")
            self.disconnect()
            return
        }

        let plainPacket = DeviceIdentity.shared.toDeviceInfo()
            .toConnectionPacket(targetDeviceId: targetId, targetProtocolVersion: NetworkPacket.protocolVersion)

        guard let data = try? plainPacket.serialize() else {
            self.disconnect()
            return
        }

        PairfoilLog("[DeviceConnection] Sending initial plaintext connection packet to \(logName)")
        guard SocketTLS.writeAll(fd: fd, data, deadline: Date().addingTimeInterval(Self.identityTimeout)) else {
            PairfoilLog("[DeviceConnection] Failed to write initial connection packet")
            self.disconnect()
            return
        }

        // KDE Connect inverts the roles: the side that dialled is the TLS server.
        self.startTLS(role: .server)
    }

    private func performIncomingHandshake() {
        PairfoilLog("[DeviceConnection] Handling incoming connection from \(logName)")
        SocketAddress.setNonBlocking(socketFD)

        // One deadline for the whole line, as KDE Connect: anyone on the
        // network can connect, and a peer that sends a byte now and then
        // must not keep a socket and a thread for as long as it likes.
        let lineData: Data
        switch SocketTLS.readLine(fd: socketFD, maxBytes: Self.maxIdentityLineBytes,
                                  deadline: Date().addingTimeInterval(Self.identityTimeout)) {
        case .success(let line):
            lineData = line
        case .failure(.tooLong):
            PairfoilLog("[DeviceConnection] Identity line from \(logName) exceeded \(Self.maxIdentityLineBytes) bytes; dropping")
            disconnect()
            return
        case .failure(.timedOut):
            PairfoilLog("[DeviceConnection] No identity from \(logName) within \(Self.identityTimeout) s; dropping")
            disconnect()
            return
        case .failure(.closed):
            PairfoilLog("[DeviceConnection] \(logName) closed the connection before sending its identity")
            disconnect()
            return
        }

        // The device ID names files and folders, so a peer without a valid
        // identity goes no further.
        guard let packet = try? NetworkPacket.unserialize(from: lineData),
              let info = DeviceInfo.from(packet: packet) else {
            PairfoilLog("[DeviceConnection] Dropping \(logName): invalid identity line")
            disconnect()
            return
        }
        // A connection meant for another device or protocol is not ours to
        // answer (KDE Connect checks the same two fields).
        if let target = packet.string(for: "targetDeviceId"), !target.isEmpty, target != DeviceIdentity.shared.deviceId {
            PairfoilLog("[DeviceConnection] Dropping \(logName): it was looking for \(target), not this Mac")
            disconnect()
            return
        }
        if packet.has("targetProtocolVersion"),
           packet.int(for: "targetProtocolVersion", default: NetworkPacket.protocolVersion) != NetworkPacket.protocolVersion {
            PairfoilLog("[DeviceConnection] Dropping \(logName): it asked for another protocol version")
            disconnect()
            return
        }
        PairfoilLog("[DeviceConnection] Received incoming plaintext connection packet from \(info.deviceId)")
        self.targetDeviceId = info.deviceId
        self.plaintextProtocolVersion = info.protocolVersion

        // KDE Connect inverts the roles: the side that accepted is the TLS client.
        self.startTLS(role: .client)
    }

    private func startTLS(role: TLSRole) {
        PairfoilLog("[DeviceConnection] Starting TLS handshake (\(role)) on socket \(socketFD)")

        let stream: any TLSStream = SecureTransportTLSStream(fd: socketFD, role: role, queue: connectionQueue)
        // The stream closes the socket from here on.
        socketFD = -1
        self.tls = stream

        let session: TLSSession
        switch stream.handshake(deadline: Date().addingTimeInterval(Self.handshakeTimeout)) {
        case .success(let result):
            session = result
        case .failure(let error):
            PairfoilLog("[DeviceConnection] TLS handshake with \(logName) failed: \(error)")
            disconnect()
            return
        }

        self.isEncrypted = true
        self.tlsVersion = session.version
        PairfoilLog("[DeviceConnection] TLS handshake with \(logName) completed (\(role)): \(session.version), \(session.cipher)")

        recordPeerCertificate(session.peerCertificate)
        stream.startReading(onData: { [weak self] data in
            self?.receive(data) ?? false
        }, onClose: { [weak self] reason in
            guard let self, !self.isDisconnected else { return }
            PairfoilLog("[DeviceConnection] TLS connection with \(self.logName) ended: \(reason)")
            self.disconnect()
        })
        // The identity after TLS gets the same short time as the one before.
        connectionQueue.asyncAfter(deadline: .now() + Self.identityTimeout) { [weak self] in
            guard let self, !self.isDisconnected, self.peerDeviceInfo == nil else { return }
            PairfoilLog("[DeviceConnection] No identity from \(self.logName) within \(Self.identityTimeout) s of TLS; dropping")
            self.disconnect()
        }

        // Capabilities of plugins switched off for this device are left out,
        // so the phone doesn't offer them.
        let fullIdentity = DeviceIdentity.shared.toDeviceInfo().fullIdentityPacket(for: targetDeviceId, trustStore: trustStore)
        send(packet: fullIdentity)
    }

    /// Takes decrypted bytes from the TLS stream, on the connection's queue.
    /// False once the connection is being dropped, so nothing read after the
    /// problem is acted on.
    private func receive(_ data: Data) -> Bool {
        guard !isDisconnected else { return false }
        lock.withLock {
            readBuffer.append(data)
        }
        guard processReadBuffer() else { return false }
        // Whatever is left is an incomplete packet. If it is already too big
        // the peer is broken; clearing it would desync the stream, so drop
        // the connection instead.
        let pending = lock.withLock { readBuffer.count }
        if pending > packetLimit {
            PairfoilLog("[DeviceConnection] Packet from \(logName) exceeded \(packetLimit) bytes without a terminator; disconnecting")
            disconnect()
            return false
        }
        return true
    }

    /// How big one packet may be: small until the peer has proved it is a
    /// paired device, since anyone on the network can get this far.
    private var packetLimit: Int {
        pairState == .paired ? Self.maxPacketBytes : unpairedPacketLimit
    }

    /// Handles every complete packet in the buffer. False if the connection
    /// was dropped and nothing more should be read.
    private func processReadBuffer() -> Bool {
        var linesToProcess: [Data] = []
        lock.withLock {
            // Only bytes not yet searched, and what's been read is removed
            // once at the end rather than shifting the buffer per line.
            var lineStart = readBuffer.startIndex
            var searchFrom = readBuffer.startIndex + scannedBytes
            while let newline = readBuffer[searchFrom...].firstIndex(of: UInt8(ascii: "\n")) {
                if newline > lineStart { linesToProcess.append(readBuffer.subdata(in: lineStart..<newline)) }
                lineStart = newline + 1
                searchFrom = lineStart
            }
            readBuffer.removeSubrange(readBuffer.startIndex..<lineStart)
            scannedBytes = readBuffer.count
        }

        for lineData in linesToProcess {
            // Checked per packet: the identity that verifies a paired
            // device can arrive in the same read as its first large packet.
            if lineData.count > packetLimit {
                PairfoilLog("[DeviceConnection] Packet of \(lineData.count) bytes from \(logName) exceeds \(packetLimit); disconnecting")
                disconnect()
                return false
            }
            do {
                let packet = try NetworkPacket.unserialize(from: lineData)
                guard handlePacket(packet) else { return false }
            } catch {
                PairfoilLog("[DeviceConnection] Failed to parse JSON packet: \(error)")
            }
        }
        return true
    }

    /// False if the packet ended the connection.
    private func handlePacket(_ packet: NetworkPacket) -> Bool {
        // The first packet after TLS must be the full identity, and it must
        // name the device this connection was opened for: the one we
        // dialled, or the one the plaintext identity named. Anything else
        // is a peer changing its story halfway, which KDE Connect refuses
        // too, and would leave PairfoilService's bookkeeping filed under
        // the wrong device.
        if peerDeviceInfo == nil {
            guard packet.type == PacketType.identity, let info = DeviceInfo.from(packet: packet) else {
                PairfoilLog("[DeviceConnection] Dropping \(logName): sent \(packet.type) before its identity")
                disconnect()
                return false
            }
            if let expected = targetDeviceId, info.deviceId != expected {
                PairfoilLog("[DeviceConnection] Dropping \(logName): it said it was \(expected), then \(info.deviceId)")
                disconnect()
                return false
            }
            if let version = plaintextProtocolVersion, info.protocolVersion != version {
                PairfoilLog("[DeviceConnection] Dropping \(logName): protocol version changed from \(version) to \(info.protocolVersion)")
                disconnect()
                return false
            }
            self.peerDeviceInfo = info
            checkTrustStatus()
            PairfoilLog("[DeviceConnection] Received full identity from \(info.deviceName) (\(info.deviceId))")
            delegate?.deviceConnectionDidConnect(self)

            if self.pendingPairingRequest && self.pairState != .paired {
                self.pendingPairingRequest = false
                self.requestPairingNow()
            }
            return true
        }

        if packet.type == PacketType.pair {
            handlePairPacket(packet)
            return true
        }

        // Everything else is plugin traffic, which only a verified, paired peer may send.
        guard pairState == .paired else {
            PairfoilLog("[DeviceConnection] Dropping \(packet.type) from unpaired peer \(logName)")
            return true
        }
        delegate?.deviceConnection(self, didReceivePacket: packet)
        return true
    }

    private func recordPeerCertificate(_ certificate: Data?) {
        guard let certificate else {
            PairfoilLog("[DeviceConnection] Warning: could not read the peer certificate from \(logName)")
            return
        }
        let fingerprint = SocketTLS.fingerprint(ofDER: certificate)
        self.peerCertificateData = certificate
        self.peerCertificateFingerprint = fingerprint
        PairfoilLog("[DeviceConnection] Peer certificate fingerprint: \(fingerprint)")
    }

    /// A device is paired only if its ID is in the trust store *and* it presented
    /// the exact certificate pinned when it was paired. The ID alone is broadcast
    /// in clear over UDP, so it proves nothing.
    private func checkTrustStatus() {
        guard let info = peerDeviceInfo else { return }
        guard let paired = trustStore.pairedDevice(for: info.deviceId) else {
            self.pairState = .notPaired
            PairfoilLog("[DeviceConnection] Device \(info.deviceName) is not paired")
            delegate?.deviceConnection(self, didUpdatePairState: .notPaired)
            return
        }

        if SocketTLS.fingerprintsMatch(peerCertificateFingerprint, paired.certificateFingerprint) {
            self.pairState = .paired
            // Verified, so what it calls itself now is kept for when it's away.
            trustStore.noteConnected(deviceId: info.deviceId, name: info.deviceName, type: info.deviceType)
            PairfoilLog("[DeviceConnection] Device \(info.deviceName) is paired (certificate verified)")
            delegate?.deviceConnection(self, didUpdatePairState: .paired)
        } else {
            self.pairState = .notPaired
            self.hasCertificateMismatch = true
            PairfoilLog("[DeviceConnection] Refusing \(info.deviceName) (\(info.deviceId)): certificate \(peerCertificateFingerprint ?? "none") does not match the pinned one")
            delegate?.deviceConnection(self, didUpdatePairState: .notPaired)
        }
    }

    /// How far apart the two clocks may be for a pairing request to count, as in
    /// KDE Connect. A request replayed later carries an old timestamp.
    private static let allowedPairClockDifference: Int64 = 30 * 60
    /// A pairing request nobody answers is dropped after this long.
    private static let pairingTimeout: TimeInterval = 30
    private var pairingTimeoutWork: DispatchWorkItem?

    // Follows KDE Connect's pairing rules: requests carry a timestamp, accepts
    // don't. Sending a timestamp in an accept makes an already paired peer
    // treat it as a new request and unpair.
    private func handlePairPacket(_ packet: NetworkPacket) {
        let wantsPair = packet.bool(for: "pair", default: false)
        guard let info = peerDeviceInfo else { return }

        PairfoilLog("[DeviceConnection] Received pair packet (wantsPair: \(wantsPair), currentState: \(pairState))")

        if wantsPair {
            switch pairState {
            case .requested:
                // We asked and they accepted.
                cancelPairingTimeout()
                completePairing()
            case .requestedByPeer:
                PairfoilLog("[DeviceConnection] Ignoring a second pairing request before the first one timed out")
            case .paired:
                // A request from a paired device means it forgot this Mac, for
                // example after KDE Connect was reinstalled. Its certificate was
                // verified, so this is the real device: start over.
                guard packet.has("timestamp") else {
                    PairfoilLog("[DeviceConnection] Ignoring a pairing accept from a device already paired")
                    return
                }
                PairfoilLog("[DeviceConnection] \(info.deviceName) asked to pair again; it no longer trusts this Mac")
                trustStore.remove(deviceId: info.deviceId, reason: "the device asked to pair again")
                pairState = .notPaired
                delegate?.deviceConnection(self, didUpdatePairState: .notPaired)
                receivePairingRequest(packet, from: info)
            case .notPaired:
                receivePairingRequest(packet, from: info)
            }
        } else {
            // Unpair, reject or cancel. Only a verified peer may revoke its own
            // trust entry, otherwise anyone spoofing the device ID could unpair
            // the real phone.
            cancelPairingTimeout()
            switch pairState {
            case .notPaired:
                PairfoilLog("[DeviceConnection] Ignoring an unpair request from a device that isn't paired")
                return
            case .requested:
                PairfoilLog("[DeviceConnection] \(info.deviceName) declined pairing")
            case .requestedByPeer:
                PairfoilLog("[DeviceConnection] \(info.deviceName) cancelled its pairing request")
            case .paired:
                PairfoilLog("[DeviceConnection] \(info.deviceName) unpaired from this Mac")
                trustStore.remove(deviceId: info.deviceId, reason: "the device unpaired from this Mac")
            }
            self.pairState = .notPaired
            delegate?.deviceConnection(self, didUpdatePairState: .notPaired)
            connectionQueue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.disconnect()
            }
        }
    }

    private func receivePairingRequest(_ packet: NetworkPacket, from info: DeviceInfo) {
        let timestamp = packet.int64(for: "timestamp")
        guard timestamp > 0 else {
            PairfoilLog("[DeviceConnection] Ignoring a pairing request without a timestamp from \(info.deviceName)")
            return
        }
        let now = Int64(Date().timeIntervalSince1970)
        guard abs(timestamp - now) <= Self.allowedPairClockDifference else {
            PairfoilLog("[DeviceConnection] Ignoring a pairing request from \(info.deviceName): the clocks differ by \(abs(timestamp - now)) seconds")
            return
        }
        pairingTimestamp = timestamp
        pairState = .requestedByPeer
        startPairingTimeout()
        delegate?.deviceConnection(self, didUpdatePairState: .requestedByPeer)
    }

    private func startPairingTimeout() {
        cancelPairingTimeout()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pairState == .requested || self.pairState == .requestedByPeer else { return }
            PairfoilLog("[DeviceConnection] Pairing with \(self.peerDeviceInfo?.deviceName ?? "peer") timed out")
            self.pairState = .notPaired
            self.delegate?.deviceConnection(self, didUpdatePairState: .notPaired)
        }
        pairingTimeoutWork = work
        // On the wall clock, which goes on while the Mac sleeps: a request
        // made just before sleep is over when it wakes.
        connectionQueue.asyncAfter(wallDeadline: .now() + Self.pairingTimeout, execute: work)
    }

    private func cancelPairingTimeout() {
        pairingTimeoutWork?.cancel()
        pairingTimeoutWork = nil
    }

    // Pairing changes the connection's state, which its queue owns; called
    // from the main thread, the work hops there.
    func requestPairing() { connectionQueue.async { self.requestPairingNow() } }
    func acceptPairing() { connectionQueue.async { self.acceptPairingNow() } }
    func rejectPairing() { connectionQueue.async { self.rejectPairingNow() } }
    func unpair() { connectionQueue.async { self.unpairNow() } }

    private func requestPairingNow() {
        guard isEncrypted else {
            PairfoilLog("[DeviceConnection] TLS not ready yet, queuing pairing request")
            pendingPairingRequest = true
            return
        }
        PairfoilLog("[DeviceConnection] Sending pair request to \(peerDeviceInfo?.deviceName ?? "peer")")
        if pairState == .requestedByPeer {
            // They asked first: answering is accepting.
            acceptPairingNow()
            return
        }
        guard pairState == .notPaired else { return }
        let timestamp = Int64(Date().timeIntervalSince1970)
        pairingTimestamp = timestamp
        self.pairState = .requested
        startPairingTimeout()
        let packet = NetworkPacket(
            type: PacketType.pair,
            body: [
                "pair": true,
                "timestamp": timestamp
            ]
        )
        send(packet: packet)
        delegate?.deviceConnection(self, didUpdatePairState: .requested)
    }

    private func acceptPairingNow() {
        guard pairState == .requestedByPeer else {
            PairfoilLog("[DeviceConnection] No pairing request to accept from \(peerDeviceInfo?.deviceName ?? "peer"); it may have timed out")
            return
        }
        PairfoilLog("[DeviceConnection] Accepting pairing request from \(peerDeviceInfo?.deviceName ?? "peer")")
        cancelPairingTimeout()
        // An accept carries no timestamp; see handlePairPacket.
        send(packet: NetworkPacket(type: PacketType.pair, body: ["pair": true]))
        completePairing()
    }

    private func rejectPairingNow() {
        PairfoilLog("[DeviceConnection] Rejecting pairing request from \(peerDeviceInfo?.deviceName ?? "peer")")
        cancelPairingTimeout()
        let packet = NetworkPacket(type: PacketType.pair, body: ["pair": false])
        send(packet: packet)
        self.pairState = .notPaired
        delegate?.deviceConnection(self, didUpdatePairState: .notPaired)
        connectionQueue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.disconnect()
        }
    }

    private func unpairNow() {
        guard let info = peerDeviceInfo else { return }
        PairfoilLog("[DeviceConnection] Unpairing from \(info.deviceName)")
        let packet = NetworkPacket(type: PacketType.pair, body: ["pair": false])
        send(packet: packet)
        self.pairState = .notPaired
        trustStore.remove(deviceId: info.deviceId, reason: "unpaired on this Mac while connected")
        delegate?.deviceConnection(self, didUpdatePairState: .notPaired)
        connectionQueue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.disconnect()
        }
    }

    private func completePairing() {
        guard let info = peerDeviceInfo else {
            PairfoilLog("[DeviceConnection] Cannot complete pairing: peerDeviceInfo is nil")
            return
        }

        guard let fingerprint = peerCertificateFingerprint, !fingerprint.isEmpty else {
            PairfoilLog("[DeviceConnection] Cannot complete pairing: no peer certificate to pin")
            rejectPairingNow()
            return
        }
        self.pairState = .paired
        self.hasCertificateMismatch = false
        let pairedDevice = PairedDevice(
            deviceId: info.deviceId,
            deviceName: info.deviceName,
            deviceType: info.deviceType,
            certificateFingerprint: fingerprint
        )
        trustStore.add(device: pairedDevice)
        delegate?.deviceConnection(self, didUpdatePairState: .paired)
        PairfoilLog("[DeviceConnection] Pairing completed successfully with \(info.deviceName) (\(info.deviceId))")
    }

    // Safe from any thread: it only queues the write on connectionQueue.
    func send(packet: NetworkPacket) {
        guard let data = try? packet.serialize() else { return }
        connectionQueue.async { [weak self] in
            guard let self, let tls = self.tls, self.isEncrypted, !self.isDisconnected else { return }
            // Anything can claim a paired device's ID. Until the peer proves
            // it with the pinned certificate, it gets no files, links or text.
            guard self.pairState == .paired || Self.preTrustPacketTypes.contains(packet.type) else {
                PairfoilLog("[DeviceConnection] Not sending \(packet.type) to unverified peer \(self.logName)")
                return
            }
            guard self.delegate?.deviceConnection(self, shouldSend: packet) ?? true else {
                PairfoilLog("[DeviceConnection] Not sending \(packet.type): its plugin is off for \(self.logName)")
                return
            }

            if case .failure(let error) = tls.write(data, deadline: Date().addingTimeInterval(Self.writeTimeout)) {
                // A partial packet may have been written; the stream is unusable now.
                PairfoilLog("[DeviceConnection] TLS write of \(packet.type) failed (\(error)); disconnecting")
                self.disconnect()
            }
        }
    }

    func disconnect() {
        connectionQueue.async { [weak self] in
            guard let self = self, !self.isDisconnected else { return }
            self.isDisconnected = true

            PairfoilLog("[DeviceConnection] Disconnecting from \(self.logName)")

            self.cleanupSocket()

            self.delegate?.deviceConnectionDidDisconnect(self)
        }
    }

    private func cleanupSocket() {
        tls?.close()
        if socketFD >= 0 {
            close(socketFD)
            self.socketFD = -1
        }
    }
}
