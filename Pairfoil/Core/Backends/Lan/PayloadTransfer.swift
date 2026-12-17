//
//  PayloadTransfer.swift
//  Pairfoil
//
//  Binary payload transfer for the KDE Connect protocol.
//
//  Large binary data (files, album art, SMS attachments) does NOT travel over
//  the main packet socket. Instead the sender announces `payloadSize` and
//  `payloadTransferInfo: {"port": N}` in a normal JSON packet, then listens on
//  a separate TCP port and acts as the TLS server. The receiver sees the
//  announcement, connects to that port as a TLS client, and reads exactly
//  `payloadSize` bytes. Both sides present their device certificate.
//

import Foundation
import Network
import Security

// MARK: - Port range and timeouts

nonisolated enum PayloadPort {
    /// Upstream `compositeuploadjob.h` uses 1739...1764 for payload servers.
    static let min: UInt16 = 1739
    static let max: UInt16 = 1764

    /// Upstream waits 30s for the receiver to connect before giving up.
    static let acceptTimeout: TimeInterval = 30

    /// Budget for the TLS handshake, which takes milliseconds; this only
    /// bounds a peer that stops responding.
    static let handshakeTimeout: TimeInterval = 20

    /// Maximum time with no forward progress during the byte stream itself.
    static let ioStallTimeout: TimeInterval = 60

    /// Chunk size used when streaming to keep memory flat for large files.
    static let chunkSize = 256 * 1024
}

// MARK: - Errors

enum PayloadError: Error, LocalizedError {
    case noPortAvailable
    case connectionTimeout
    case tlsHandshakeFailed(OSStatus)
    case socketFailure(Int32)
    case peerClosedEarly(expected: Int64, received: Int64)
    case fileUnreadable(URL)
    case fileUnwritable(URL)
    case certificateMismatch
    case cancelled
    /// The phone announced a file without saying where to fetch it.
    case noUsablePort

    var errorDescription: String? {
        switch self {
        case .noPortAvailable:
            return String(localized: "No free port in range \(PayloadPort.min)-\(PayloadPort.max) for payload transfer.")
        case .connectionTimeout:
            return String(localized: "Timed out waiting for the peer to connect for the payload transfer.")
        case .tlsHandshakeFailed(let status):
            return String(localized: "TLS handshake for payload transfer failed (status \(status)).")
        case .socketFailure(let code):
            return String(localized: "Socket error during payload transfer (errno \(code)).")
        case .peerClosedEarly(let expected, let received):
            return String(localized: "Peer closed the payload stream early: expected \(expected) bytes, received \(received).")
        case .fileUnreadable(let url):
            return String(localized: "Could not read file for transfer: \(url.lastPathComponent)")
        case .fileUnwritable(let url):
            return String(localized: "Could not write received data to \(url.lastPathComponent).")
        case .certificateMismatch:
            return String(localized: "The payload peer presented a different certificate than the paired device.")
        case .cancelled:
            return String(localized: "Payload transfer cancelled.")
        case .noUsablePort:
            return String(localized: "The phone didn't say where to fetch the file.")
        }
    }
}

// MARK: - TLS
//
// Network.framework's TLS. SecureTransport, used before, is deprecated and
// leaked memory on every handshake; the main connection still needs it,
// since it turns TLS on partway through, but a payload socket is TLS from
// the first byte.

nonisolated enum PayloadTLS {
    /// Set when the peer's certificate isn't the paired device's, so the
    /// failed handshake is reported as that rather than as a TLS error.
    final class PeerCheck: @unchecked Sendable {
        private let lock = NSLock()
        private var mismatched = false
        var isMismatch: Bool { lock.withLock { mismatched } }
        func recordMismatch() { lock.withLock { mismatched = true } }
    }

    /// TLS with this Mac's certificate, accepting only a peer holding the
    /// pinned one. Both sides present a certificate, as KDE Connect requires.
    static func parameters(isServer: Bool, expectedPeerFingerprint: String?, check: PeerCheck,
                           label: String, queue: DispatchQueue) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        if let identity = sec_identity_create(DeviceIdentity.shared.secIdentity) {
            sec_protocol_options_set_local_identity(sec, identity)
        }
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        if isServer { sec_protocol_options_set_peer_authentication_required(sec, true) }
        // The peer's certificate is self-signed and pinned by fingerprint at
        // pairing. Without this, anyone who can reach the port could feed or
        // receive the data. No expected fingerprint means no match.
        sec_protocol_options_set_verify_block(sec, { _, trust, complete in
            let trustRef = sec_trust_copy_ref(trust).takeRetainedValue()
            let leaf = (SecTrustCopyCertificateChain(trustRef) as? [SecCertificate])?.first
            let actual = leaf.map(SocketTLS.fingerprint(of:))
            guard SocketTLS.fingerprintsMatch(actual, expectedPeerFingerprint) else {
                PairfoilLog("[PayloadTLS] \(label) peer certificate \(actual ?? "none") does not match paired device")
                check.recordMismatch()
                complete(false)
                return
            }
            complete(true)
        }, queue)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        if !isServer { tcp.connectionTimeout = Int(PayloadPort.acceptTimeout) }
        return NWParameters(tls: tls, tcp: tcp)
    }

    static func error(_ error: NWError?, check: PeerCheck) -> PayloadError {
        if check.isMismatch { return .certificateMismatch }
        switch error {
        case .posix(let code)?:
            return code == .ETIMEDOUT ? .connectionTimeout : .socketFailure(code.rawValue)
        case .tls(let status)?:
            return .tlsHandshakeFailed(status)
        default:
            return .connectionTimeout
        }
    }

    /// The first of several callbacks' answers, waited for.
    final class FirstAnswer<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private let answered = DispatchSemaphore(value: 0)
        private var value: Value?

        func answer(_ value: Value) {
            let isFirst = lock.withLock { () -> Bool in
                guard self.value == nil else { return false }
                self.value = value
                return true
            }
            if isFirst { answered.signal() }
        }

        /// Nil if nothing answered in time.
        func wait(_ timeout: TimeInterval) -> Value? {
            guard answered.wait(timeout: .now() + timeout) == .success else { return nil }
            return lock.withLock { value }
        }
    }

    /// Waits for the connection to be ready: connected, handshake done and
    /// the peer checked. Nil when it is, else why not.
    static func waitUntilReady(_ connection: NWConnection, timeout: TimeInterval, check: PeerCheck) -> PayloadError? {
        let outcome = FirstAnswer<PayloadError?>()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: outcome.answer(nil)
            // A refused connection waits to retry; a transfer can't.
            case .failed(let error), .waiting(let error): outcome.answer(Self.error(error, check: check))
            case .cancelled: outcome.answer(.cancelled)
            default: break
            }
        }
        return outcome.wait(timeout) ?? .connectionTimeout
    }

    /// Sends and waits until the bytes are handed to the network.
    static func waitForPeerToClose(_ connection: NWConnection, timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let closed = FirstAnswer<Bool>()
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, complete, error in
                closed.answer(complete || error != nil)
            }
            guard closed.wait(deadline.timeIntervalSinceNow) == false else { return }
        }
    }

    enum SendResult { case sent, failed(NWError), timedOut }

    static func send(_ data: Data?, on connection: NWConnection, isLast: Bool = false) -> SendResult {
        let outcome = FirstAnswer<SendResult>()
        connection.send(content: data, contentContext: isLast ? .finalMessage : .defaultMessage,
                        isComplete: isLast, completion: .contentProcessed { error in
            outcome.answer(error.map(SendResult.failed) ?? .sent)
        })
        return outcome.wait(PayloadPort.ioStallTimeout) ?? .timedOut
    }
}

// MARK: - How many at once

/// Runs at most `limit` transfers at once and queues the rest in arrival
/// order. A running transfer keeps a thread blocked on the network from
/// start to end, so a burst (a phone posting many notifications with icons,
/// a conversation's MMS attachments) would otherwise park dozens of threads.
/// GCD caps its pool, and the network callbacks those threads wait for need
/// threads too, so enough of them at once could stall everything.
nonisolated final class PayloadTransferLimiter: @unchecked Sendable {
    typealias Work = @Sendable (_ done: @escaping @Sendable () -> Void) -> Void

    /// Downloads and uploads are counted apart, so a long send to the phone
    /// can't hold up what the phone is sending.
    static let downloads = PayloadTransferLimiter(limit: 4)
    static let uploads = PayloadTransferLimiter(limit: 4)
    /// For payloads small enough that queueing them costs more than it saves.
    static let unlimited = PayloadTransferLimiter(limit: .max)

    let limit: Int
    private let lock = NSLock()
    private var running = 0
    private var waiting: [Work] = []
    private var nextWaiting = 0

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    var runningCount: Int { lock.withLock { running } }
    var waitingCount: Int { lock.withLock { waiting.count - nextWaiting } }

    /// Calls `work` as soon as fewer than `limit` are running: on the calling
    /// thread if there's room now, else on a global queue when a slot frees.
    /// `work` gets a `done` to call when its transfer has ended; calls after
    /// the first are ignored.
    func run(_ work: @escaping Work) {
        let startNow = lock.withLock { () -> Bool in
            guard running < limit else {
                waiting.append(work)
                return false
            }
            running += 1
            return true
        }
        if startNow { work(doneOnce()) }
    }

    private func doneOnce() -> @Sendable () -> Void {
        let once = OnceFlag()
        return { [weak self] in if once.take() { self?.finishOne() } }
    }

    /// Hands the slot straight to the next in line, if any.
    private func finishOne() {
        let next = lock.withLock { () -> Work? in
            guard nextWaiting < waiting.count else {
                running -= 1
                return nil
            }
            let work = waiting[nextWaiting]
            nextWaiting += 1
            // Drop the ones already started now and then, not on every pop.
            if nextWaiting >= 64 || nextWaiting == waiting.count {
                waiting.removeFirst(nextWaiting)
                nextWaiting = 0
            }
            return work
        }
        // Off this thread: it may be inside the previous transfer's teardown.
        if let next {
            let done = doneOnce()
            DispatchQueue.global(qos: .userInitiated).async { next(done) }
        }
    }
}

// MARK: - Upload (we send a payload: we are the TLS server)

/// Announces a payload and streams the bytes once the peer connects.
///
/// Lifecycle: `start` binds a port and hands it back via `onReady` so the caller
/// can send the announcing packet, then the transfer proceeds asynchronously.
nonisolated final class PayloadUploader: @unchecked Sendable {

    /// Details the caller needs in order to announce the transfer.
    struct Offer {
        let port: UInt16
        let size: Int64
    }

    private let stateLock = NSLock()
    private var listener: NWListener?
    private var connection: NWConnection?
    private var isFinished = false
    private var onComplete: (@Sendable (Result<Void, Error>) -> Void)?
    /// Gives this upload's place in PayloadTransferLimiter.uploads to the next.
    private var slotDone: (@Sendable () -> Void)?

    /// Keeps the uploader alive for the duration of a transfer: a caller may
    /// drop its reference right after `start`.
    private var selfReference: PayloadUploader?

    private let queue = DispatchQueue(label: "com.harshmandan.pairfoil.payload.upload", qos: .userInitiated)
    private let check = PayloadTLS.PeerCheck()

    init() {}

    /// Opens a listening port and begins waiting for the receiver.
    ///
    /// - Parameter onReady: Invoked once the port is bound. The caller must send the
    ///   payload-announcing packet after this returns, otherwise the peer has nothing
    ///   to connect to and the transfer will time out.
    func start(
        fileURL: URL,
        expectedPeerFingerprint: String?,
        onReady: @escaping @Sendable (Offer) -> Void,
        onProgress: @escaping @Sendable (Double) -> Void,
        onComplete: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        // attributesOfItem doesn't follow a symlink: its size would be the
        // link's, and only that many bytes of the target would be sent.
        // Only a regular file can be streamed; a folder fails on its first read.
        let fileURL = fileURL.resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value else {
            onComplete(.failure(PayloadError.fileUnreadable(fileURL)))
            return
        }
        stateLock.withLock {
            self.onComplete = onComplete
            self.selfReference = self
        }
        // Waits its turn before taking a port: the phone is only told about
        // the file once the port is open, so waiting here costs nothing.
        PayloadTransferLimiter.uploads.run { [self] done in
            let proceed = stateLock.withLock { () -> Bool in
                guard !isFinished else { return false } // cancelled while waiting
                slotDone = done
                return true
            }
            guard proceed else { return done() }
            offer(fileURL: fileURL, size: size, expectedPeerFingerprint: expectedPeerFingerprint,
                  onReady: onReady, onProgress: onProgress)
        }
    }

    private func offer(fileURL: URL, size: Int64, expectedPeerFingerprint: String?,
                       onReady: @escaping @Sendable (Offer) -> Void, onProgress: @escaping @Sendable (Double) -> Void) {
        let parameters = PayloadTLS.parameters(isServer: true, expectedPeerFingerprint: expectedPeerFingerprint,
                                               check: check, label: "server", queue: queue)
        guard let (listener, port) = Self.listen(using: parameters, queue: queue) else {
            finish(.failure(PayloadError.noPortAvailable))
            return
        }

        let stillWanted = stateLock.withLock { () -> Bool in
            guard !isFinished else { return false }
            self.listener = listener
            return true
        }
        guard stillWanted else {
            listener.cancel()
            return
        }
        // One receiver per offer; anyone after it is turned away.
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            let accepted = self.stateLock.withLock { () -> Bool in
                guard self.connection == nil, !self.isFinished else { return false }
                self.connection = connection
                return true
            }
            guard accepted else { connection.cancel(); return }
            listener.cancel()
            DispatchQueue.global(qos: .userInitiated).async {
                self.stream(fileURL: fileURL, size: size, over: connection, onProgress: onProgress)
            }
        }
        // The wall clock, which goes on through sleep: the port isn't held
        // for the rest of the wait after a wake.
        queue.asyncAfter(wallDeadline: .now() + PayloadPort.acceptTimeout) { [weak self] in
            guard let self, self.stateLock.withLock({ self.connection == nil }) else { return }
            PairfoilLog("[PayloadUploader] Timed out waiting for receiver to connect")
            self.finish(.failure(PayloadError.connectionTimeout))
        }
        PairfoilLog("[PayloadUploader] Listening on port \(port) for \(fileURL.lastPathComponent) (\(size) bytes)")
        onReady(Offer(port: port, size: size))
    }

    /// The first free port in the range upstream reserves, on IPv4 and IPv6.
    private static func listen(using parameters: NWParameters, queue: DispatchQueue) -> (NWListener, UInt16)? {
        for candidate in PayloadPort.min...PayloadPort.max {
            guard let port = NWEndpoint.Port(rawValue: candidate),
                  let listener = try? NWListener(using: parameters, on: port) else { continue }
            let isReady = PayloadTLS.FirstAnswer<Bool>()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: isReady.answer(true)
                case .failed, .waiting, .cancelled: isReady.answer(false)
                default: break
                }
            }
            // Connections that arrive before the handler is set wait for it.
            listener.newConnectionHandler = { _ in }
            listener.start(queue: queue)
            if isReady.wait(2) == true {
                return (listener, candidate)
            }
            listener.cancel()
        }
        return nil
    }

    private func stream(fileURL: URL, size: Int64, over connection: NWConnection, onProgress: @escaping @Sendable (Double) -> Void) {
        connection.start(queue: queue)
        if let error = PayloadTLS.waitUntilReady(connection, timeout: PayloadPort.handshakeTimeout, check: check) {
            PairfoilLog("[PayloadUploader] Receiver didn't connect: \(error.localizedDescription)")
            finish(.failure(error))
            return
        }
        guard let file = try? FileHandle(forReadingFrom: fileURL) else {
            finish(.failure(PayloadError.fileUnreadable(fileURL)))
            return
        }
        defer { try? file.close() }

        var sent: Int64 = 0
        var lastReported = 0.0
        while sent < size {
            if stateLock.withLock({ isFinished }) { return }
            let want = Int(min(Int64(PayloadPort.chunkSize), size - sent))
            guard let chunk = try? file.read(upToCount: want), !chunk.isEmpty else { break }
            switch PayloadTLS.send(chunk, on: connection) {
            case .timedOut:
                finish(.failure(PayloadError.connectionTimeout))
                return
            case .failed(let error):
                // After a cancel this finds the transfer already finished.
                finish(.failure(PayloadTLS.error(error, check: check)))
                return
            case .sent:
                break
            }
            sent += Int64(chunk.count)
            // Whole percents, as downloads report.
            let fraction = Double(sent) / Double(size)
            if fraction - lastReported >= 0.01 || sent == size {
                lastReported = fraction
                onProgress(fraction)
            }
        }
        guard sent == size else {
            finish(.failure(PayloadError.peerClosedEarly(expected: size, received: sent)))
            return
        }
        // Ends the TLS session, then waits briefly for the phone to close its
        // side: closing first can reset the connection and lose bytes it
        // hasn't read yet.
        _ = PayloadTLS.send(nil, on: connection, isLast: true)
        PayloadTLS.waitForPeerToClose(connection)
        PairfoilLog("[PayloadUploader] Sent \(sent) bytes for \(fileURL.lastPathComponent)")
        finish(.success(()))
    }

    func cancel() {
        finish(.failure(PayloadError.cancelled))
    }

    /// Reports once, and lets go of the listener and connection.
    private func finish(_ result: Result<Void, Error>) {
        typealias Teardown = (NWListener?, NWConnection?, ((Result<Void, Error>) -> Void)?, PayloadUploader?,
                              (@Sendable () -> Void)?)
        let teardown = stateLock.withLock { () -> Teardown? in
            guard !isFinished else { return nil }
            isFinished = true
            defer { listener = nil; connection = nil; onComplete = nil; selfReference = nil; slotDone = nil }
            return (listener, connection, onComplete, selfReference, slotDone)
        }
        guard let (listener, connection, onComplete, retained, slotDone) = teardown else { return }
        listener?.cancel()
        if case .success = result { connection?.cancel() } else { connection?.forceCancel() }
        slotDone?()
        onComplete?(result)
        _ = retained
    }
}

// MARK: - Download (we receive a payload: we are the TLS client)

nonisolated enum PayloadDownloader {
    /// Payloads this size or under don't wait for a download slot.
    static let smallPayloadBytes: Int64 = 1 << 20


    /// Holds one folder of in-flight downloads per running Pairfoil process.
    static var incomingRoot: URL {
        URL.cachesDirectory.appendingPathComponent("PairfoilIncoming", isDirectory: true)
    }

    /// Where this process writes in-flight downloads before a plugin claims
    /// them. Per process because several can run at once: the app, the copy
    /// of it that hosts unit tests, and the one UI tests launch. When they
    /// shared one folder, each one clearing leftovers at launch deleted the
    /// others' downloads mid-transfer.
    static var incomingDirectory: URL {
        incomingRoot.appendingPathComponent(String(getpid()), isDirectory: true)
    }

    /// Deletes what earlier Pairfoil processes left in `root` when they quit
    /// or crashed mid-transfer: folders of processes that are gone, plus the
    /// loose files older versions kept at the top. Folders of processes still
    /// running are theirs and stay. This process's own folder goes too, since
    /// nothing has started downloading yet.
    static func removeLeftovers(in root: URL = incomingRoot,
                                isRunning: (pid_t) -> Bool = PayloadDownloader.isProcessRunning) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        let me = getpid()
        for name in entries {
            if let pid = pid_t(name), pid > 0, pid != me, isRunning(pid) { continue }
            try? fm.removeItem(at: root.appendingPathComponent(name))
        }
    }

    /// Whether a process with this ID exists. EPERM means it does but
    /// belongs to someone else, which still counts: its ID isn't free.
    static func isProcessRunning(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Stops a download in progress.
    final class Handle: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var connection: NWConnection?

        var isCancelled: Bool { lock.withLock { cancelled } }

        func attach(_ connection: NWConnection) -> Bool {
            lock.withLock {
                self.connection = connection
                return !cancelled
            }
        }

        func cancel() {
            let connection = lock.withLock { () -> NWConnection? in
                cancelled = true
                return self.connection
            }
            // Ends a receive that is waiting.
            connection?.forceCancel()
        }
    }

    /// Connects to the peer's payload server and streams `size` bytes to a
    /// temporary file, so memory stays flat no matter how large the file is.
    /// A size of -1 means the phone didn't know it (a file from some apps):
    /// then everything until the phone closes the connection is the file.
    ///
    /// - Parameters:
    ///   - host: Address of the peer that announced the transfer.
    ///   - port: Port taken from `payloadTransferInfo["port"]`.
    ///   - size: Expected byte count from the packet's `payloadSize`.
    ///   - expectedPeerFingerprint: Pinned certificate of the paired device; the
    ///     transfer is refused if the payload server presents anything else.
    ///   - directory: Where the temporary file goes. Tests pass their own, so
    ///     tests running side by side can tell their files apart.
    ///   - completion: Receives the temporary file. The caller owns it and must
    ///     move or delete it.
    @discardableResult
    static func download(
        host: String,
        port: UInt16,
        size: Int64,
        expectedPeerFingerprint: String?,
        into directory: URL = incomingDirectory,
        onProgress: @escaping @Sendable (Double) -> Void = { _ in },
        completion: @escaping @Sendable (Result<URL, Error>) -> Void
    ) -> Handle {
        let handle = Handle()
        let destination = directory.appendingPathComponent(UUID().uuidString, isDirectory: false)
        if size == 0 {
            // Nothing to fetch: an empty file is the whole file, and needs no turn.
            DispatchQueue.global(qos: .userInitiated).async {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                completion(FileManager.default.createFile(atPath: destination.path, contents: Data())
                    ? .success(destination) : .failure(PayloadError.fileUnwritable(destination)))
            }
            return handle
        }
        // A download that waits its turn past the phone's 10 s accept timeout
        // fails as one the phone gave up on. Small payloads (notification
        // icons, thumbnails) skip the line: a burst of them is exactly what
        // would wait too long, and each holds a thread for well under a second.
        let limiter = (size > 0 && size <= Self.smallPayloadBytes) ? PayloadTransferLimiter.unlimited : PayloadTransferLimiter.downloads
        limiter.run { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = performDownload(
                    host: host,
                    port: port,
                    size: size,
                    expectedPeerFingerprint: expectedPeerFingerprint,
                    destination: destination,
                    handle: handle,
                    onProgress: onProgress
                )
                done()
                if case .failure = result {
                    try? FileManager.default.removeItem(at: destination)
                }
                completion(result)
            }
        }
        return handle
    }

    private static func performDownload(
        host: String,
        port: UInt16,
        size: Int64,
        expectedPeerFingerprint: String?,
        destination: URL,
        handle: Handle,
        onProgress: @escaping @Sendable (Double) -> Void
    ) -> Result<URL, Error> {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return .failure(PayloadError.socketFailure(EINVAL)) }
        let queue = DispatchQueue(label: "com.harshmandan.pairfoil.payload.download", qos: .userInitiated)
        let check = PayloadTLS.PeerCheck()
        let parameters = PayloadTLS.parameters(isServer: false, expectedPeerFingerprint: expectedPeerFingerprint,
                                               check: check, label: "client", queue: queue)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        guard handle.attach(connection) else { return .failure(PayloadError.cancelled) }
        defer { connection.forceCancel() }

        connection.start(queue: queue)
        if let error = PayloadTLS.waitUntilReady(connection, timeout: PayloadPort.acceptTimeout + PayloadPort.handshakeTimeout, check: check) {
            if handle.isCancelled { return .failure(PayloadError.cancelled) }
            PairfoilLog("[PayloadDownloader] Couldn't connect to \(host):\(port): \(error.localizedDescription)")
            return .failure(error)
        }

        let fm = FileManager.default
        try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.createFile(atPath: destination.path, contents: nil),
              let output = try? FileHandle(forWritingTo: destination) else {
            return .failure(PayloadError.fileUnwritable(destination))
        }
        defer { try? output.close() }

        let isSizeKnown = size > 0
        var received: Int64 = 0
        var lastReported = 0.0
        while !isSizeKnown || received < size {
            if handle.isCancelled { return .failure(PayloadError.cancelled) }
            let chunk = PayloadTLS.FirstAnswer<(data: Data?, isComplete: Bool, error: NWError?)>()
            let wanted = isSizeKnown ? Int(min(Int64(PayloadPort.chunkSize), size - received)) : PayloadPort.chunkSize
            connection.receive(minimumIncompleteLength: 1, maximumLength: wanted) { content, _, complete, error in
                chunk.answer((content, complete, error))
            }
            guard let (data, isComplete, receiveError) = chunk.wait(PayloadPort.ioStallTimeout) else {
                PairfoilLog("[PayloadDownloader] Stalled after \(received)/\(size) bytes")
                return .failure(PayloadError.connectionTimeout)
            }
            if handle.isCancelled { return .failure(PayloadError.cancelled) }

            if let data, !data.isEmpty {
                do {
                    try output.write(contentsOf: data)
                } catch {
                    return .failure(PayloadError.fileUnwritable(destination))
                }
                received += Int64(data.count)
                // Whole percents.
                if isSizeKnown {
                    let fraction = Double(received) / Double(size)
                    if fraction - lastReported >= 0.01 || received == size {
                        lastReported = fraction
                        onProgress(fraction)
                    }
                }
            }
            guard isComplete || receiveError != nil else { continue }
            if !isSizeKnown {
                // With no size to check against, only a clean close says the
                // file is whole. A reset or other error can come at any point,
                // so the bytes so far are a truncated file, not the file.
                guard isComplete, receiveError == nil else {
                    PairfoilLog("[PayloadDownloader] Connection failed after \(received) bytes (size not announced): \(receiveError.map { "\($0)" } ?? "no error")")
                    return .failure(PayloadError.peerClosedEarly(expected: size, received: received))
                }
                PairfoilLog("[PayloadDownloader] Received \(received) bytes (size not announced) from \(host):\(port)")
                return .success(destination)
            }
            break
        }

        guard received == size else {
            PairfoilLog("[PayloadDownloader] Incomplete payload: \(received)/\(size) bytes")
            return .failure(PayloadError.peerClosedEarly(expected: size, received: received))
        }

        PairfoilLog("[PayloadDownloader] Received \(received) bytes from \(host):\(port)")
        return .success(destination)
    }

}
