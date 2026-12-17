//
//  TCPListenerService.swift
//  Pairfoil
//

import Foundation
import Darwin

/// Called on the listener's queue.
nonisolated protocol TCPListenerDelegate: AnyObject, Sendable {
    func didAcceptConnection(socketFD: Int32, clientIP: String, clientPort: Int)
    /// The listener bound a port on a retry, having failed to at start. The
    /// port goes into identity packets and the mDNS advertisement, which was
    /// made with no port. Not called for the bind in `start()`.
    func tcpListenerDidStartListening(port: UInt16)
}

/// KDE Connect's limit on new connections from one address: one per 500 ms.
/// A phone opens one connection per announcement it hears, so this costs a
/// real device nothing, and it keeps one host from opening sockets in a loop.
nonisolated struct ConnectionRateLimiter {
    static let interval: TimeInterval = 0.5
    /// Addresses remembered at once (KDE Connect's number); past it, new
    /// addresses wait until old entries expire.
    static let maxTracked = 1024

    private var lastSeen: [String: Date] = [:]
    private var lastCleanup = Date.distantPast

    /// Whether a connection from `host` may go ahead now, recording it if so.
    mutating func allow(_ host: String, now: Date = Date()) -> Bool {
        if now.timeIntervalSince(lastCleanup) >= Self.interval {
            lastSeen = lastSeen.filter { now.timeIntervalSince($0.value) < Self.interval }
            lastCleanup = now
        }
        if let last = lastSeen[host] {
            if now.timeIntervalSince(last) < Self.interval { return false }
        } else if lastSeen.count >= Self.maxTracked {
            return false
        }
        lastSeen[host] = now
        return true
    }
}

/// Accepts on its own queue, off the main actor.
nonisolated final class TCPListenerService: @unchecked Sendable {
    static let minPort: UInt16 = 1716
    static let maxPort: UInt16 = 1764
    /// How often to try again when no port could be bound.
    static let retryInterval: TimeInterval = 10

    weak var delegate: TCPListenerDelegate?
    private(set) var activePort: UInt16 = 0

    private var serverFD: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var retryTimer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "com.harshmandan.pairfoil.tcplistener", qos: .utility)
    private var isRunning = false
    private var rateLimiter = ConnectionRateLimiter()

    init() {}

    /// Binds now, on the caller's thread, so `activePort` is set when this
    /// returns; if nothing can be bound it keeps trying in the background.
    func start() {
        queue.sync {
            guard !isRunning else { return }
            isRunning = true
            bindFirstFreePort(isRetry: false)
        }
    }

    /// Tries to bind again straight away if the listener isn't listening,
    /// as after a network change that may have freed a port.
    func restartIfNeeded() {
        queue.async {
            guard self.isRunning, self.readSource == nil else { return }
            self.bindFirstFreePort(isRetry: true)
        }
    }

    /// On `queue`.
    private func bindFirstFreePort(isRetry: Bool) {
        var taken: [UInt16] = []
        for port in TCPListenerService.minPort...TCPListenerService.maxPort {
            let result = bindAndListen(on: port)
            if result == 0 {
                retryTimer?.cancel()
                retryTimer = nil
                retryDelay = Self.retryInterval
                activePort = port
                DeviceIdentity.shared.advertisedTCPPort = Int(port)
                if !taken.isEmpty {
                    // KDE Connect itself, or another client, usually; phones
                    // find us on the new port through the identity we send.
                    PairfoilLog("[TCPListener] \(taken.count == 1 ? "Port" : "Ports") \(taken.map(String.init).joined(separator: ", ")) in use by another app (KDE Connect itself?); using \(port) instead")
                }
                PairfoilLog("[TCPListener] Listening for incoming KDE Connect TCP connections on port \(port)")
                if isRetry { delegate?.tcpListenerDidStartListening(port: port) }
                return
            }
            if result == EADDRINUSE { taken.append(port) }
        }
        PairfoilLog("[TCPListener] Could not listen on any port from \(TCPListenerService.minPort) to \(TCPListenerService.maxPort)"
                    + (taken.count > 0 ? " (\(taken.count) in use by other apps)" : "")
                    + "; trying again in \(Int(TCPListenerService.retryInterval)) s")
        scheduleRetry()
    }

    /// Waits twice as long after each failed try, up to 5 minutes: ports
    /// held by other apps usually stay held, and each try wakes the Mac.
    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let delay = retryDelay
        timer.schedule(deadline: .now() + delay, leeway: .seconds(max(1, Int(delay / 10))))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.retryTimer?.cancel()
            self.retryTimer = nil
            guard self.readSource == nil else { self.retryDelay = Self.retryInterval; return }
            self.retryDelay = min(300, delay * 2)
            self.bindFirstFreePort(isRetry: true)
        }
        timer.resume()
        retryTimer = timer
    }
    private var retryDelay: TimeInterval = TCPListenerService.retryInterval

    /// 0 on success, else the errno that stopped it.
    private func bindAndListen(on port: UInt16) -> Int32 {
        // IPv4 and IPv6, as KDE Connect desktop listens.
        let fd = SocketAddress.listener(port: port)
        guard fd >= 0 else { return errno }

        guard listen(fd, 10) == 0 else {
            let error = errno
            close(fd)
            return error
        }

        self.serverFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptIncoming()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        self.readSource = source
        return 0
    }

    private func acceptIncoming() {
        guard let (clientFD, clientIP, clientPort) = SocketAddress.accept(serverFD) else { return }

        guard rateLimiter.allow(clientIP) else {
            PairfoilLog("[TCPListener] Refusing \(clientIP):\(clientPort): another connection from it less than \(ConnectionRateLimiter.interval) s ago")
            close(clientFD)
            return
        }
        PairfoilLog("[TCPListener] Accepted incoming connection from \(clientIP):\(clientPort)")
        delegate?.didAcceptConnection(socketFD: clientFD, clientIP: clientIP, clientPort: clientPort)
    }
}
