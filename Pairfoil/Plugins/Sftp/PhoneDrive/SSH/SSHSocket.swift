//
//  SSHSocket.swift
//  Pairfoil
//
//  A TCP connection with async send and exact-length receive, on Network.framework.
//

import Foundation
import Network

nonisolated enum SSHSocketError: LocalizedError {
    case connectFailed(String)
    case closed
    case timedOut

    var errorDescription: String? {
        switch self {
        case .connectFailed(let reason): String(localized: "Couldn't connect: \(reason)")
        case .closed: String(localized: "The connection closed.")
        case .timedOut: String(localized: "The connection timed out.")
        }
    }
}

nonisolated final class SSHSocket: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.harshmandan.pairfoil.ssh.socket")
    /// Bytes received but not yet consumed. Only touched on `queue`.
    private var buffer = ByteQueue()
    /// Whether connect() has answered. Only touched on `queue`.
    private var connectAnswered = false

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 15
        // A phone that vanishes without closing the connection (out of range,
        // asleep) leaves a request waiting forever: keepalive only probes idle
        // connections. Give up on unanswered data after 8 s instead, before
        // macOS decides the drive isn't responding and offers "Disconnect All".
        tcp.connectionDropTime = 8
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 22,
            using: NWParameters(tls: nil, tcp: tcp)
        )
    }

    func connect() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { [self] state in
                guard !connectAnswered else { return }
                switch state {
                case .ready:
                    connectAnswered = true
                    continuation.resume()
                case .failed(let error), .waiting(let error):
                    connectAnswered = true
                    continuation.resume(throwing: SSHSocketError.connectFailed(error.localizedDescription))
                case .cancelled:
                    connectAnswered = true
                    continuation.resume(throwing: SSHSocketError.closed)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: SSHSocketError.connectFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    /// Exactly `count` bytes.
    func receive(exactly count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            queue.async { self.fill(count, continuation) }
        }
    }

    /// One line ending in "\n", without the line ending. Used only for the
    /// version exchange, which comes before any binary packet.
    func receiveLine(maxLength: Int = 8192) async throws -> String {
        var line = Data()
        while true {
            let byte = try await receive(exactly: 1)
            if byte[0] == UInt8(ascii: "\n") { break }
            line.append(byte)
            if line.count > maxLength { throw SSHSocketError.closed }
        }
        if line.last == UInt8(ascii: "\r") { line.removeLast() }
        return String(decoding: line, as: UTF8.self)
    }

    private func fill(_ count: Int, _ continuation: CheckedContinuation<Data, Error>) {
        if let chunk = buffer.take(count) {
            continuation.resume(returning: chunk)
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isComplete, error in
            if let data, !data.isEmpty { self.buffer.append(data) }
            if self.buffer.count >= count {
                self.fill(count, continuation)
            } else if let error {
                continuation.resume(throwing: SSHSocketError.connectFailed(error.localizedDescription))
            } else if isComplete {
                continuation.resume(throwing: SSHSocketError.closed)
            } else {
                self.fill(count, continuation)
            }
        }
    }

    func close() {
        connection.cancel()
    }
}

/// Received bytes waiting to be consumed, oldest first.
///
/// Taking from the front moves a read offset instead of calling
/// `Data.removeFirst`, which can shift everything after the cut: a 1 MB receive
/// split into ~32 SSH packets then cost ~16 MB of copying, and SFTP framing on
/// top did the same again. The consumed front is dropped only once it is at
/// least half the storage, so on average each byte is moved at most once.
nonisolated struct ByteQueue {
    private var storage = Data()
    /// How many bytes at the front of `storage` were already taken.
    private var consumed = 0

    var count: Int { storage.count - consumed }

    /// How much storage is held, including the consumed front. For tests.
    var storageCount: Int { storage.count }

    mutating func append(_ bytes: Data) { storage.append(bytes) }

    /// The big-endian UInt32 at the front, without taking it.
    func peekUInt32() -> UInt32? {
        guard count >= 4 else { return nil }
        let start = storage.startIndex + consumed
        return storage[start..<start + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// Removes and returns the first `length` bytes, or nil until that many have arrived.
    mutating func take(_ length: Int) -> Data? {
        guard length >= 0, count >= length else { return nil }
        let start = storage.startIndex + consumed
        let bytes = Data(storage[start..<start + length])
        consumed += length
        if consumed == storage.count {
            storage = Data()
            consumed = 0
        } else if consumed >= storage.count / 2 {
            storage = Data(storage[(storage.startIndex + consumed)...])
            consumed = 0
        }
        return bytes
    }
}
